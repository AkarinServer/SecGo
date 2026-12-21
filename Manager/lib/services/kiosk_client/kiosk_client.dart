import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:network_info_plus/network_info_plus.dart';
import 'package:manager/models/product.dart';
import 'package:manager/models/order.dart';
import 'package:manager/db/database_helper.dart';

class DiscoveredKiosk {
  final String ip;
  final int port;
  final String? deviceId;
  final String? kioskId;
  final String? storeName;

  const DiscoveredKiosk({
    required this.ip,
    required this.port,
    this.deviceId,
    this.kioskId,
    this.storeName,
  });
}

class KioskClientService {
  static const int discoveryUdpPort = 45678;
  static const String discoveryProbeToken = 'SECGO_DISCOVER_V1';
  final http.Client _client;

  KioskClientService({http.Client? client}) : _client = client ?? http.Client();

  Future<({String? deviceId, String? error, int? statusCode})> fetchDeviceIdDebug(
    String ip,
    int port,
    String pin,
  ) async {
    try {
      final response = await _client
          .get(
            Uri.parse('http://$ip:$port/status'),
            headers: {
              'Authorization': 'Bearer $pin',
            },
          )
          .timeout(const Duration(seconds: 3));

      if (response.statusCode != 200) {
        return (
          deviceId: null,
          error: 'HTTP ${response.statusCode}: ${response.body}',
          statusCode: response.statusCode,
        );
      }

      final data = jsonDecode(response.body);
      final deviceId = data is Map ? data['device_id']?.toString() : null;
      if (deviceId == null || deviceId.isEmpty) {
        return (deviceId: null, error: 'Missing device_id', statusCode: 200);
      }
      return (deviceId: deviceId, error: null, statusCode: 200);
    } catch (e) {
      return (deviceId: null, error: e.toString(), statusCode: null);
    }
  }

  Future<List<String>> getCandidateKioskIps() async {
    final info = NetworkInfo();
    final candidates = <String>{};
    final gateway = await info.getWifiGatewayIP();
    if (gateway != null && gateway.isNotEmpty) {
      candidates.add(gateway);
    }
    final wifiIp = await info.getWifiIP();
    if (wifiIp != null && wifiIp.isNotEmpty) {
      final parts = wifiIp.split('.');
      if (parts.length == 4) {
        candidates.add('${parts[0]}.${parts[1]}.${parts[2]}.1');
      }
    }
    return candidates.toList();
  }

