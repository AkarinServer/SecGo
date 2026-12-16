import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/models/product.dart';
import 'package:kiosk/services/android_notification_listener_service.dart';
import 'package:kiosk/services/ota_supervisor_service.dart';
import 'package:kiosk/services/restore_notifier.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:path/path.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';
import 'package:sqflite/sqflite.dart';

class KioskServerService {
  KioskServerService({this.onRestoreComplete});

  static final KioskServerService instance = KioskServerService();
  static const int discoveryUdpPort = 45678;
  static const String discoveryProbeToken = 'SECGO_DISCOVER_V1';

  HttpServer? _server;
  RawDatagramSocket? _discoverySocket;
  String? _pin;
  String? _ipAddress;
  final int _port = 8081;
  String? _deviceId;
  final SettingsService _settingsService = SettingsService();
  final AndroidNotificationListenerService _notificationListenerService =
      AndroidNotificationListenerService();
  VoidCallback? onRestoreComplete;

  String? get ipAddress => _ipAddress;
  int get port => _port;
  bool get isRunning => _server != null;

  Future<void> ensureStartedFromSettings() async {
    if (!_settingsService.isBackgroundServerEnabled()) return;
    final pin = _settingsService.getPin();
    if (pin == null || pin.length < 4) return;
    final deviceId = await _settingsService.getOrCreateDeviceId();
    await startServer(pin, deviceId: deviceId);
  }

