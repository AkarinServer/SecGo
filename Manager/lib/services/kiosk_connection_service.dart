import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:manager/db/database_helper.dart';
import 'package:manager/models/kiosk.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';

class KioskConnectionService extends ChangeNotifier {
  static final KioskConnectionService _instance = KioskConnectionService._internal();
  static KioskConnectionService? _mockInstance;

  factory KioskConnectionService() => _mockInstance ?? _instance;

  @visibleForTesting
  static set mockInstance(KioskConnectionService? mock) => _mockInstance = mock;

  KioskConnectionService._internal();

  @visibleForTesting
  KioskConnectionService.testing();

  final KioskClientService _kioskService = KioskClientService();
  
  List<Kiosk> _kiosks = [];
  Map<int, bool> _connectionStatus = {};
  int? _activeKioskId;
  Timer? _monitorTimer;
  bool _isChecking = false;
  int _lastAutoDiscoveryMs = 0;

  List<Kiosk> get kiosks => _kiosks;
  int? get activeKioskId => connectedKiosk?.id ?? _activeKioskId;
  bool get hasConnectedKiosk => _connectionStatus.values.any((connected) => connected);
  Kiosk? get connectedKiosk {
    if (_activeKioskId != null && (_connectionStatus[_activeKioskId] ?? false)) {
      for (final k in _kiosks) {
        if (k.id == _activeKioskId) return k;
      }
    }
    final onlineKiosks = _kiosks
        .where((k) => k.id != null && (_connectionStatus[k.id!] ?? false))
        .toList();
    if (onlineKiosks.isEmpty) return null;
    onlineKiosks.sort((a, b) => (b.lastSynced ?? 0).compareTo(a.lastSynced ?? 0));
    return onlineKiosks.first;
  }

  void selectKiosk(int id) {
    if (_activeKioskId == id) return;
    _activeKioskId = id;
    notifyListeners();
  }

  bool isActiveKiosk(int id) => connectedKiosk?.id == id;

  void startMonitoring() {
    _refreshConnections();
    _monitorTimer?.cancel();
    _monitorTimer = Timer.periodic(const Duration(seconds: 5), (_) => _refreshConnections());
  }

  void stopMonitoring() {
    _monitorTimer?.cancel();
  }

  Future<void> _refreshConnections() async {
    if (_isChecking) return;
    _isChecking = true;

    try {
      final kiosks = await DatabaseHelper.instance.getAllKiosks();
      if (kiosks.isEmpty) {
        _kiosks = [];
        _connectionStatus = {};
        _activeKioskId = null;
        notifyListeners();
        return;
      }

      // Ping concurrently
      final results = await Future.wait(kiosks.map((kiosk) async {
        final deviceId = await _kioskService.fetchDeviceId(kiosk.ip, kiosk.port, kiosk.pin);
        final isMatch = deviceId != null && (kiosk.deviceId == null || kiosk.deviceId == deviceId);
        return MapEntry(kiosk.id!, isMatch);
      }));

      final statusMap = Map.fromEntries(results);

      // DHCP IP Auto-Reconnect: if any paired kiosk with deviceId went offline,
      // probe LAN via UDP broadcast (at most once every 20s) and migrate its IP/port.
      final offlineWithDeviceId = kiosks
          .where((k) =>
              k.id != null &&
              !(statusMap[k.id!] ?? false) &&
              k.deviceId != null &&
              k.deviceId!.isNotEmpty)
          .toList();
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (offlineWithDeviceId.isNotEmpty && (nowMs - _lastAutoDiscoveryMs) >= 20000) {
        _lastAutoDiscoveryMs = nowMs;
        try {
          final discovered = await _kioskService.discoverLanKiosks(
            timeout: const Duration(milliseconds: 1400),
          );
          if (discovered.isNotEmpty) {
            final byDeviceId = <String, DiscoveredKiosk>{
              for (final d in discovered)
                if (d.deviceId != null && d.deviceId!.isNotEmpty) d.deviceId!: d,
            };
            for (var i = 0; i < kiosks.length; i++) {
              final kiosk = kiosks[i];
              if (kiosk.id == null || (statusMap[kiosk.id!] ?? false)) continue;
              final devId = kiosk.deviceId;
              if (devId == null || !byDeviceId.containsKey(devId)) continue;
              final match = byDeviceId[devId]!;
              if (match.ip == kiosk.ip && match.port == kiosk.port) continue;

              final verified = await _kioskService.fetchDeviceId(
                match.ip,
                match.port,
                kiosk.pin,
              );
              if (verified == devId) {
                final migrated = Kiosk(
                  id: kiosk.id,
                  ip: match.ip,
                  port: match.port,
                  pin: kiosk.pin,
                  name: (match.storeName != null && match.storeName!.isNotEmpty)
                      ? match.storeName
                      : kiosk.name,
                  lastSynced: kiosk.lastSynced,
                  deviceId: devId,
                );
                await DatabaseHelper.instance.updateKiosk(migrated);
                kiosks[i] = migrated;
                statusMap[kiosk.id!] = true;
                debugPrint(
                  'KioskConnectionService auto-migrated kiosk ${kiosk.id} ($devId) IP ${kiosk.ip}:${kiosk.port} -> ${match.ip}:${match.port}',
                );
              }
            }
          }
        } catch (e) {
          debugPrint('KioskConnectionService DHCP auto-reconnect error: $e');
        }
      }

      // Keep active selection if still online, otherwise fall back to most recently synced online kiosk.
      if (_activeKioskId == null || !(statusMap[_activeKioskId] ?? false)) {
        final connectedIds = statusMap.entries
            .where((e) => e.value)
            .map((e) => e.key)
            .toList();
        if (connectedIds.isNotEmpty) {
          connectedIds.sort((a, b) {
            final kioskA = kiosks.firstWhere((k) => k.id == a);
            final kioskB = kiosks.firstWhere((k) => k.id == b);
            return (kioskB.lastSynced ?? 0).compareTo(kioskA.lastSynced ?? 0);
          });
          _activeKioskId = connectedIds.first;
        }
      }

      _kiosks = kiosks;
      _connectionStatus = statusMap;
      notifyListeners();

    } finally {
      _isChecking = false;
    }
  }
  
  bool isKioskConnected(int id) => _connectionStatus[id] ?? false;
  
  // Force refresh
  Future<void> refresh() => _refreshConnections();

  Future<Map<String, dynamic>?> fetchConnectedKioskAlipayNotificationState() async {
    final kiosk = connectedKiosk;
    if (kiosk == null) return null;
    return _kioskService.fetchAlipayNotificationState(kiosk.ip, kiosk.port, kiosk.pin);
  }

  Future<Map<String, dynamic>?> fetchConnectedKioskLatestAlipayNotification() async {
    final kiosk = connectedKiosk;
    if (kiosk == null) return null;
    return _kioskService.fetchLatestAlipayNotification(kiosk.ip, kiosk.port, kiosk.pin);
  }
}