  Future<String?> fetchDeviceId(String ip, int port, String pin) async {
    try {
      final response = await _client
          .get(
            Uri.parse('http://$ip:$port/status'),
            headers: {
              'Authorization': 'Bearer $pin',
            },
          )
          .timeout(const Duration(seconds: 3));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data is! Map) return null;
        return data['device_id']?.toString();
      }
      return null;
    } catch (e) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> fetchAlipayNotificationState(
    String ip,
    int port,
    String pin,
  ) async {
    try {
      final response = await _client
          .get(
            Uri.parse('http://$ip:$port/notifications/alipay'),
            headers: {
              'Authorization': 'Bearer $pin',
            },
          )
          .timeout(const Duration(seconds: 2));

      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is! Map) return null;
      return Map<String, dynamic>.from(data);
    } catch (e) {
      debugPrint('Error fetching Alipay notification state: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>?> fetchLatestAlipayNotification(
    String ip,
    int port,
    String pin,
  ) async {
    try {
      final response = await _client
          .get(
            Uri.parse('http://$ip:$port/notifications/alipay/latest'),
            headers: {
              'Authorization': 'Bearer $pin',
            },
          )
          .timeout(const Duration(seconds: 2));

      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is! Map) return null;
      return Map<String, dynamic>.from(data);
    } catch (e) {
      debugPrint('Error fetching latest Alipay notification: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>?> _fetchNotificationJson(
    String ip,
    int port,
    String pin,
    String path,
  ) async {
    try {
      final response = await _client
          .get(
            Uri.parse('http://$ip:$port$path'),
            headers: {'Authorization': 'Bearer $pin'},
          )
          .timeout(const Duration(seconds: 3));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is! Map) return null;
      return Map<String, dynamic>.from(data);
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> fetchNotificationDiagnostics(
    String ip,
    int port,
    String pin,
  ) async {
    final results = await Future.wait([
      _fetchNotificationJson(ip, port, pin, '/notifications/alipay'),
      _fetchNotificationJson(ip, port, pin, '/notifications/alipay/latest'),
      _fetchNotificationJson(ip, port, pin, '/notifications/alipay/payment/latest'),
      _fetchNotificationJson(ip, port, pin, '/notifications/wechat'),
      _fetchNotificationJson(ip, port, pin, '/notifications/wechat/latest'),
      _fetchNotificationJson(ip, port, pin, '/notifications/wechat/payment/latest'),
    ]);
    return {
      'alipayState': results[0],
      'alipayLatest': results[1],
      'alipayPaymentLatest': results[2],
      'wechatState': results[3],
      'wechatLatest': results[4],
      'wechatPaymentLatest': results[5],
    };
  }

  Future<bool> syncProductsToKiosk(String ip, int port, String pin) async {
    return await bidirectionalSync(ip, port, pin);
  }

  Future<bool> pushProductsToKiosk(
    String ip,
    int port,
    String pin,
    List<Product> products, {
    bool replace = false,
  }) async {
    if (products.isEmpty && !replace) return true;
    return _pushProductsToKiosk(ip, port, pin, products, replace: replace);
  }

  Future<List<DiscoveredKiosk>> discoverLanKiosks({
    Duration timeout = const Duration(milliseconds: 2200),
  }) async {
    final found = <String, DiscoveredKiosk>{};
    final sockets = <RawDatagramSocket>[];
    final subs = <StreamSubscription<RawSocketEvent>>[];

    void handleDatagram(Datagram datagram) {
      try {
        final decoded = jsonDecode(utf8.decode(datagram.data, allowMalformed: true));
        if (decoded is! Map || decoded['type'] != 'secgo_kiosk') return;
        final ip = (decoded['ip']?.toString().trim().isNotEmpty == true)
            ? decoded['ip'].toString().trim()
            : datagram.address.address;
        final port = (decoded['port'] as num?)?.toInt() ?? 8081;
        final key = '$ip:$port';
        found[key] = DiscoveredKiosk(
          ip: ip,
          port: port,
          deviceId: decoded['deviceId']?.toString(),
          kioskId: decoded['kioskId']?.toString(),
          storeName: decoded['storeName']?.toString(),
        );
      } catch (_) {}
    }

    Future<RawDatagramSocket?> bindSocket(InternetAddress bindAddr) async {
      try {
        final sock = await RawDatagramSocket.bind(bindAddr, 0, reuseAddress: true);
        try {
          sock.broadcastEnabled = true;
        } catch (_) {}
        final sub = sock.listen((event) {
          if (event != RawSocketEvent.read) return;
          while (true) {
            final datagram = sock.receive();
            if (datagram == null) break;
            handleDatagram(datagram);
          }
        });
        sockets.add(sock);
        subs.add(sub);
        return sock;
      } catch (_) {
        return null;
      }
    }

    try {
      final probeBytes = utf8.encode(discoveryProbeToken);
      final localLanIps = <String>{};

      // 1. Enumerate every active non-loopback IPv4 interface (works on macOS/Windows/Linux/Android/iOS
      //    even when NetworkInfo.getWifiIP() returns null without location permission or on Ethernet)
      try {
        final ifaces = await NetworkInterface.list(
          includeLoopback: false,
          type: InternetAddressType.IPv4,
        );
        for (final iface in ifaces) {
          final lowerName = iface.name.toLowerCase();
          if (lowerName.startsWith('utun') ||
              lowerName.startsWith('tun') ||
              lowerName.startsWith('tap') ||
              lowerName.startsWith('docker') ||
              lowerName.startsWith('bridge')) {
            continue;
          }
          for (final addr in iface.addresses) {
            final ip = addr.address;
            if (ip.startsWith('169.254.') || ip.startsWith('127.')) continue;
            localLanIps.add(ip);
          }
        }
      } catch (_) {}

      try {
        final wifiIp = await NetworkInfo().getWifiIP();
        if (wifiIp != null && wifiIp.split('.').length == 4 && !wifiIp.startsWith('169.254.')) {
          localLanIps.add(wifiIp);
        }
      } catch (_) {}

      final ifaceSockets = <(RawDatagramSocket socket, String? localIp)>[];
      for (final localIp in localLanIps) {
        final sock = await bindSocket(InternetAddress(localIp));
        if (sock != null) {
          ifaceSockets.add((sock, localIp));
        }
      }
      if (ifaceSockets.isEmpty) {
        final fallback = await bindSocket(InternetAddress.anyIPv4);
        if (fallback != null) {
          ifaceSockets.add((fallback, null));
        }
      }

      // 2. Send two probe waves (beats Wi-Fi DTIM power-save packet loss):
      //    - Broadcast to 255.255.255.255 and subnet x.y.z.255
      //    - Unicast sweep across every local /24 subnet (bypasses router & Android Wi-Fi broadcast filtering)
      Future<void> sendWave({required bool includeUnicastSweep}) async {
        for (final entry in ifaceSockets) {
          final sock = entry.$1;
          final localIp = entry.$2;
          try {
            sock.send(probeBytes, InternetAddress('255.255.255.255'), discoveryUdpPort);
          } catch (_) {}
          if (localIp != null) {
            final parts = localIp.split('.');
            if (parts.length == 4) {
              final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
              try {
                sock.send(probeBytes, InternetAddress('$prefix.255'), discoveryUdpPort);
              } catch (_) {}
              if (includeUnicastSweep) {
                for (var host = 1; host <= 254; host++) {
                  final targetIp = '$prefix.$host';
                  if (targetIp == localIp) continue;
                  try {
                    sock.send(probeBytes, InternetAddress(targetIp), discoveryUdpPort);
                  } catch (_) {}
                  if (host % 32 == 0) {
                    await Future<void>.delayed(const Duration(milliseconds: 2));
                  }
                }
              }
            }
          }
        }
      }

      await sendWave(includeUnicastSweep: true);
      final halfWait = Duration(milliseconds: (timeout.inMilliseconds / 2).round().clamp(300, 1200));
      await Future<void>.delayed(halfWait);
      if (found.isEmpty) {
        await sendWave(includeUnicastSweep: true);
      } else {
        await sendWave(includeUnicastSweep: false);
      }
      await Future<void>.delayed(timeout - halfWait);
    } catch (e) {
      debugPrint('LAN UDP discovery error: $e');
    } finally {
      for (final sub in subs) {
        try {
          await sub.cancel();
        } catch (_) {}
      }
      for (final sock in sockets) {
        try {
          sock.close();
        } catch (_) {}
      }
    }
    return found.values.toList();
  }

  Future<Map<String, dynamic>?> fetchDiagnostics(
    String ip,
    int port,
    String pin,
  ) async {
    try {
      final response = await _client
          .get(
            Uri.parse('http://$ip:$port/diagnostics'),
            headers: {'Authorization': 'Bearer $pin'},
          )
          .timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is! Map) return null;
      return Map<String, dynamic>.from(data);
    } catch (e) {
      debugPrint('Error fetching kiosk diagnostics: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>?> fetchPaymentQrs(
    String ip,
    int port,
    String pin, {
    bool includeData = false,
  }) async {
    try {
      final response = await _client
          .get(
            Uri.parse(
              'http://$ip:$port/payment_qrs${includeData ? "?include_data=1" : ""}',
            ),
            headers: {'Authorization': 'Bearer $pin'},
          )
          .timeout(const Duration(seconds: 5));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is! Map) return null;
      return Map<String, dynamic>.from(data);
    } catch (e) {
      debugPrint('Error fetching payment QRs: $e');
      return null;
    }
  }

  Future<OtaActionResult> deletePaymentQr(
    String ip,
    int port,
    String pin,
    String provider,
  ) async {
    final key = provider.trim().toLowerCase();
    if (key.isEmpty) return const OtaActionResult.failure('Empty provider');
    try {
      final response = await _client
          .delete(
            Uri.parse('http://$ip:$port/payment_qr/${Uri.encodeComponent(key)}'),
            headers: {'Authorization': 'Bearer $pin'},
          )
          .timeout(const Duration(seconds: 5));
      if (response.statusCode == 200) {
        return OtaActionResult.success(response.body);
      }
      return OtaActionResult.failure(
        response.body.isNotEmpty ? response.body : 'HTTP ${response.statusCode}',
      );
    } catch (e) {
      return OtaActionResult.failure(e.toString());
    }
  }

  Future<OtaActionResult> updateAdminPin(
    String ip,
    int port,
    String currentPin,
    String newPin,
  ) async {
    return _postOtaAction(
      ip,
      port,
      currentPin,
      '/admin/pin',
      body: jsonEncode({'newPin': newPin}),
    );
  }

  Future<AdminCommandResult> sendAdminCommand(
    String ip,
    int port,
    String pin,
    String command, {
    Map<String, dynamic>? params,
  }) async {
    try {
      final response = await _client
          .post(
            Uri.parse('http://$ip:$port/admin/command'),
            headers: {
              'Authorization': 'Bearer $pin',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'command': command,
              if (params != null && params.isNotEmpty) 'params': params,
            }),
          )
          .timeout(const Duration(seconds: 10));
      Map<String, dynamic>? decoded;
      try {
        final raw = jsonDecode(response.body);
        if (raw is Map) decoded = Map<String, dynamic>.from(raw);
      } catch (_) {}

      if (response.statusCode == 200) {
        return AdminCommandResult.success(
          message: decoded?['message']?.toString(),
          data: decoded ?? const {},
        );
      }
      return AdminCommandResult.failure(
        decoded?['error']?.toString() ??
            (response.body.isNotEmpty
                ? response.body
                : 'HTTP ${response.statusCode}'),
      );
    } catch (e) {
      return AdminCommandResult.failure(e.toString());
    }
  }

  Future<Map<String, dynamic>?> fetchStoreConfig(String ip, int port, String pin) async {
    try {
      final response = await _client
          .get(
            Uri.parse('http://$ip:$port/config'),
            headers: {'Authorization': 'Bearer $pin'},
          )
          .timeout(const Duration(seconds: 4));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is! Map) return null;
      return Map<String, dynamic>.from(data);
    } catch (e) {
      debugPrint('Error fetching store config: $e');
      return null;
    }
  }

  Future<OtaActionResult> updateStoreConfig(
    String ip,
    int port,
    String pin,
    Map<String, dynamic> config,
  ) async {
    return _postOtaAction(ip, port, pin, '/config', body: jsonEncode(config));
  }

  Future<bool> bidirectionalSync(String ip, int port, String pin) async {
    try {
      // Include soft-deleted tombstones so deletions propagate reliably in both directions
      final localProducts = await DatabaseHelper.instance.getAllProducts(includeDeleted: true);
      final remoteProducts = await _fetchProductsFromKiosk(ip, port, pin);

      if (remoteProducts == null) {
        debugPrint('Failed to fetch remote products, aborting sync');
        return false;
      }

      List<Product> toPush = [];
      List<Product> toPull = [];

      final localMap = {for (var p in localProducts) p.barcode: p};
      final remoteMap = {for (var p in remoteProducts) p.barcode: p};

      // Check Local against Remote with field-level timestamp merge
      for (var local in localProducts) {
        final remote = remoteMap[local.barcode];
        if (remote == null) {
          // New in Local -> Push
          toPush.add(local);
        } else {
          final merged = Product.mergeFieldVersions(local, remote);
          final localHasNewerMeta = local.metaUpdatedAt > remote.metaUpdatedAt;
          final localHasNewerStock = local.stockUpdatedAt > remote.stockUpdatedAt;
          final remoteHasNewerMeta = remote.metaUpdatedAt > local.metaUpdatedAt;
          final remoteHasNewerStock = remote.stockUpdatedAt > local.stockUpdatedAt;

          if (localHasNewerMeta || localHasNewerStock) {
            toPush.add(merged);
          }
          if (remoteHasNewerMeta || remoteHasNewerStock) {
            toPull.add(merged);
          }
        }
      }

      // Check Remote against Local (for new items in Remote)
      for (var remote in remoteProducts) {
        if (!localMap.containsKey(remote.barcode)) {
          // New in Remote -> Pull
          toPull.add(remote);
        }
      }

      bool pushSuccess = true;
      if (toPush.isNotEmpty) {
        pushSuccess = await _pushProductsToKiosk(ip, port, pin, toPush);
      }

      if (toPull.isNotEmpty) {
        for (var p in toPull) {
          await DatabaseHelper.instance.upsertProduct(p);
        }
      }

      return pushSuccess;

    } catch (e) {
      debugPrint('Bidirectional Sync failed: $e');
      return false;
    }
  }

  Future<Product?> fetchProductFromKiosk(
    String ip,
    int port,
    String pin,
    String barcode,
  ) async {
    final products = await _fetchProductsFromKiosk(ip, port, pin);
    if (products == null) return null;
    for (final p in products) {
      if (p.barcode == barcode && !p.deleted) return p;
    }
    return null;
  }

  Future<List<Product>?> _fetchProductsFromKiosk(String ip, int port, String pin) async {
    try {
      final response = await _client
          .get(
            Uri.parse('http://$ip:$port/sync/products?include_deleted=1'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $pin',
            },
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final List<dynamic> data = jsonDecode(response.body);
        return data.map((json) => Product.fromJson(json)).toList();
      }
    } catch (e) {
      debugPrint('Error fetching products from kiosk: $e');
    }
    return null;
  }

  Future<bool> _pushProductsToKiosk(
    String ip,
    int port,
    String pin,
    List<Product> products, {
    bool replace = false,
  }) async {
    try {
      final productsJson = jsonEncode(products.map((p) => p.toJson()).toList());

      final response = await _client
          .post(
            Uri.parse('http://$ip:$port/sync/products'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $pin',
              if (replace) 'X-Sync-Mode': 'replace',
            },
            body: productsJson,
          )
          .timeout(const Duration(seconds: 15));

      return response.statusCode == 200;
    } catch (e) {
      debugPrint('Error pushing products to kiosk: $e');
      return false;
    }
  }

  Future<bool> uploadPaymentQr(String ip, int port, String pin, String base64Image) async {
    try {
      final response = await _client
          .post(
            Uri.parse('http://$ip:$port/payment_qr'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $pin',
            },
            body: jsonEncode({'data': base64Image}),
          )
          .timeout(const Duration(seconds: 20));
      return response.statusCode == 200;
    } catch (e) {
      debugPrint('Error uploading QR to kiosk: $e');
      return false;
    }
  }

  Future<bool> uploadPaymentQrForProvider(
    String ip,
    int port,
    String pin,
    String provider,
    String base64Image,
  ) async {
    final key = provider.trim().toLowerCase();
    if (key.isEmpty) return false;
    try {
      final response = await _client
          .post(
            Uri.parse('http://$ip:$port/payment_qr'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $pin',
            },
            body: jsonEncode({'provider': key, 'data': base64Image}),
          )
          .timeout(const Duration(seconds: 20));
      return response.statusCode == 200;
    } catch (e) {
      debugPrint('Error uploading provider QR to kiosk: $e');
      return false;
    }
  }

  Future<bool> uploadPaymentQrs(
    String ip,
    int port,
    String pin,
    Map<String, String> providerToBase64,
  ) async {
    if (providerToBase64.isEmpty) return true;
    final items = <String, String>{};
    for (final entry in providerToBase64.entries) {
      final k = entry.key.trim().toLowerCase();
      if (k.isEmpty) continue;
      final v = entry.value;
      if (v.isEmpty) continue;
      items[k] = v;
    }
    if (items.isEmpty) return false;
    try {
      final response = await _client
          .post(
            Uri.parse('http://$ip:$port/payment_qrs'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $pin',
            },
            body: jsonEncode({'items': items}),
          )
          .timeout(const Duration(seconds: 20));
      return response.statusCode == 200;
    } catch (e) {
      debugPrint('Error uploading QRs to kiosk: $e');
      return false;
    }
  }

  Future<List<Order>?> fetchOrders(String ip, int port, String pin) async {
    try {
      final response = await _client
          .get(
            Uri.parse('http://$ip:$port/orders'),
            headers: {
              'Authorization': 'Bearer $pin',
            },
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final List<dynamic> data = jsonDecode(response.body);
        return data.map((json) => Order.fromJson(json)).toList();
      }
    } catch (e) {
      debugPrint('Error fetching orders from kiosk: $e');
    }
    return null;
  }

  Future<BackupResult> downloadBackup(String ip, int port, String pin, String savePath) async {
    try {
      final response = await _client
          .get(
            Uri.parse('http://$ip:$port/backup'),
            headers: {
              'Authorization': 'Bearer $pin',
            },
          )
          .timeout(const Duration(seconds: 30));

      if (response.statusCode == 200) {
        final file = File(savePath);
        await file.writeAsBytes(response.bodyBytes);
        return const BackupResult.success();
      }
      final body = response.body.isNotEmpty
          ? response.body
          : 'HTTP ${response.statusCode}';
      debugPrint('Backup download failed: ${response.statusCode} $body');
      return BackupResult.failure(body);
    } catch (e) {
      debugPrint('Error downloading backup: $e');
      return BackupResult.failure(e.toString());
    }
  }

  Future<RestoreResult> restoreBackup(String ip, int port, String pin, File dbFile) async {
    try {
      final bytes = await dbFile.readAsBytes();
      final response = await _client
          .post(
            Uri.parse('http://$ip:$port/restore'),
            headers: {
              'Authorization': 'Bearer $pin',
              'Content-Type': 'application/x-sqlite3',
            },
            body: bytes,
          )
          .timeout(const Duration(seconds: 45));

      if (response.statusCode == 200) {
        return const RestoreResult.success();
      }
      final body = response.body.isNotEmpty
          ? response.body
          : 'HTTP ${response.statusCode}';
      return RestoreResult.failure(body);
    } catch (e) {
      debugPrint('Error restoring backup: $e');
      return RestoreResult.failure(e.toString());
    }
  }

  Future<Map<String, dynamic>?> fetchOtaStatus(String ip, int port, String pin) async {
    try {
      final response = await _client
          .get(
            Uri.parse('http://$ip:$port/ota/status'),
            headers: {'Authorization': 'Bearer $pin'},
          )
          .timeout(const Duration(seconds: 5));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is! Map) return null;
      return Map<String, dynamic>.from(data);
    } catch (e) {
      debugPrint('Error fetching OTA status: $e');
      return null;
    }
  }

  Future<OtaActionResult> triggerOtaCheck(String ip, int port, String pin) async {
    return _postOtaAction(ip, port, pin, '/ota/check');
  }

  Future<OtaActionResult> updateOtaConfig(
    String ip,
    int port,
    String pin,
    Map<String, dynamic> config,
  ) async {
    return _postOtaAction(ip, port, pin, '/ota/config', body: jsonEncode(config));
  }

  Future<OtaActionResult> confirmSystemOta(String ip, int port, String pin) async {
    return _postOtaAction(ip, port, pin, '/ota/system/confirm');
  }

  Future<OtaActionResult> cancelSystemOta(String ip, int port, String pin) async {
    return _postOtaAction(ip, port, pin, '/ota/system/cancel');
  }

  Future<OtaActionResult> pushOtaPackage(
    String ip,
    int port,
    String pin, {
    required String target,
    required File file,
    String? expectedSha256,
    bool immediate = true,
    String? romVersion,
    String? releaseNotes,
  }) async {
    try {
      if (!await file.exists()) {
        return const OtaActionResult.failure('File does not exist');
      }
      final uri = Uri.parse(
        'http://$ip:$port/ota/push?target=${Uri.encodeQueryComponent(target)}&immediate=$immediate',
      );
      final req = http.StreamedRequest('POST', uri);
      req.headers['Authorization'] = 'Bearer $pin';
      req.headers['Content-Type'] = 'application/octet-stream';
      if (expectedSha256 != null && expectedSha256.trim().isNotEmpty) {
        req.headers['X-Sha256'] = expectedSha256.trim();
      }
      if (romVersion != null && romVersion.trim().isNotEmpty) {
        req.headers['X-Rom-Version'] = romVersion.trim();
      }
      if (releaseNotes != null && releaseNotes.trim().isNotEmpty) {
        req.headers['X-Release-Notes'] = releaseNotes.trim();
      }
      req.contentLength = await file.length();

      final responseFuture = _client.send(req);
      await for (final chunk in file.openRead()) {
        req.sink.add(chunk);
      }
      await req.sink.close();

      final streamedResp =
          await responseFuture.timeout(const Duration(seconds: 180));
      final body = await streamedResp.stream.bytesToString();
      if (streamedResp.statusCode == 200) {
        return OtaActionResult.success(body);
      }
      return OtaActionResult.failure(
        body.isNotEmpty ? body : 'HTTP ${streamedResp.statusCode}',
      );
    } catch (e) {
      debugPrint('Error pushing OTA package: $e');
      return OtaActionResult.failure(e.toString());
    }
  }

  Future<OtaActionResult> _postOtaAction(
    String ip,
    int port,
    String pin,
    String endpoint, {
    String? body,
  }) async {
    try {
      final response = await _client
          .post(
            Uri.parse('http://$ip:$port$endpoint'),
            headers: {
              'Authorization': 'Bearer $pin',
              if (body != null) 'Content-Type': 'application/json',
            },
            body: body,
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        return OtaActionResult.success(response.body);
      }
      return OtaActionResult.failure(
        response.body.isNotEmpty ? response.body : 'HTTP ${response.statusCode}',
      );
    } catch (e) {
      return OtaActionResult.failure(e.toString());
    }
  }

  Future<Map<String, dynamic>?> fetchCloudPairingState(
    String ip,
    int port,
    String pin,
  ) async {
    try {
      final response = await _client
          .get(
            Uri.parse('http://$ip:$port/cloud/config'),
            headers: {'Authorization': 'Bearer $pin'},
          )
          .timeout(const Duration(seconds: 5));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      return data is Map ? Map<String, dynamic>.from(data) : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> configureCloudPairing({
    required String ip,
    required int port,
    required String pin,
    required bool enabled,
    required String baseUrl,
    required String storeId,
    String? deviceToken,
  }) async {
    try {
      final response = await _client
          .post(
            Uri.parse('http://$ip:$port/cloud/config'),
            headers: {
              'Authorization': 'Bearer $pin',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'enabled': enabled,
              'baseUrl': baseUrl,
              'storeId': storeId,
              if (deviceToken != null && deviceToken.isNotEmpty) 'deviceToken': deviceToken,
            }),
          )
          .timeout(const Duration(seconds: 8));
      return response.statusCode == 200;
    } catch (e) {
      debugPrint('Error configuring kiosk cloud pairing: $e');
      return false;
    }
  }
}

class OtaActionResult {
  final bool success;
  final String? message;

  const OtaActionResult._(this.success, [this.message]);

  const OtaActionResult.success([String? message]) : this._(true, message);

  const OtaActionResult.failure(String message) : this._(false, message);
}

class AdminCommandResult {
  final bool success;
  final String? message;
  final Map<String, dynamic> data;

  const AdminCommandResult._(this.success, this.message, this.data);

  const AdminCommandResult.success({
    String? message,
    Map<String, dynamic> data = const {},
  }) : this._(true, message, data);

  const AdminCommandResult.failure(String message)
      : this._(false, message, const {});
}

class RestoreResult {
  final bool success;
  final String? message;

  const RestoreResult._(this.success, [this.message]);

  const RestoreResult.success([String? message]) : this._(true, message);

  const RestoreResult.failure(String message) : this._(false, message);
}

class BackupResult {
  final bool success;
  final String? message;

  const BackupResult._(this.success, [this.message]);

  const BackupResult.success([String? message]) : this._(true, message);

  const BackupResult.failure(String message) : this._(false, message);
}