  Future<void> startServer(String pin, {String? deviceId}) async {
    _pin = pin;
    _deviceId = deviceId ?? await _settingsService.getOrCreateDeviceId();

    if (_server != null) {
      await refreshIpAddress();
      await _startDiscoveryResponder();
      return;
    }

    _ipAddress = await _resolveIpAddress();

    final router = Router();

    Handler checkAuth(Handler innerHandler) {
      return (Request request) {
        final authHeader = request.headers['Authorization'];
        if (authHeader != 'Bearer $_pin') {
          return Response.forbidden('Invalid PIN');
        }
        return innerHandler(request);
      };
    }

    router.get('/status', (Request request) {
      return Response.ok(
        jsonEncode({
          'status': 'online',
          'device': 'kiosk',
          'device_id': _deviceId,
          'kiosk_id': _settingsService.getKioskId(),
          'store_name': _settingsService.getStoreName(),
          'ip': _ipAddress,
          'port': _port,
        }),
        headers: {'Content-Type': 'application/json'},
      );
    });

    router.get('/config', (Request request) {
      return Response.ok(
        jsonEncode(_settingsService.exportStoreConfig()),
        headers: {'Content-Type': 'application/json'},
      );
    });

    router.post('/config', (Request request) async {
      try {
        final payload = await request.readAsString();
        final decoded = jsonDecode(payload);
        if (decoded is! Map) {
          return Response.badRequest(body: 'Expected JSON object');
        }
        await _settingsService.applyStoreConfig(Map<String, dynamic>.from(decoded));
        return Response.ok(
          jsonEncode({
            'message': 'Store config updated',
            'config': _settingsService.exportStoreConfig(),
          }),
          headers: {'Content-Type': 'application/json'},
        );
      } catch (e) {
        return Response.internalServerError(body: 'Failed to update store config: $e');
      }
    });

    router.get('/notifications/alipay', (Request request) async {
      final state = await _notificationListenerService.getAlipayState();
      return Response.ok(
        jsonEncode(state),
        headers: {'Content-Type': 'application/json'},
      );
    });

    router.get('/notifications/alipay/latest', (Request request) async {
      final latest = await _notificationListenerService.getLatestAlipayNotification();
      if (latest == null) {
        return Response.notFound(jsonEncode({'message': 'No Alipay notification captured'}));
      }
      return Response.ok(
        jsonEncode(latest),
        headers: {'Content-Type': 'application/json'},
      );
    });

    router.get('/notifications/alipay/payment/latest', (Request request) async {
      final latest = await _notificationListenerService.getLatestAlipayPaymentNotification();
      if (latest == null) {
        return Response.notFound(jsonEncode({'message': 'No Alipay payment notification captured'}));
      }
      return Response.ok(
        jsonEncode(latest),
        headers: {'Content-Type': 'application/json'},
      );
    });

    router.get('/notifications/wechat', (Request request) async {
      final state = await _notificationListenerService.getWechatState();
      return Response.ok(
        jsonEncode(state),
        headers: {'Content-Type': 'application/json'},
      );
    });

    router.get('/notifications/wechat/latest', (Request request) async {
      final latest = await _notificationListenerService.getLatestWechatNotification();
      if (latest == null) {
        return Response.notFound(jsonEncode({'message': 'No WeChat notification captured'}));
      }
      return Response.ok(
        jsonEncode(latest),
        headers: {'Content-Type': 'application/json'},
      );
    });

    router.get('/notifications/wechat/payment/latest', (Request request) async {
      final latest = await _notificationListenerService.getLatestWechatPaymentNotification();
      if (latest == null) {
        return Response.notFound(jsonEncode({'message': 'No WeChat payment notification captured'}));
      }
      return Response.ok(
        jsonEncode(latest),
        headers: {'Content-Type': 'application/json'},
      );
    });

    // Endpoint: Sync Products (Transactional Push from Manager)
    router.post('/sync/products', (Request request) async {
      try {
        final syncMode = request.headers['X-Sync-Mode']?.toLowerCase();
        final payload = await request.readAsString();
        final List<dynamic> productsJson =
            payload.isNotEmpty ? jsonDecode(payload) as List<dynamic> : <dynamic>[];

        final products = productsJson
            .map((p) => Product.fromJson(Map<String, dynamic>.from(p as Map)))
            .toList();

        await DatabaseHelper.instance.syncProductsBatch(
          products,
          replace: syncMode == 'replace',
        );

        return Response.ok(jsonEncode({'message': 'Synced ${products.length} products'}));
      } catch (e) {
        return Response.internalServerError(body: 'Sync failed: $e');
      }
    });

    // Endpoint: Get Products (Pull from Kiosk; includes tombstones by default for safe bidirectional sync)
    router.get('/sync/products', (Request request) async {
      try {
        final includeDeleted = request.url.queryParameters['include_deleted'] != '0';
        final products = await DatabaseHelper.instance.getAllProducts(
          includeDeleted: includeDeleted,
        );
        final productsJson = jsonEncode(products.map((p) => p.toJson()).toList());
        return Response.ok(productsJson, headers: {'Content-Type': 'application/json'});
      } catch (e) {
        return Response.internalServerError(body: 'Failed to fetch products: $e');
      }
    });

    // Endpoint: Get Orders (Pull to Manager)
    router.get('/orders', (Request request) async {
      try {
        final orders = await DatabaseHelper.instance.getAllOrders();
        final ordersJson = jsonEncode(orders.map((o) => o.toJson()).toList());
        return Response.ok(ordersJson, headers: {'Content-Type': 'application/json'});
      } catch (e) {
        return Response.internalServerError(body: 'Failed to fetch orders: $e');
      }
    });

    // Endpoint: Upload Payment QR (Push from Manager)
    router.post('/payment_qr', (Request request) async {
      try {
        final payload = await request.readAsString();
        final Map<String, dynamic> data = jsonDecode(payload);
        final raw = data['data'];
        if (raw is! String || raw.isEmpty) {
          return Response.badRequest(body: 'Missing "data" field');
        }

        final provider = data['provider']?.toString().trim();
        if (provider != null && provider.isNotEmpty) {
          await _settingsService.setPaymentQrForProvider(provider, raw);
          return Response.ok(jsonEncode({'message': 'Payment QR updated', 'provider': provider}));
        }

        await _settingsService.setPaymentQr(raw);
        return Response.ok(jsonEncode({'message': 'Payment QR updated'}));
      } catch (e) {
        return Response.internalServerError(body: 'Failed to update QR: $e');
      }
    });

    router.post('/payment_qrs', (Request request) async {
      try {
        final payload = await request.readAsString();
        final Map<String, dynamic> data = jsonDecode(payload);
        final items = data['items'];
        if (items is! Map) {
          return Response.badRequest(body: 'Missing "items" field');
        }

        var updated = 0;
        for (final entry in items.entries) {
          final provider = entry.key?.toString().trim();
          final qr = entry.value?.toString();
          if (provider == null || provider.isEmpty) continue;
          if (qr == null || qr.isEmpty) continue;
          await _settingsService.setPaymentQrForProvider(provider, qr);
          updated++;
        }

        return Response.ok(jsonEncode({'message': 'Payment QRs updated', 'count': updated}));
      } catch (e) {
        return Response.internalServerError(body: 'Failed to update QRs: $e');
      }
    });

    // Endpoint: Get Backup (Download DB including products, orders, QRs, and store config)
    router.get('/backup', (Request request) async {
      try {
        debugPrint('Backup request received');
        await _settingsService.mirrorToDatabase();
        final dbPath = await getDatabasesPath();
        final dbFile = File(join(dbPath, 'kiosk.db'));
        if (await dbFile.exists()) {
          final backupFile = File(join(dbPath, 'kiosk_backup_export.db'));
          if (await backupFile.exists()) {
            await backupFile.delete();
          }

          final db = await DatabaseHelper.instance.database;
          var useVacuum = false;
          try {
            await db.execute("VACUUM INTO '${backupFile.path}'");
            useVacuum = true;
            debugPrint('Backup created via VACUUM INTO');
          } catch (e) {
            debugPrint('Backup VACUUM failed, falling back to checkpoint: $e');
            await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
          }

          var fileToSend = useVacuum ? backupFile : dbFile;
          if (useVacuum && await fileToSend.length() == 0) {
            fileToSend = dbFile;
            useVacuum = false;
            debugPrint('VACUUM backup empty, sending main db');
          }

          final streamController = StreamController<List<int>>();
          fileToSend.openRead().listen(
            streamController.add,
            onError: streamController.addError,
            onDone: () async {
              if (useVacuum) {
                try {
                  await backupFile.delete();
                } catch (_) {}
              }
              await streamController.close();
            },
            cancelOnError: true,
          );

          return Response.ok(
            streamController.stream,
            headers: {
              'Content-Type': 'application/x-sqlite3',
              'Content-Disposition': 'attachment; filename="kiosk.db"'
            },
          );
        } else {
          return Response.notFound('Database file not found');
        }
      } catch (e) {
        debugPrint('Backup failed: $e');
        return Response.internalServerError(body: 'Backup failed: $e');
      }
    });

    // Endpoint: Restore Backup (Upload DB; restores products + QRs + store config, preserves local orders)
    router.post('/restore', (Request request) async {
      try {
        final bytes = await request.read().expand((element) => element).toList();
        if (bytes.isEmpty) {
          return Response.badRequest(body: 'Empty backup file');
        }

        final dbPath = await getDatabasesPath();
        final tempPath = join(dbPath, 'temp_restore.db');
        final tempFile = File(tempPath);
        await tempFile.writeAsBytes(bytes);

        final restoredMeta = await DatabaseHelper.instance.restoreProductsFromBackup(tempPath);
        if (restoredMeta.isNotEmpty) {
          await _settingsService.restoreFromAppMeta(restoredMeta);
        }

        if (await tempFile.exists()) {
          await tempFile.delete();
        }

        RestoreNotifier.instance.notifyRestored();
        onRestoreComplete?.call();
        return Response.ok(
          jsonEncode({
            'message': 'Restore successful',
            'restoredMetaKeys': restoredMeta.keys.toList(),
          }),
        );
      } catch (e) {
        return Response.internalServerError(body: 'Restore failed: $e');
      }
    });

    // Endpoint: OTA Status (Supervisor + Kiosk + Semi-Auto System OTA)
    router.get('/ota/status', (Request request) async {
      try {
        await OtaSupervisorService.instance.requestStatus();
        final snapshot = await OtaSupervisorService.instance.getSnapshotStatus();
        return Response.ok(
          jsonEncode(snapshot),
          headers: {'Content-Type': 'application/json'},
        );
      } catch (e) {
        return Response.internalServerError(body: 'Failed to read OTA status: $e');
      }
    });

    router.post('/ota/check', (Request request) async {
      try {
        final ok = await OtaSupervisorService.instance.checkNow();
        if (!ok) {
          return Response(
            503,
            body: jsonEncode({'message': 'Supervisor not installed or unreachable'}),
          );
        }
        return Response.ok(
          jsonEncode({'message': 'OTA check triggered'}),
          headers: {'Content-Type': 'application/json'},
        );
      } catch (e) {
        return Response.internalServerError(body: 'Failed to trigger OTA check: $e');
      }
    });

    router.post('/ota/config', (Request request) async {
      try {
        final payload = await request.readAsString();
        final decoded = jsonDecode(payload);
        if (decoded is! Map) {
          return Response.badRequest(body: 'Expected JSON object');
        }
        final ok = await OtaSupervisorService.instance.updateConfig(
          Map<String, dynamic>.from(decoded),
        );
        if (!ok) {
          return Response(
            503,
            body: jsonEncode({'message': 'Supervisor not installed or unreachable'}),
          );
        }
        return Response.ok(
          jsonEncode({'message': 'OTA config updated'}),
          headers: {'Content-Type': 'application/json'},
        );
      } catch (e) {
        return Response.internalServerError(body: 'Failed to update OTA config: $e');
      }
    });

    router.post('/ota/push', (Request request) async {
      try {
        final target = (request.url.queryParameters['target'] ?? '').trim().toLowerCase();
        if (target != 'kiosk' && target != 'supervisor' && target != 'system') {
          return Response.badRequest(
            body: 'Invalid target. Must be kiosk, supervisor, or system.',
          );
        }
        final immediateParam = request.url.queryParameters['immediate']?.toLowerCase();
        final immediate = immediateParam == null ? true : immediateParam != 'false';
        final expectedSha256 = request.headers['X-Sha256'] ?? request.headers['x-sha256'];
        final romVersion = request.headers['X-Rom-Version'] ?? request.headers['x-rom-version'];
        final releaseNotes =
            request.headers['X-Release-Notes'] ?? request.headers['x-release-notes'];

        final stagingDir = await OtaSupervisorService.instance.getStagingDirPath();
        if (stagingDir == null || stagingDir.isEmpty) {
          return Response(503, body: 'OTA staging directory unavailable');
        }

        final ext = target == 'system' ? 'zip' : 'apk';
        final stagedFile = File(
          join(stagingDir, 'lan_${target}_${DateTime.now().millisecondsSinceEpoch}.$ext'),
        );
        final sink = stagedFile.openWrite();
        var totalBytes = 0;
        try {
          await for (final chunk in request.read()) {
            sink.add(chunk);
            totalBytes += chunk.length;
          }
          await sink.flush();
        } finally {
          await sink.close();
        }

        if (totalBytes == 0) {
          if (await stagedFile.exists()) await stagedFile.delete();
          return Response.badRequest(body: 'Empty OTA package upload');
        }

        final ok = await OtaSupervisorService.instance.pushLocalPackage(
          filePath: stagedFile.path,
          target: target,
          expectedSha256: expectedSha256,
          immediate: immediate,
          romVersion: romVersion,
          releaseNotes: releaseNotes,
        );
        if (!ok) {
          return Response(
            503,
            body: jsonEncode({'message': 'Failed to hand off package to Supervisor'}),
          );
        }

        return Response.ok(
          jsonEncode({
            'message': 'Package handed off to Supervisor',
            'target': target,
            'sizeBytes': totalBytes,
          }),
          headers: {'Content-Type': 'application/json'},
        );
      } catch (e) {
        return Response.internalServerError(body: 'LAN OTA push failed: $e');
      }
    });

    router.post('/ota/system/confirm', (Request request) async {
      try {
        if (_settingsService.getPendingPaymentOrderId() != null) {
          return Response(
            409,
            body: jsonEncode({'message': 'Kiosk has a pending payment; cannot start system OTA'}),
          );
        }
        final ok = await OtaSupervisorService.instance.confirmSystemOta();
        if (!ok) {
          return Response(503, body: jsonEncode({'message': 'Supervisor unreachable'}));
        }
        return Response.ok(
          jsonEncode({'message': 'System OTA installation requested'}),
          headers: {'Content-Type': 'application/json'},
        );
      } catch (e) {
        return Response.internalServerError(body: 'System OTA confirm failed: $e');
      }
    });

    router.post('/ota/system/cancel', (Request request) async {
      try {
        final ok = await OtaSupervisorService.instance.cancelSystemOta();
        if (!ok) {
          return Response(503, body: jsonEncode({'message': 'Supervisor unreachable'}));
        }
        return Response.ok(
          jsonEncode({'message': 'Staged system OTA cancelled'}),
          headers: {'Content-Type': 'application/json'},
        );
      } catch (e) {
        return Response.internalServerError(body: 'System OTA cancel failed: $e');
      }
    });

    final handler = Pipeline()
        .addMiddleware(logRequests())
        .addMiddleware(checkAuth)
        .addHandler(router.call);

    _server = await shelf_io.serve(handler, InternetAddress.anyIPv4, _port, shared: true);
    await _startDiscoveryResponder();
    debugPrint('Kiosk Server running at http://${_ipAddress ?? "0.0.0.0"}:$_port');
  }

