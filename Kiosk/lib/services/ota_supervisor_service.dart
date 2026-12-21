import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class OtaSupervisorService {
  OtaSupervisorService._();

  static final OtaSupervisorService instance = OtaSupervisorService._();

  static const MethodChannel _method = MethodChannel('com.secgo.kiosk/ota');
  static const EventChannel _events = EventChannel('com.secgo.kiosk/ota_events');

  final ValueNotifier<Map<String, dynamic>?> statusNotifier =
      ValueNotifier<Map<String, dynamic>?>(null);
  final ValueNotifier<bool> supervisorInstalledNotifier = ValueNotifier<bool>(false);

  Timer? _heartbeatTimer;
  Timer? _supervisorUpgradeWatchTimer;
  StreamSubscription<dynamic>? _eventSub;

  bool _started = false;
  bool _cartEmpty = true;
  bool _hasPendingPayment = false;
  bool _isForeground = true;
  int _lastSupervisorStatusMs = 0;

  Map<String, dynamic>? get latestStatus => statusNotifier.value;
  bool get isSupervisorInstalled => supervisorInstalledNotifier.value;

  Future<void> start() async {
    if (_started) return;
    _started = true;
    if (!Platform.isAndroid) return;

    try {
      final installed = await _method.invokeMethod<bool>('isSupervisorInstalled') ?? false;
      supervisorInstalledNotifier.value = installed;

      final cached = await _method.invokeMethod<String>('getLastSupervisorStatus');
      if (cached != null && cached.isNotEmpty) {
        _applyStatusJson(cached);
      }

      _eventSub = _events.receiveBroadcastStream().listen(
        _onNativeEvent,
        onError: (e) => debugPrint('OtaSupervisorService event error: $e'),
      );

      if (installed) {
        await wakeSupervisor();
        await sendHeartbeatNow();
      }

      _heartbeatTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        unawaited(_tickMutualWatchdog());
      });
    } catch (e) {
      debugPrint('OtaSupervisorService start failed: $e');
    }
  }

  void dispose() {
    _heartbeatTimer?.cancel();
    _supervisorUpgradeWatchTimer?.cancel();
    _eventSub?.cancel();
    _started = false;
  }

  void updateKioskState({
    bool? cartEmpty,
    bool? hasPendingPayment,
    bool? isForeground,
  }) {
    final changed = (cartEmpty != null && cartEmpty != _cartEmpty) ||
        (hasPendingPayment != null && hasPendingPayment != _hasPendingPayment) ||
        (isForeground != null && isForeground != _isForeground);

    if (cartEmpty != null) _cartEmpty = cartEmpty;
    if (hasPendingPayment != null) _hasPendingPayment = hasPendingPayment;
    if (isForeground != null) _isForeground = isForeground;

    if (changed && _started && Platform.isAndroid) {
      unawaited(sendHeartbeatNow());
    }
  }

  Future<bool> wakeSupervisor() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _method.invokeMethod<bool>('wakeSupervisor') ?? false;
    } catch (e) {
      debugPrint('wakeSupervisor error: $e');
      return false;
    }
  }

  Future<bool> sendHeartbeatNow() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _method.invokeMethod<bool>('sendHeartbeat', {
            'cartEmpty': _cartEmpty,
            'hasPendingPayment': _hasPendingPayment,
            'isForeground': _isForeground,
          }) ??
          false;
    } catch (e) {
      debugPrint('sendHeartbeat error: $e');
      return false;
    }
  }

  Future<bool> requestStatus() async {
    if (!Platform.isAndroid) return false;
    try {
      final installed = await _method.invokeMethod<bool>('isSupervisorInstalled') ?? false;
      supervisorInstalledNotifier.value = installed;
      if (!installed) return false;
      return await _method.invokeMethod<bool>('requestStatus') ?? false;
    } catch (e) {
      debugPrint('requestStatus error: $e');
      return false;
    }
  }

  Future<bool> checkNow() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _method.invokeMethod<bool>('checkNow') ?? false;
    } catch (e) {
      debugPrint('checkNow error: $e');
      return false;
    }
  }

  Future<bool> updateConfig(Map<String, dynamic> config) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _method.invokeMethod<bool>('updateConfig', {
            'payloadJson': jsonEncode(config),
          }) ??
          false;
    } catch (e) {
      debugPrint('updateConfig error: $e');
      return false;
    }
  }

  Future<bool> pauseWatchdog({
    Duration duration = const Duration(minutes: 15),
    String reason = 'admin_maintenance',
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _method.invokeMethod<bool>('pauseWatchdog', {
            'durationMs': duration.inMilliseconds,
            'reason': reason,
          }) ??
          false;
    } catch (e) {
      debugPrint('pauseWatchdog error: $e');
      return false;
    }
  }

  Future<bool> resumeWatchdog() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _method.invokeMethod<bool>('resumeWatchdog') ?? false;
    } catch (e) {
      debugPrint('resumeWatchdog error: $e');
      return false;
    }
  }

  Future<bool> rebootDevice({bool forceImmediate = false}) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _method.invokeMethod<bool>('rebootDevice', {
            'forceImmediate': forceImmediate,
          }) ??
          false;
    } catch (e) {
      debugPrint('rebootDevice error: $e');
      return false;
    }
  }

  Future<bool> confirmSystemOta({bool bypassPowerCheck = false}) async {
    if (!Platform.isAndroid) return false;
    final snapshotOk = await createPreOtaDbSnapshot();
    if (!snapshotOk) {
      debugPrint('confirmSystemOta aborted: pre-OTA DB snapshot failed');
      return false;
    }
    try {
      return await _method.invokeMethod<bool>('confirmSystemOta', {
            'bypassPowerCheck': bypassPowerCheck,
          }) ??
          false;
    } catch (e) {
      debugPrint('confirmSystemOta error: $e');
      return false;
    }
  }

  Future<bool> cancelSystemOta() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _method.invokeMethod<bool>('cancelSystemOta') ?? false;
    } catch (e) {
      debugPrint('cancelSystemOta error: $e');
      return false;
    }
  }

  Future<String?> getStagingDirPath() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _method.invokeMethod<String>('getStagingDirPath');
    } catch (e) {
      debugPrint('getStagingDirPath error: $e');
      return null;
    }
  }

  Future<bool> pushLocalPackage({
    required String filePath,
    required String target,
    String? expectedSha256,
    bool immediate = true,
    String? romVersion,
    String? releaseNotes,
  }) async {
    if (!Platform.isAndroid) return false;
    if (target == 'kiosk') {
      final snapshotOk = await createPreOtaDbSnapshot();
      if (!snapshotOk) {
        debugPrint('pushLocalPackage aborted: pre-OTA DB snapshot failed');
        return false;
      }
    }
    try {
      return await _method.invokeMethod<bool>('pushLocalPackage', {
            'filePath': filePath,
            'target': target,
            'expectedSha256': expectedSha256,
            'immediate': immediate,
            'romVersion': romVersion,
            'releaseNotes': releaseNotes,
          }) ??
          false;
    } catch (e) {
      debugPrint('pushLocalPackage error: $e');
      return false;
    }
  }

  Future<Map<String, dynamic>> getSnapshotStatus() async {
    Map<String, dynamic> ownVersion = {};
    if (Platform.isAndroid) {
      try {
        final raw = await _method.invokeMethod<Map<dynamic, dynamic>>('getOwnVersionInfo');
        if (raw != null) {
          ownVersion = Map<String, dynamic>.from(raw);
        }
      } catch (_) {}
    }

    return {
      'supervisorInstalled': isSupervisorInstalled,
      'supervisorOnline': _isSupervisorOnline(),
      'lastSupervisorStatusMs': _lastSupervisorStatusMs,
      'kioskOwnVersion': ownVersion,
      'kioskState': {
        'cartEmpty': _cartEmpty,
        'hasPendingPayment': _hasPendingPayment,
        'isForeground': _isForeground,
      },
      'supervisor': latestStatus,
    };
  }

  Future<bool> reportDbBackupResult(bool success) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _method.invokeMethod<bool>('reportDbBackupResult', {
            'success': success,
          }) ??
          false;
    } catch (e) {
      debugPrint('reportDbBackupResult error: $e');
      return false;
    }
  }

  Future<bool> createPreOtaDbSnapshot() async {
    try {
      // Always mirror payment QRs and store config into SQLite before snapshotting.
      try {
        await SettingsService().mirrorToDatabase();
      } catch (_) {}

      final dbPath = await getDatabasesPath();
      final backupFile = File(p.join(dbPath, 'kiosk_pre_ota_backup.db'));
      if (await backupFile.exists()) {
        await backupFile.delete();
      }
      final db = await DatabaseHelper.instance.database;
      try {
        await db.execute("VACUUM INTO '${backupFile.path}'");
      } catch (_) {
        await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
        final mainDb = File(p.join(dbPath, 'kiosk.db'));
        if (await mainDb.exists()) {
          await mainDb.copy(backupFile.path);
        }
      }

      // Maintain 7-day rolling cold backups under auto_backups/ to protect against sudden power loss.
      final ok = await backupFile.exists() && await backupFile.length() > 0;
      if (ok) {
        final rollingDir = Directory(p.join(dbPath, 'auto_backups'));
        if (!await rollingDir.exists()) {
          await rollingDir.create(recursive: true);
        }
        final now = DateTime.now();
        String two(int n) => n.toString().padLeft(2, '0');
        final stamp =
            '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}';
        final rollingFile = File(p.join(rollingDir.path, 'kiosk_$stamp.db'));
        await backupFile.copy(rollingFile.path);

        final existing = rollingDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.db'))
            .toList()
          ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
        if (existing.length > 7) {
          for (final stale in existing.skip(7)) {
            try {
              await stale.delete();
            } catch (_) {}
          }
        }
        debugPrint('Created DB snapshot at ${backupFile.path} (rolling retention: 7)');
      } else {
        debugPrint('createPreOtaDbSnapshot produced empty or missing file');
      }
      return ok;
    } catch (e) {
      debugPrint('createPreOtaDbSnapshot failed: $e');
      return false;
    }
  }

  bool _isSupervisorOnline() {
    if (!isSupervisorInstalled) return false;
    if (_lastSupervisorStatusMs <= 0) return false;
    return DateTime.now().millisecondsSinceEpoch - _lastSupervisorStatusMs < 60_000;
  }

  Future<void> _tickMutualWatchdog() async {
    if (!Platform.isAndroid) return;
    final installed = await _method.invokeMethod<bool>('isSupervisorInstalled') ?? false;
    supervisorInstalledNotifier.value = installed;
    if (!installed) return;

    await sendHeartbeatNow();

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final stale = _lastSupervisorStatusMs == 0 || (nowMs - _lastSupervisorStatusMs) > 45_000;
    if (stale) {
      debugPrint('Supervisor status stale (${nowMs - _lastSupervisorStatusMs}ms); waking Supervisor');
      await wakeSupervisor();
    }
  }

  void _onNativeEvent(dynamic raw) {
    if (raw is! Map) return;
    final event = Map<String, dynamic>.from(raw);
    final type = event['type']?.toString();
    switch (type) {
      case 'status':
        final payload = event['payload']?.toString();
        if (payload != null) {
          _applyStatusJson(payload);
        }
        break;
      case 'supervisor_upgrade_prepare':
        debugPrint('Supervisor preparing self-upgrade; arming Kiosk recovery relaunch timer');
        _supervisorUpgradeWatchTimer?.cancel();
        _supervisorUpgradeWatchTimer = Timer(const Duration(seconds: 20), () {
          unawaited(wakeSupervisor());
        });
        break;
      case 'supervisor_replaced':
        _supervisorUpgradeWatchTimer?.cancel();
        unawaited(wakeSupervisor());
        unawaited(sendHeartbeatNow());
        break;
      case 'request_db_backup':
        unawaited(() async {
          final ok = await createPreOtaDbSnapshot();
          await reportDbBackupResult(ok);
        }());
        break;
    }
  }

  void _applyStatusJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        _lastSupervisorStatusMs = DateTime.now().millisecondsSinceEpoch;
        statusNotifier.value = Map<String, dynamic>.from(decoded);
      }
    } catch (e) {
      debugPrint('Failed to parse Supervisor status JSON: $e');
    }
  }
}
