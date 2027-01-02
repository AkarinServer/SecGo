import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/models/product.dart';
import 'package:kiosk/services/android_notification_listener_service.dart';
import 'package:kiosk/services/ota_supervisor_service.dart';
import 'package:kiosk/services/payment_notification_watch_service.dart';
import 'package:kiosk/services/restore_notifier.dart';
import 'package:kiosk/services/server/kiosk_server.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

enum CloudLinkState {
  disabled,
  connecting,
  connected,
  reconnecting,
  error,
}

class CloudConnectionSnapshot {
  final CloudLinkState state;
  final String? baseUrl;
  final String? storeId;
  final int lastHeartbeatMs;
  final int lastSyncMs;
  final String? lastError;

  const CloudConnectionSnapshot({
    required this.state,
    this.baseUrl,
    this.storeId,
    this.lastHeartbeatMs = 0,
    this.lastSyncMs = 0,
    this.lastError,
  });

  CloudConnectionSnapshot copyWith({
    CloudLinkState? state,
    String? baseUrl,
    String? storeId,
    int? lastHeartbeatMs,
    int? lastSyncMs,
    String? lastError,
    bool clearError = false,
  }) {
    return CloudConnectionSnapshot(
      state: state ?? this.state,
      baseUrl: baseUrl ?? this.baseUrl,
      storeId: storeId ?? this.storeId,
      lastHeartbeatMs: lastHeartbeatMs ?? this.lastHeartbeatMs,
      lastSyncMs: lastSyncMs ?? this.lastSyncMs,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Zero-dependency native dart:io Hibernation WebSocket + HTTP cloud sync client for Kiosk.
///
/// Connects to Cloudflare Workers `CloudServer`:
/// - Sub-second remote control commands via Hibernation WebSocket (`"ping"` -> `"pong"` at edge)
/// - Automatic credential propagation to `SecGoSupervisor` (so OS reboot/OTA survives Kiosk crash)
/// - Field-level product merge, order push, store config pull, R2 payment QR sync & R2 DB backups
class CloudSyncService {
  CloudSyncService._();

  static final CloudSyncService instance = CloudSyncService._();

  final SettingsService _settings = SettingsService();
  final AndroidNotificationListenerService _notificationListener =
      AndroidNotificationListenerService();
  final ValueNotifier<CloudConnectionSnapshot> statusNotifier =
      ValueNotifier<CloudConnectionSnapshot>(
    const CloudConnectionSnapshot(state: CloudLinkState.disabled),
  );
  Map<String, dynamic>? _lastPaymentMismatch;

  WebSocket? _socket;
  StreamSubscription<dynamic>? _socketSub;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  Timer? _enrollRetryTimer;
  Timer? _periodicSyncTimer;

  bool _started = false;
  bool _syncInFlight = false;
  bool _enrollInFlight = false;
  int _reconnectAttempt = 0;
  int _enrollAttempt = 0;
  final Random _rng = Random();

  static Uri buildHttpUri(String baseUrl, String storeId, String subPath) {
    final cleanBase = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final encodedStore = Uri.encodeComponent(storeId.trim().isEmpty ? 'default' : storeId.trim());
    final cleanSub = subPath.startsWith('/') ? subPath : '/$subPath';
    return Uri.parse('$cleanBase/api/stores/$encodedStore$cleanSub');
  }

  static Uri buildWebSocketUri(String baseUrl, String storeId) {
    final httpUri = buildHttpUri(baseUrl, storeId, '/ws');
    final wsScheme = httpUri.scheme == 'https' ? 'wss' : 'ws';
    return httpUri.replace(scheme: wsScheme);
  }

  static Duration computeBackoffDelay(int attempt, {double jitterFraction = 0.0}) {
    final clampedAttempt = attempt.clamp(0, 6);
    final baseSec = min(60, 2 * (1 << clampedAttempt));
    final jitterMs = (baseSec * 1000 * 0.2 * jitterFraction.clamp(0.0, 1.0)).round();
    return Duration(milliseconds: baseSec * 1000 + jitterMs);
  }

  Future<void> start() async {
    _started = true;
    await reconfigureFromSettings();
  }

  Future<void> reconfigureFromSettings() async {
    _disconnectSocket(scheduleReconnect: false);
    _enrollRetryTimer?.cancel();
    _enrollRetryTimer = null;
    _periodicSyncTimer?.cancel();
    _periodicSyncTimer = null;

    await _propagateCredentialsToSupervisor();

    if (!_settings.isCloudConfigured()) {
      if (_settings.canAutoEnrollCloud()) {
        _enrollAttempt = 0;
        statusNotifier.value = CloudConnectionSnapshot(
          state: CloudLinkState.connecting,
          baseUrl: _settings.getCloudBaseUrl(),
          storeId: _settings.getCloudStoreId(),
        );
        unawaited(_autoEnrollAndConnect());
        return;
      }
      statusNotifier.value = const CloudConnectionSnapshot(state: CloudLinkState.disabled);
      return;
    }

    _reconnectAttempt = 0;
    statusNotifier.value = CloudConnectionSnapshot(
      state: CloudLinkState.connecting,
      baseUrl: _settings.getCloudBaseUrl(),
      storeId: _settings.getCloudStoreId(),
    );

    unawaited(_connectWebSocket());
    unawaited(performFullSync());

    _periodicSyncTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      unawaited(performPeriodicTick());
    });
  }

  Future<void> _autoEnrollAndConnect() async {
    if (!_started || _enrollInFlight || !_settings.canAutoEnrollCloud()) return;
    if (_settings.isCloudConfigured()) {
      await reconfigureFromSettings();
      return;
    }
    _enrollInFlight = true;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final baseUrl = _settings.getCloudBaseUrl();
      final storeId = _settings.getCloudStoreId();
      final enrollKey = _settings.getCloudEnrollKey();
      final deviceId = await _settings.getOrCreateDeviceId();
      final storeName = _settings.getStoreName();
      final kioskId = _settings.getKioskId();
      final label = '$storeName #$kioskId';

      final uri = buildHttpUri(baseUrl, storeId, '/devices/enroll');
      final req = await client.postUrl(uri);
      req.headers.set('Content-Type', 'application/json; charset=utf-8');
      req.headers.set('Accept', 'application/json');
      final payload = utf8.encode(jsonEncode({
        'enrollKey': enrollKey,
        'deviceId': deviceId,
        'label': label,
      }));
      req.contentLength = payload.length;
      req.add(payload);

      final resp = await req.close().timeout(const Duration(seconds: 15));
      final body = await resp.transform(utf8.decoder).join();
      if (resp.statusCode >= 200 && resp.statusCode < 300 && body.isNotEmpty) {
        final decoded = jsonDecode(body);
        final token = decoded is Map ? decoded['deviceToken']?.toString().trim() ?? '' : '';
        if (token.isNotEmpty) {
          await _settings.saveCloudPairing(
            enabled: true,
            baseUrl: baseUrl,
            storeId: storeId,
            deviceToken: token,
          );
          _enrollInFlight = false;
          _enrollAttempt = 0;
          await reconfigureFromSettings();
          return;
        }
      }
      statusNotifier.value = statusNotifier.value.copyWith(
        state: CloudLinkState.error,
        lastError: 'Auto-enroll failed: HTTP ${resp.statusCode}',
      );
      _scheduleEnrollRetry();
    } catch (e) {
      debugPrint('CloudSyncService auto-enroll error: $e');
      statusNotifier.value = statusNotifier.value.copyWith(
        state: CloudLinkState.reconnecting,
        lastError: e.toString(),
      );
      _scheduleEnrollRetry();
    } finally {
      client.close(force: true);
      _enrollInFlight = false;
    }
  }