  Future<void> _startDiscoveryResponder() async {
    if (_discoverySocket != null) return;
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryUdpPort,
        reuseAddress: true,
      );
      socket.broadcastEnabled = true;
      _discoverySocket = socket;
      socket.listen((event) async {
        if (event != RawSocketEvent.read) return;
        final datagram = socket.receive();
        if (datagram == null) return;
        final msg = utf8.decode(datagram.data, allowMalformed: true).trim();
        if (msg != discoveryProbeToken) return;
        final ip = _ipAddress ?? await _resolveIpAddress();
        if (ip == null || ip.isEmpty) return;
        _ipAddress = ip;
        final reply = jsonEncode({
          'type': 'secgo_kiosk',
          'deviceId': _deviceId,
          'kioskId': _settingsService.getKioskId(),
          'storeName': _settingsService.getStoreName(),
          'ip': ip,
          'port': _port,
        });
        socket.send(utf8.encode(reply), datagram.address, datagram.port);
      });
      debugPrint('Kiosk UDP discovery listening on :$discoveryUdpPort');
    } catch (e) {
      debugPrint('UDP discovery bind skipped: $e');
    }
  }

  Future<void> stopServer() async {
    _discoverySocket?.close();
    _discoverySocket = null;
    await _server?.close();
    _server = null;
  }

  Future<void> refreshIpAddress() async {
    _ipAddress = await _resolveIpAddress();
  }

  Future<String?> _resolveIpAddress() async {
    String? ip;
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );

      NetworkInterface? selectedInterface;

      try {
        selectedInterface = interfaces.firstWhere(
          (i) => i.name.toLowerCase().contains('ap') || i.name.toLowerCase().contains('tether'),
        );
      } catch (_) {}

      if (selectedInterface == null) {
        try {
          selectedInterface = interfaces.firstWhere((i) => i.name.toLowerCase().contains('wlan'));
        } catch (_) {}
      }

      if (selectedInterface == null) {
        try {
          selectedInterface = interfaces.firstWhere(
            (i) =>
                !i.name.toLowerCase().contains('rmnet') &&
                !i.name.toLowerCase().contains('ccmni') &&
                !i.name.toLowerCase().contains('pdp'),
          );
        } catch (_) {}
      }

      if (selectedInterface != null) {
        for (final addr in selectedInterface.addresses) {
          if (!addr.isLoopback) {
            ip = addr.address;
            break;
          }
        }
      }
    } catch (e) {
      debugPrint('Error listing network interfaces: $e');
    }

    if (ip == null) {
      try {
        final info = NetworkInfo();
        ip = await info.getWifiIP();
      } catch (_) {}
    }

    return ip;
  }
}