  void _scheduleEnrollRetry() {
    if (!_started || !_settings.canAutoEnrollCloud()) return;
    _enrollRetryTimer?.cancel();
    final delay = computeBackoffDelay(_enrollAttempt, jitterFraction: _rng.nextDouble());
    _enrollAttempt = min(_enrollAttempt + 1, 6);
    _enrollRetryTimer = Timer(delay, () {
      unawaited(_autoEnrollAndConnect());
    });
  }

  void dispose() {
    _started = false;
    _disconnectSocket(scheduleReconnect: false);
    _enrollRetryTimer?.cancel();
    _enrollRetryTimer = null;
    _periodicSyncTimer?.cancel();
    _periodicSyncTimer = null;
  }

  Future<void> _propagateCredentialsToSupervisor() async {
    if (!Platform.isAndroid) return;
    final deviceId = await _settings.getOrCreateDeviceId();
    await OtaSupervisorService.instance.updateConfig({
      'cloudEnabled': _settings.isCloudEnabled(),
      'cloudBaseUrl': _settings.getCloudBaseUrl(),
      'cloudStoreId': _settings.getCloudStoreId(),
      'cloudDeviceId': deviceId,
      'cloudDeviceToken': _settings.getCloudDeviceToken(),
      'cloudEnrollKey': _settings.getCloudEnrollKey(),
    });
  }

  Future<void> _connectWebSocket() async {
    if (!_started || !_settings.isCloudConfigured()) return;
    final baseUrl = _settings.getCloudBaseUrl();
    final storeId = _settings.getCloudStoreId();
    final token = _settings.getCloudDeviceToken();
    final wsUri = buildWebSocketUri(baseUrl, storeId);

    statusNotifier.value = statusNotifier.value.copyWith(
      state: _reconnectAttempt == 0 ? CloudLinkState.connecting : CloudLinkState.reconnecting,
      baseUrl: baseUrl,
      storeId: storeId,
    );

    try {
      final ws = await WebSocket.connect(
        wsUri.toString(),
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 12));

      if (!_started || !_settings.isCloudConfigured()) {
        await ws.close(1000, 'disabled');
        return;
      }

      _socket = ws;
      _reconnectAttempt = 0;
      statusNotifier.value = statusNotifier.value.copyWith(
        state: CloudLinkState.connected,
        clearError: true,
      );

      _socketSub = ws.listen(
        _onSocketMessage,
        onError: (Object err) {
          debugPrint('CloudSyncService WS error: $err');
          statusNotifier.value = statusNotifier.value.copyWith(
            state: CloudLinkState.error,
            lastError: err.toString(),
          );
          _disconnectSocket(scheduleReconnect: true);
        },
        onDone: () {
          debugPrint('CloudSyncService WS closed (code=${ws.closeCode} reason=${ws.closeReason})');
          _disconnectSocket(scheduleReconnect: true);
        },
        cancelOnError: true,
      );

      // Edge-handled auto-response heartbeat ("ping" -> "pong" without waking DO)
      _pingTimer?.cancel();
      _pingTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        try {
          _socket?.add('ping');
        } catch (_) {}
      });

      // Immediately announce Kiosk telemetry over WS
      unawaited(sendHeartbeatOverSocket());
    } catch (e) {
      debugPrint('CloudSyncService WS connect failed: $e');
      statusNotifier.value = statusNotifier.value.copyWith(
        state: CloudLinkState.error,
        lastError: e.toString(),
      );
      _scheduleReconnect();
    }
  }

  void _disconnectSocket({required bool scheduleReconnect}) {
    _pingTimer?.cancel();
    _pingTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _socketSub?.cancel();
    _socketSub = null;
    try {
      _socket?.close(1000, 'reconnect');
    } catch (_) {}
    _socket = null;

    if (scheduleReconnect && _started && _settings.isCloudConfigured()) {
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    final delay = computeBackoffDelay(_reconnectAttempt, jitterFraction: _rng.nextDouble());
    _reconnectAttempt = min(_reconnectAttempt + 1, 6);
    _reconnectTimer = Timer(delay, () {
      unawaited(_connectWebSocket());
    });
  }

  void _onSocketMessage(dynamic raw) {
    if (raw is! String) return;
    if (raw == 'pong') return;

    Map<String, dynamic> msg;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      msg = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }

    final type = msg['type']?.toString();
    switch (type) {
      case 'command':
        final cmd = msg['command'];
        if (cmd is Map) {
          unawaited(_executeCommand(Map<String, dynamic>.from(cmd)));
        }
        break;
      case 'products_updated':
        unawaited(syncProductsBidirectional());
        break;
      case 'config_updated':
        final cfg = msg['config'];
        final rev = (msg['rev'] as num?)?.toInt();
        if (cfg is Map) {
          unawaited(_applyRemoteConfig(Map<String, dynamic>.from(cfg), rev: rev));
        } else {
          unawaited(pullConfigFromCloud());
        }
        break;
      case 'qr_updated':
        unawaited(pullPaymentQrsFromCloud());
        break;
      case 'heartbeat_ack':
        statusNotifier.value = statusNotifier.value.copyWith(
          lastHeartbeatMs: DateTime.now().millisecondsSinceEpoch,
          clearError: true,
        );
        final configRev = (msg['configRev'] as num?)?.toInt() ?? 0;
        final qrRev = (msg['qrRev'] as num?)?.toInt() ?? 0;
        if (configRev > _settings.getCloudConfigRev()) {
          unawaited(pullConfigFromCloud());
        }
        if (qrRev > _settings.getCloudQrRev()) {
          unawaited(pullPaymentQrsFromCloud());
        }
        final pending = msg['pendingCommands'];
        if (pending is List) {
          for (final item in pending) {
            if (item is Map) {
              unawaited(_executeCommand(Map<String, dynamic>.from(item)));
            }
          }
        }
        break;
    }
  }

  static String _truncateText(Object? raw, {int maxLen = 280}) {
    if (raw == null) return '';
    final s = raw.toString().trim();
    if (s.length <= maxLen) return s;
    return '${s.substring(0, maxLen)}…';
  }

  static Map<String, dynamic>? _compactNotification(Map<String, dynamic>? raw) {
    if (raw == null || raw.isEmpty) return null;
    final out = <String, dynamic>{};
    final pkg = _truncateText(raw['package'], maxLen: 80);
    if (pkg.isNotEmpty) out['package'] = pkg;
    final title = _truncateText(raw['title']);
    if (title.isNotEmpty) out['title'] = title;
    final text = _truncateText(raw['text']);
    if (text.isNotEmpty) out['text'] = text;
    final bigText = _truncateText(raw['bigText']);
    if (bigText.isNotEmpty && bigText != text) out['bigText'] = bigText;
    final subText = _truncateText(raw['subText'], maxLen: 120);
    if (subText.isNotEmpty) out['subText'] = subText;
    final category = _truncateText(raw['category'], maxLen: 40);
    if (category.isNotEmpty) out['category'] = category;
    final postTime = (raw['postTime'] as num?)?.toInt();
    if (postTime != null && postTime > 0) out['postTime'] = postTime;
    return out.isEmpty ? null : out;
  }

  /// Records the latest payment amount mismatch event and pushes it to Cloud immediately.
  void recordPaymentMismatch(PaymentMismatchEvent event) {
    _lastPaymentMismatch = {
      'providerPackage': event.providerPackage,
      'expectedYuan': double.parse(event.expectedYuan.toStringAsFixed(2)),
      'parsedYuan': double.parse(event.parsedYuan.toStringAsFixed(2)),
      'diffYuan': double.parse(event.diffYuan.toStringAsFixed(2)),
      'combinedText': _truncateText(event.combinedText, maxLen: 320),
      'timestampMs': DateTime.now().millisecondsSinceEpoch,
    };
    if (_settings.isCloudConfigured()) {
      unawaited(sendHeartbeatOverSocket());
    }
  }

  Future<Map<String, dynamic>> _buildNotificationDiagnostics() async {
    var enabled = false;
    Map<String, dynamic>? lastWechat;
    Map<String, dynamic>? lastWechatPayment;
    Map<String, dynamic>? lastAlipay;
    Map<String, dynamic>? lastAlipayPayment;
    final activeList = <Map<String, dynamic>>[];

    try {
      enabled = await _notificationListener.isEnabled();
      final results = await Future.wait<dynamic>([
        _notificationListener.getLatestWechatNotification(),
        _notificationListener.getLatestWechatPaymentNotification(),
        _notificationListener.getLatestAlipayNotification(),
        _notificationListener.getLatestAlipayPaymentNotification(),
        _notificationListener.getActiveWechatNotificationsSnapshot(),
        _notificationListener.getActiveAlipayNotificationsSnapshot(),
      ]);
      lastWechat = _compactNotification(results[0] as Map<String, dynamic>?);
      lastWechatPayment = _compactNotification(results[1] as Map<String, dynamic>?);
      lastAlipay = _compactNotification(results[2] as Map<String, dynamic>?);
      lastAlipayPayment = _compactNotification(results[3] as Map<String, dynamic>?);

      final combinedActive = <Map<String, dynamic>>[
        ...(results[4] as List<Map<String, dynamic>>),
        ...(results[5] as List<Map<String, dynamic>>),
      ];
      combinedActive.sort((a, b) {
        final ta = (a['postTime'] as num?)?.toInt() ?? 0;
        final tb = (b['postTime'] as num?)?.toInt() ?? 0;
        return tb.compareTo(ta);
      });
      for (final item in combinedActive.take(6)) {
        final compact = _compactNotification(item);
        if (compact != null) activeList.add(compact);
      }
    } catch (e) {
      debugPrint('CloudSyncService notification diagnostics error: $e');
    }

    return {
      'enabled': enabled,
      'lastWechat': ?lastWechat,
      'lastWechatPayment': ?lastWechatPayment,
      'lastAlipay': ?lastAlipay,
      'lastAlipayPayment': ?lastAlipayPayment,
      if (activeList.isNotEmpty) 'activeSnapshot': activeList,
      'lastMismatch': ?_lastPaymentMismatch,
      'capturedAtMs': DateTime.now().millisecondsSinceEpoch,
    };
  }

  Future<Map<String, dynamic>> _buildTelemetryPayload() async {
    final snapshot = await OtaSupervisorService.instance.getSnapshotStatus();
    final ownVer = snapshot['kioskOwnVersion'] is Map
        ? Map<String, dynamic>.from(snapshot['kioskOwnVersion'] as Map)
        : <String, dynamic>{};
    final kState = snapshot['kioskState'] is Map
        ? Map<String, dynamic>.from(snapshot['kioskState'] as Map)
        : <String, dynamic>{};
    final sup = snapshot['supervisor'] is Map
        ? Map<String, dynamic>.from(snapshot['supervisor'] as Map)
        : <String, dynamic>{};
    final notifDiag = await _buildNotificationDiagnostics();

    return {
      'agent': 'kiosk',
      'kioskVersionCode': (ownVer['versionCode'] as num?)?.toInt() ?? 0,
      'kioskVersionName': ownVer['versionName']?.toString() ?? '',
      'supervisorVersionCode': (sup['supervisorVersionCode'] as num?)?.toInt() ?? 0,
      'supervisorVersionName': sup['supervisorVersionName']?.toString() ?? '',
      'cartEmpty': kState['cartEmpty'] ?? true,
      'hasPendingPayment': kState['hasPendingPayment'] ?? false,
      'isForeground': kState['isForeground'] ?? true,
      'notificationListenerBound': notifDiag['enabled'] == true,
      'ip': KioskServerService.instance.ipAddress ?? '',
      'extra': {
        'storeName': _settings.getStoreName(),
        'kioskId': _settings.getKioskId(),
        'lanPort': KioskServerService.instance.port,
        'notifications': notifDiag,
      },
    };
  }

  Future<void> sendHeartbeatOverSocket() async {
    if (!_settings.isCloudConfigured()) return;
    final payload = await _buildTelemetryPayload();
    final ws = _socket;
    if (ws != null && ws.readyState == WebSocket.open) {
      try {
        ws.add(jsonEncode({'type': 'heartbeat', 'payload': payload}));
        return;
      } catch (_) {}
    }
    // HTTP fallback if WS is reconnecting
    final res = await _postJson('/device/heartbeat', payload);
    if (res != null) {
      statusNotifier.value = statusNotifier.value.copyWith(
        lastHeartbeatMs: DateTime.now().millisecondsSinceEpoch,
        clearError: true,
      );
      final pending = res['pendingCommands'];
      if (pending is List) {
        for (final item in pending) {
          if (item is Map) {
            unawaited(_executeCommand(Map<String, dynamic>.from(item)));
          }
        }
      }
    }
  }

  Future<void> performPeriodicTick() async {
    if (!_settings.isCloudConfigured()) return;
    await sendHeartbeatOverSocket();
    await pushOrdersToCloud();
  }

  /// Called immediately after a customer completes/cancels/times out checkout.
  /// Pushes unsynced orders and decremented stock in <1s without waiting for periodic ticks.
  Future<void> notifyOrderSettled({bool stockChanged = true}) async {
    if (!_settings.isCloudConfigured()) return;
    try {
      await pushOrdersToCloud();
      if (stockChanged) {
        await syncProductsBidirectional();
      }
      await sendHeartbeatOverSocket();
    } catch (e) {
      debugPrint('CloudSyncService notifyOrderSettled error: $e');
    }
  }

  /// Pushes LAN-modified store config upward so Cloud & Web Console stay consistent.
  Future<bool> pushLocalConfigToCloud() async {
    if (!_settings.isCloudConfigured()) return false;
    final res = await _putJson('/devices/me/config', {
      'config': _settings.exportStoreConfig(),
      'force': true,
    });
    if (res == null) return false;
    final rev = (res['rev'] as num?)?.toInt();
    if (rev != null) {
      await _settings.setCloudConfigRev(rev);
    }
    return true;
  }

  /// Pushes a LAN-uploaded payment QR image upward to CloudServer.
  Future<bool> pushPaymentQrToCloud(String provider, Uint8List bytes) async {
    if (!_settings.isCloudConfigured()) return false;
    final cleanProv = provider.trim().toLowerCase();
    if (cleanProv.isEmpty || bytes.isEmpty) return false;
    final res = await _putBytes(
      '/devices/me/qrs/${Uri.encodeComponent(cleanProv)}',
      bytes,
      contentType: 'image/png',
    );
    if (res == null) return false;
    final rev = (res['rev'] as num?)?.toInt();
    if (rev != null) {
      await _settings.setCloudQrRev(rev);
    }
    return true;
  }

  /// Deletes a LAN-removed payment QR from CloudServer so it does not resurrect.
  Future<bool> deletePaymentQrInCloud(String provider) async {
    if (!_settings.isCloudConfigured()) return false;
    final cleanProv = provider.trim().toLowerCase();
    if (cleanProv.isEmpty) return false;
    final res = await _deleteJson('/devices/me/qrs/${Uri.encodeComponent(cleanProv)}');
    if (res == null) return false;
    final rev = (res['rev'] as num?)?.toInt();
    if (rev != null) {
      await _settings.setCloudQrRev(rev);
    }
    return true;
  }

  Future<void> performFullSync() async {
    if (!_settings.isCloudConfigured() || _syncInFlight) return;
    _syncInFlight = true;
    try {
      await syncProductsBidirectional();
      await pushOrdersToCloud();
      await _reconcileConfigWithCloud();
      await _reconcileQrsWithCloud();
      statusNotifier.value = statusNotifier.value.copyWith(
        lastSyncMs: DateTime.now().millisecondsSinceEpoch,
        clearError: true,
      );
    } catch (e) {
      debugPrint('CloudSyncService performFullSync error: $e');
      statusNotifier.value = statusNotifier.value.copyWith(lastError: e.toString());
    } finally {
      _syncInFlight = false;
    }
  }

  Future<void> _reconcileConfigWithCloud() async {
    final res = await _getJson('/devices/me/config');
    if (res == null) return;
    final rev = (res['rev'] as num?)?.toInt() ?? 0;
    final cfg = res['config'];
    if (rev == 0) {
      // Seed brand-new cloud store with local Kiosk config instead of leaving Cloud blank
      await pushLocalConfigToCloud();
      return;
    }
    if (rev > _settings.getCloudConfigRev() && cfg is Map && cfg.isNotEmpty) {
      await _applyRemoteConfig(Map<String, dynamic>.from(cfg), rev: rev);
    }
  }

  Future<void> _reconcileQrsWithCloud() async {
    final listRes = await _getJson('/devices/me/qrs');
    if (listRes == null) return;
    final rev = (listRes['rev'] as num?)?.toInt() ?? 0;
    if (rev == 0) {
      // Seed brand-new cloud store with any local QRs already configured on Kiosk
      final localQrs = _settings.getPaymentQrs();
      for (final entry in localQrs.entries) {
        try {
          final clean = entry.value.contains(',') ? entry.value.split(',').last : entry.value;
          final bytes = base64Decode(clean);
          if (bytes.isNotEmpty) {
            await pushPaymentQrToCloud(entry.key, bytes);
          }
        } catch (_) {}
      }
      return;
    }
    if (rev > _settings.getCloudQrRev()) {
      await pullPaymentQrsFromCloud();
    }
  }

  Future<bool> syncProductsBidirectional() async {
    if (!_settings.isCloudConfigured()) return false;
    final localProducts = await DatabaseHelper.instance.getAllProducts(includeDeleted: true);
    final res = await _postJson('/products/sync', {
      'products': localProducts.map((p) => p.toJson()).toList(),
    });
    if (res == null) return false;
    final remoteList = res['products'];
    if (remoteList is List) {
      final parsed = remoteList
          .whereType<Map>()
          .map((m) => Product.fromJson(Map<String, dynamic>.from(m)))
          .where((p) => p.barcode.trim().isNotEmpty)
          .toList();
      if (parsed.isNotEmpty) {
        await DatabaseHelper.instance.syncProductsBatch(parsed, replace: false);
      }
    }
    return true;
  }

  Future<bool> pushOrdersToCloud() async {
    if (!_settings.isCloudConfigured()) return false;
    final unsynced = await DatabaseHelper.instance.getUnsyncedOrders(limit: 200);
    if (unsynced.isEmpty) return true;
    final payload = unsynced.map((o) => o.toMap()).toList();
    final res = await _postJson('/orders/push', {'orders': payload});
    if (res == null) return false;
    await DatabaseHelper.instance.markOrdersSynced(unsynced.map((o) => o.id).toList());
    return true;
  }

  Future<bool> pullConfigFromCloud() async {
    if (!_settings.isCloudConfigured()) return false;
    final res = await _getJson('/devices/me/config');
    if (res == null) return false;
    final cfg = res['config'];
    final rev = (res['rev'] as num?)?.toInt();
    if (cfg is Map && cfg.isNotEmpty) {
      await _applyRemoteConfig(Map<String, dynamic>.from(cfg), rev: rev);
    } else if (rev != null) {
      await _settings.setCloudConfigRev(rev);
    }
    return true;
  }

  Future<void> _applyRemoteConfig(Map<String, dynamic> cfg, {int? rev}) async {
    await _settings.applyStoreConfig(cfg);
    if (rev != null) {
      await _settings.setCloudConfigRev(rev);
    }
  }

  Future<bool> pullPaymentQrsFromCloud() async {
    if (!_settings.isCloudConfigured()) return false;
    final listRes = await _getJson('/devices/me/qrs');
    if (listRes == null) return false;
    final rev = (listRes['rev'] as num?)?.toInt();
    final items = listRes['items'] is List ? listRes['items'] as List : const [];

    final remoteProviders = <String>{};
    for (final raw in items) {
      if (raw is! Map) continue;
      final provider = raw['provider']?.toString().trim().toLowerCase() ?? '';
      if (provider.isEmpty) continue;
      remoteProviders.add(provider);
      final bytes = await _getBytes(
        '/devices/me/qrs/${Uri.encodeComponent(provider)}',
      );
      if (bytes != null && bytes.isNotEmpty) {
        await _settings.setPaymentQrForProvider(provider, base64Encode(bytes));
      }
    }

    // Remove local providers that were deleted in cloud (only if cloud has rev > 0)
    if ((rev ?? 0) > 0) {
      final currentLocal = _settings.getPaymentQrs().keys.toList();
      for (final localProv in currentLocal) {
        if (!remoteProviders.contains(localProv)) {
          await _settings.removePaymentQrForProvider(localProv);
        }
      }
      await _settings.setCloudQrRev(rev!);
    }
    return true;
  }

  Future<Map<String, dynamic>?> uploadBackupToCloud() async {
    if (!_settings.isCloudConfigured()) return null;
    final snapshotOk = await OtaSupervisorService.instance.createPreOtaDbSnapshot();
    if (!snapshotOk) return null;

    final dbPath = await getDatabasesPath();
    final backupFile = File(p.join(dbPath, 'kiosk_pre_ota_backup.db'));
    if (!await backupFile.exists()) return null;
    final bytes = await backupFile.readAsBytes();
    return _putBytes(
      '/devices/me/backups',
      bytes,
      contentType: 'application/x-sqlite3',
    );
  }

  Future<bool> _restoreBackupFromSignedUrl(String signedUrl) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    File? tempFile;
    try {
      final req = await client.getUrl(Uri.parse(signedUrl));
      final resp = await req.close().timeout(const Duration(seconds: 45));
      if (resp.statusCode != 200) return false;
      final bytes = await consolidateHttpClientResponseBytes(resp);
      if (bytes.isEmpty) return false;

      final dbPath = await getDatabasesPath();
      tempFile = File(p.join(dbPath, 'cloud_restore_${DateTime.now().millisecondsSinceEpoch}.db'));
      await tempFile.writeAsBytes(bytes, flush: true);

      final restoredMeta = await DatabaseHelper.instance.restoreProductsFromBackup(tempFile.path);
      if (restoredMeta.isNotEmpty) {
        await _settings.restoreFromAppMeta(restoredMeta);
      }
      RestoreNotifier.instance.notifyRestored();
      return true;
    } catch (e) {
      debugPrint('CloudSyncService restoreBackup error: $e');
      return false;
    } finally {
      client.close(force: true);
      if (tempFile != null) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> _executeCommand(Map<String, dynamic> cmd) async {
    final id = cmd['id']?.toString() ?? '';
    final type = cmd['type']?.toString() ?? '';
    final safeOnly = cmd['safeOnly'] != false;
    final payload = cmd['payload'] is Map
        ? Map<String, dynamic>.from(cmd['payload'] as Map)
        : <String, dynamic>{};
    if (id.isEmpty || type.isEmpty) return;

    await _ackCommand(id, 'running', {'agent': 'kiosk'});

    try {
      switch (type) {
        case 'sync_products':
          final ok = await syncProductsBidirectional();
          await _ackCommand(id, ok ? 'succeeded' : 'failed', {'ok': ok});
          return;
        case 'sync_config':
          final ok = await pullConfigFromCloud();
          await _ackCommand(id, ok ? 'succeeded' : 'failed', {'ok': ok});
          return;
        case 'sync_qrs':
          final ok = await pullPaymentQrsFromCloud();
          await _ackCommand(id, ok ? 'succeeded' : 'failed', {'ok': ok});
          return;
        case 'fetch_diagnostics':
          await sendHeartbeatOverSocket();
          final diag = await _buildNotificationDiagnostics();
          await _ackCommand(id, 'succeeded', {
            'agent': 'kiosk',
            'notifications': diag,
          });
          return;
        case 'backup_now':
          final uploaded = await uploadBackupToCloud();
          await _ackCommand(
            id,
            uploaded != null ? 'succeeded' : 'failed',
            uploaded ?? {'error': 'Backup creation or upload failed'},
          );
          return;
        case 'restore_backup':
          final signedUrl = payload['signedUrl']?.toString() ?? '';
          if (signedUrl.isEmpty) {
            await _ackCommand(id, 'failed', {'error': 'Missing signedUrl in payload'});
            return;
          }
          final snap = await OtaSupervisorService.instance.getSnapshotStatus();
          final kState = snap['kioskState'] is Map
              ? Map<String, dynamic>.from(snap['kioskState'] as Map)
              : const <String, dynamic>{};
          final isBusy = kState['hasPendingPayment'] == true || kState['cartEmpty'] == false;
          if (safeOnly && isBusy) {
            await _ackCommand(id, 'failed', {
              'error': 'Customer checkout in progress; retry when kiosk is idle',
            });
            return;
          }
          final ok = await _restoreBackupFromSignedUrl(signedUrl);
          await _ackCommand(id, ok ? 'succeeded' : 'failed', {'restored': ok});
          return;
        case 'reboot':
          final snap = await OtaSupervisorService.instance.getSnapshotStatus();
          final kState = snap['kioskState'] is Map
              ? Map<String, dynamic>.from(snap['kioskState'] as Map)
              : const <String, dynamic>{};
          final isBusy = kState['hasPendingPayment'] == true || kState['cartEmpty'] == false;
          if (safeOnly && isBusy) {
            // Queue deferred reboot in Supervisor; ack as 'deferred' instead of falsely 'succeeded'
            await OtaSupervisorService.instance.rebootDevice(forceImmediate: false);
            await _ackCommand(id, 'deferred', {
              'forwardedTo': 'supervisor',
              'reason': 'Customer checkout active; queued for automatic reboot once idle',
            });
            return;
          }
          final sent = await OtaSupervisorService.instance.rebootDevice(forceImmediate: !safeOnly);
          await _ackCommand(
            id,
            sent ? 'succeeded' : 'failed',
            {'forwardedTo': 'supervisor', 'forceImmediate': !safeOnly, 'ok': sent},
          );
          return;
        case 'ota_check':
          final ok = await OtaSupervisorService.instance.checkNow();
          await _ackCommand(id, ok ? 'succeeded' : 'failed', {'forwardedTo': 'supervisor', 'ok': ok});
          return;
        case 'ota_system_confirm':
          if (_settings.getPendingPaymentOrderId() != null) {
            await _ackCommand(id, 'failed', {
              'error': 'Kiosk has a pending payment; cannot start system OTA',
            });
            return;
          }
          final bypass = payload['bypassPowerCheck'] == true;
          final ok = await OtaSupervisorService.instance.confirmSystemOta(bypassPowerCheck: bypass);
          if (!ok) {
            await _ackCommand(id, 'failed', {'error': 'Pre-OTA snapshot or Supervisor handoff failed'});
            return;
          }
          // Wait briefly for Supervisor status broadcast to reflect real validation error (e.g., low battery / no staged pkg)
          await Future.delayed(const Duration(milliseconds: 1200));
          final afterStatus = OtaSupervisorService.instance.latestStatus;
          final sysOta = afterStatus?['systemOta'] is Map
              ? Map<String, dynamic>.from(afterStatus!['systemOta'] as Map)
              : const <String, dynamic>{};
          final sysErr = sysOta['lastError']?.toString() ?? afterStatus?['lastError']?.toString();
          final sysState = sysOta['state']?.toString() ?? '';
          if (sysState == 'error' || (sysErr != null && sysErr.isNotEmpty && sysState != 'installing')) {
            await _ackCommand(id, 'failed', {'error': sysErr ?? 'System OTA rejected by Supervisor', 'state': sysState});
          } else {
            await _ackCommand(id, 'succeeded', {'forwardedTo': 'supervisor', 'state': sysState});
          }
          return;
        case 'ota_system_cancel':
          final ok = await OtaSupervisorService.instance.cancelSystemOta();
          await _ackCommand(id, ok ? 'succeeded' : 'failed', {'forwardedTo': 'supervisor', 'ok': ok});
          return;
        case 'pause_watchdog':
          final ms = (payload['durationMs'] as num?)?.toInt() ?? 15 * 60 * 1000;
          final ok = await OtaSupervisorService.instance.pauseWatchdog(
            duration: Duration(milliseconds: ms.clamp(10000, 6 * 3600 * 1000)),
            reason: payload['reason']?.toString() ?? 'cloud_admin',
          );
          await _ackCommand(id, ok ? 'succeeded' : 'failed', {'ok': ok});
          return;
        case 'resume_watchdog':
          final ok = await OtaSupervisorService.instance.resumeWatchdog();
          await _ackCommand(id, ok ? 'succeeded' : 'failed', {'ok': ok});
          return;
        case 'update_ota_config':
          final ok = await OtaSupervisorService.instance.updateConfig(payload);
          await _ackCommand(id, ok ? 'succeeded' : 'failed', {'ok': ok});
          return;
        case 'update_pin':
          final newPin = (payload['newPin'] ?? payload['new_pin'] ?? '').toString().trim();
          if (!RegExp(r'^[0-9]{4,6}$').hasMatch(newPin)) {
            await _ackCommand(id, 'failed', {'error': 'PIN must be 4 to 6 numeric digits'});
            return;
          }
          await _settings.setPin(newPin);
          KioskServerService.instance.updateActivePin(newPin);
          await _ackCommand(id, 'succeeded', {'message': 'Admin PIN updated'});
          return;
        case 'relaunch_kiosk':
          final ok = await OtaSupervisorService.instance.wakeSupervisor();
          await _ackCommand(id, ok ? 'succeeded' : 'failed', {'ok': ok});
          return;
        default:
          await _ackCommand(id, 'failed', {'error': 'Unsupported command: $type'});
      }
    } catch (e) {
      await _ackCommand(id, 'failed', {'error': e.toString()});
    }
  }

  Future<void> _ackCommand(String commandId, String status, Map<String, dynamic> result) async {
    final ws = _socket;
    if (ws != null && ws.readyState == WebSocket.open) {
      try {
        ws.add(jsonEncode({
          'type': 'command_ack',
          'commandId': commandId,
          'status': status,
          'result': result,
        }));
        return;
      } catch (_) {}
    }
    await _postJson('/device/commands/${Uri.encodeComponent(commandId)}/ack', {
      'status': status,
      'result': result,
    });
  }

  // ==================== Lightweight Native dart:io HTTP Helpers ====================

  Future<Map<String, dynamic>?> _getJson(String subPath) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = buildHttpUri(_settings.getCloudBaseUrl(), _settings.getCloudStoreId(), subPath);
      final req = await client.getUrl(uri);
      req.headers.set('Authorization', 'Bearer ${_settings.getCloudDeviceToken()}');
      req.headers.set('Accept', 'application/json');
      final resp = await req.close().timeout(const Duration(seconds: 15));
      final body = await resp.transform(utf8.decoder).join();
      if (resp.statusCode >= 200 && resp.statusCode < 300 && body.isNotEmpty) {
        final decoded = jsonDecode(body);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
      return null;
    } catch (e) {
      debugPrint('CloudSyncService GET $subPath error: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<Uint8List?> _getBytes(String subPath) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = buildHttpUri(_settings.getCloudBaseUrl(), _settings.getCloudStoreId(), subPath);
      final req = await client.getUrl(uri);
      req.headers.set('Authorization', 'Bearer ${_settings.getCloudDeviceToken()}');
      final resp = await req.close().timeout(const Duration(seconds: 20));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return await consolidateHttpClientResponseBytes(resp);
      }
      return null;
    } catch (e) {
      debugPrint('CloudSyncService GET bytes $subPath error: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>?> _postJson(String subPath, Map<String, dynamic> body) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = buildHttpUri(_settings.getCloudBaseUrl(), _settings.getCloudStoreId(), subPath);
      final req = await client.postUrl(uri);
      req.headers.set('Authorization', 'Bearer ${_settings.getCloudDeviceToken()}');
      req.headers.set('Content-Type', 'application/json; charset=utf-8');
      req.headers.set('Accept', 'application/json');
      final bytes = utf8.encode(jsonEncode(body));
      req.contentLength = bytes.length;
      req.add(bytes);
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final respBody = await resp.transform(utf8.decoder).join();
      if (resp.statusCode >= 200 && resp.statusCode < 300 && respBody.isNotEmpty) {
        final decoded = jsonDecode(respBody);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
      return null;
    } catch (e) {
      debugPrint('CloudSyncService POST $subPath error: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>?> _putJson(String subPath, Map<String, dynamic> body) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = buildHttpUri(_settings.getCloudBaseUrl(), _settings.getCloudStoreId(), subPath);
      final req = await client.putUrl(uri);
      req.headers.set('Authorization', 'Bearer ${_settings.getCloudDeviceToken()}');
      req.headers.set('Content-Type', 'application/json; charset=utf-8');
      req.headers.set('Accept', 'application/json');
      final bytes = utf8.encode(jsonEncode(body));
      req.contentLength = bytes.length;
      req.add(bytes);
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final respBody = await resp.transform(utf8.decoder).join();
      if (resp.statusCode >= 200 && resp.statusCode < 300 && respBody.isNotEmpty) {
        final decoded = jsonDecode(respBody);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
      return null;
    } catch (e) {
      debugPrint('CloudSyncService PUT JSON $subPath error: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>?> _deleteJson(String subPath) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = buildHttpUri(_settings.getCloudBaseUrl(), _settings.getCloudStoreId(), subPath);
      final req = await client.deleteUrl(uri);
      req.headers.set('Authorization', 'Bearer ${_settings.getCloudDeviceToken()}');
      req.headers.set('Accept', 'application/json');
      final resp = await req.close().timeout(const Duration(seconds: 15));
      final respBody = await resp.transform(utf8.decoder).join();
      if (resp.statusCode >= 200 && resp.statusCode < 300 && respBody.isNotEmpty) {
        final decoded = jsonDecode(respBody);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
      return null;
    } catch (e) {
      debugPrint('CloudSyncService DELETE $subPath error: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>?> _putBytes(
    String subPath,
    Uint8List bytes, {
    required String contentType,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      final uri = buildHttpUri(_settings.getCloudBaseUrl(), _settings.getCloudStoreId(), subPath);
      final req = await client.putUrl(uri);
      req.headers.set('Authorization', 'Bearer ${_settings.getCloudDeviceToken()}');
      req.headers.set('Content-Type', contentType);
      req.contentLength = bytes.length;
      req.add(bytes);
      final resp = await req.close().timeout(const Duration(seconds: 45));
      final respBody = await resp.transform(utf8.decoder).join();
      if (resp.statusCode >= 200 && resp.statusCode < 300 && respBody.isNotEmpty) {
        final decoded = jsonDecode(respBody);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
      return null;
    } catch (e) {
      debugPrint('CloudSyncService PUT $subPath error: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
