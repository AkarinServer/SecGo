import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/models/product.dart';
import 'package:kiosk/services/android_launcher_service.dart';
import 'package:kiosk/services/android_network_service.dart';
import 'package:kiosk/services/android_notification_listener_service.dart';
import 'package:kiosk/services/cloud_sync_service.dart';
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
  static const String apiVersion = '1.2';
  static const int discoveryUdpPort = 45678;
  static const String discoveryProbeToken = 'SECGO_DISCOVER_V1';

  static const Map<String, String> _corsHeaders = {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Methods': 'GET, POST, PUT, PATCH, DELETE, OPTIONS',
    'Access-Control-Allow-Headers':
        'Authorization, Content-Type, X-Sync-Mode, X-Sha256, X-Rom-Version, X-Release-Notes',
  };

  HttpServer? _server;
  RawDatagramSocket? _discoverySocket;
  String? _pin;
  String? _ipAddress;
  final int _port = 8081;
  String? _deviceId;
  final SettingsService _settingsService = SettingsService();
  final AndroidNotificationListenerService _notificationListenerService =
      AndroidNotificationListenerService();
  final AndroidNetworkService _networkService = AndroidNetworkService();
  final AndroidLauncherService _launcherService = AndroidLauncherService();
  VoidCallback? onRestoreComplete;

  // Per-client PIN brute-force rate limiter (5 failed attempts -> 60s lockout)
  static const int _maxFailedPinAttempts = 5;
  static const Duration _pinLockoutDuration = Duration(seconds: 60);
  final Map<String, ({int failures, DateTime? lockedUntil})> _authFailures = {};

  String? get ipAddress => _ipAddress;
  int get port => _port;
  bool get isRunning => _server != null;

  void updateActivePin(String pin) {
    _pin = pin;
  }

  Response _jsonResponse(int statusCode, Object body) {
    return Response(
      statusCode,
      body: jsonEncode(body),
      headers: const {'Content-Type': 'application/json'},
    );
  }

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

    Handler corsMiddleware(Handler innerHandler) {
      return (Request request) async {
        if (request.method == 'OPTIONS') {
          return Response(204, headers: _corsHeaders);
        }
        final response = await innerHandler(request);
        return response.change(headers: _corsHeaders);
      };
    }

    Handler checkAuth(Handler innerHandler) {
      return (Request request) {
        final connInfo = request.context['shelf.io.connection_info'] as HttpConnectionInfo?;
        final clientKey = connInfo?.remoteAddress.address ?? 'unknown';
        final now = DateTime.now();
        final state = _authFailures[clientKey];
        if (state?.lockedUntil != null && now.isBefore(state!.lockedUntil!)) {
          final retrySec = state.lockedUntil!.difference(now).inSeconds.clamp(1, 60);
          return _jsonResponse(429, {
            'error': 'Too many invalid PIN attempts. Try again in ${retrySec}s.',
            'code': 'PIN_LOCKED',
            'retryAfterSeconds': retrySec,
          });
        }

        final authHeader = request.headers['Authorization'];
        if (authHeader != 'Bearer $_pin') {
          final prevFailures = (state?.lockedUntil != null && !now.isBefore(state!.lockedUntil!))
              ? 0
              : (state?.failures ?? 0);
          final nextFailures = prevFailures + 1;
          final lockedUntil = nextFailures >= _maxFailedPinAttempts
              ? now.add(_pinLockoutDuration)
              : null;
          _authFailures[clientKey] = (failures: nextFailures, lockedUntil: lockedUntil);
          return _jsonResponse(lockedUntil != null ? 429 : 403, {
            'error': lockedUntil != null
                ? 'Too many invalid PIN attempts. Locked for 60s.'
                : 'Invalid PIN',
            'code': lockedUntil != null ? 'PIN_LOCKED' : 'INVALID_PIN',
          });
        }

        if (state != null) {
          _authFailures.remove(clientKey);
        }
        return innerHandler(request);
      };
    }

    router.get('/status', (Request request) {
      return _jsonResponse(200, {
        'status': 'online',
        'api_version': apiVersion,
        'device': 'kiosk',
        'device_id': _deviceId,
        'kiosk_id': _settingsService.getKioskId(),
        'store_name': _settingsService.getStoreName(),
        'ip': _ipAddress,
        'port': _port,
      });
    });

    // Endpoint: Unified Terminal Diagnostics (Dashboard / Control Center Snapshot)
    router.get('/diagnostics', (Request request) async {
      try {
        final skuCount = await DatabaseHelper.instance.getProductCount();
        final noBarcodeCount = await DatabaseHelper.instance.getNoBarcodeProductCount();
        final todaySummary = await DatabaseHelper.instance.getTodayPaidSummary();
        final qrs = _settingsService.getPaymentQrs();
        final pendingOrderId = _settingsService.getPendingPaymentOrderId();

        bool notifEnabled = false;
        Map<String, dynamic> alipayState = const {};
        Map<String, dynamic> wechatState = const {};
        try {
          notifEnabled = await _notificationListenerService.isEnabled();
          alipayState = await _notificationListenerService.getAlipayState();
          wechatState = await _notificationListenerService.getWechatState();
        } catch (_) {}

        bool hotspotEnabled = false;
        String? hotspotMode;
        String? hotspotSsid;
        bool mobileDataEnabled = false;
        try {
          if (Platform.isAndroid) {
            final hs = await _networkService.getHotspotInfo();
            hotspotEnabled = hs.enabled;
            hotspotMode = hs.mode;
            hotspotSsid = hs.ssid;
            mobileDataEnabled = await _networkService.getMobileDataEnabled();
          }
        } catch (_) {}

        Map<String, dynamic> otaSnapshot = const {};
        try {
          await OtaSupervisorService.instance.requestStatus();
          otaSnapshot = await OtaSupervisorService.instance.getSnapshotStatus();
        } catch (_) {}

        return _jsonResponse(200, {
          'api_version': apiVersion,
          'timestamp_ms': DateTime.now().millisecondsSinceEpoch,
          'device': {
            'device_id': _deviceId,
            'kiosk_id': _settingsService.getKioskId(),
            'store_name': _settingsService.getStoreName(),
            'ip': _ipAddress,
            'port': _port,
            'server_running': isRunning,
          },
          'inventory': {
            'sku_count': skuCount,
            'no_barcode_count': noBarcodeCount,
          },
          'today': {
            'paid_order_count': todaySummary.count,
            'revenue': todaySummary.revenue,
          },
          'payment': {
            'configured_providers': qrs.keys.toList()..sort(),
            'has_pending_payment': pendingOrderId != null,
            'pending_order_id': pendingOrderId,
          },
          'notifications': {
            'listener_enabled': notifEnabled,
            'alipay': alipayState,
            'wechat': wechatState,
          },
          'network': {
            'ip': _ipAddress,
            'port': _port,
            'hotspot_enabled': hotspotEnabled,
            'hotspot_mode': hotspotMode,
            'hotspot_ssid': hotspotSsid,
            'mobile_data_enabled': mobileDataEnabled,
          },
          'ota': otaSnapshot,
          'config': _settingsService.exportStoreConfig(),
        });
      } catch (e) {
        return _jsonResponse(500, {
          'error': 'Failed to collect diagnostics: $e',
          'code': 'DIAGNOSTICS_FAILED',
        });
      }
    });

    router.get('/config', (Request request) {
      return _jsonResponse(200, _settingsService.exportStoreConfig());
    });

    Future<Response> handleUpdateConfig(Request request) async {
      try {
        final payload = await request.readAsString();
        final decoded = jsonDecode(payload);
        if (decoded is! Map) {
          return _jsonResponse(400, {
            'error': 'Expected JSON object',
            'code': 'INVALID_BODY',
          });
        }
        final map = Map<String, dynamic>.from(decoded);
        await _settingsService.applyStoreConfig(map);
        unawaited(CloudSyncService.instance.pushLocalConfigToCloud());
        final willStop = map['backgroundServerEnabled'] == false;
        if (willStop) {
          Future.delayed(const Duration(milliseconds: 300), () {
            unawaited(stopServer());
          });
        }
        return _jsonResponse(200, {
          'message': 'Store config updated',
          'config': _settingsService.exportStoreConfig(),
          'serverWillStop': willStop,
        });
      } catch (e) {
        return _jsonResponse(500, {
          'error': 'Failed to update store config: $e',
          'code': 'CONFIG_UPDATE_FAILED',
        });
      }
    }

    router.post('/config', handleUpdateConfig);
    router.put('/config', handleUpdateConfig);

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
        final isReplace = syncMode == 'replace';
        final payload = await request.readAsString();
        if (payload.trim().isEmpty) {
          if (isReplace) {
            return _jsonResponse(400, {
              'error': 'Empty body is not allowed in replace mode',
              'code': 'EMPTY_REPLACE_REJECTED',
            });
          }
          return Response.ok(jsonEncode({'message': 'Synced 0 products'}));
        }

        final decoded = jsonDecode(payload);
        if (decoded is! List) {
          return _jsonResponse(400, {
            'error': 'Expected JSON array of products',
            'code': 'INVALID_PRODUCTS_PAYLOAD',
          });
        }
        if (isReplace && decoded.isEmpty) {
          return _jsonResponse(400, {
            'error': 'Empty product list is not allowed in replace mode',
            'code': 'EMPTY_REPLACE_REJECTED',
          });
        }

        final products = <Product>[];
        for (final item in decoded) {
          if (item is! Map) {
            return _jsonResponse(400, {
              'error': 'Invalid product entry',
              'code': 'INVALID_PRODUCT',
            });
          }
          final product = Product.fromJson(Map<String, dynamic>.from(item));
          if (product.barcode.trim().isEmpty) {
            return _jsonResponse(400, {
              'error': 'Product barcode cannot be empty',
              'code': 'EMPTY_BARCODE',
            });
          }
          products.add(product);
        }

        await DatabaseHelper.instance.syncProductsBatch(
          products,
          replace: isReplace,
        );
        unawaited(CloudSyncService.instance.syncProductsBidirectional());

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

    // Endpoint: Inspect Payment QRs
    router.get('/payment_qrs', (Request request) {
      final includeData = request.url.queryParameters['include_data'] == '1';
      final qrs = _settingsService.getPaymentQrs();
      return _jsonResponse(200, {
        'providers': qrs.keys.toList()..sort(),
        if (includeData) 'items': qrs,
      });
    });

    // Endpoint: Delete Payment QR for provider
    router.delete('/payment_qr/<provider>', (Request request, String provider) async {
      final removed = await _settingsService.removePaymentQrForProvider(provider);
      if (!removed) {
        return _jsonResponse(404, {
          'error': 'Payment QR not found for provider: $provider',
          'code': 'NOT_FOUND',
        });
      }
      unawaited(CloudSyncService.instance.deletePaymentQrInCloud(provider));
      return _jsonResponse(200, {
        'message': 'Payment QR removed',
        'provider': provider.trim().toLowerCase(),
      });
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
        final clean = raw.contains(',') ? raw.split(',').last : raw;
        Uint8List? decodedBytes;
        try {
          decodedBytes = base64Decode(clean);
        } catch (_) {}

        if (provider != null && provider.isNotEmpty) {
          await _settingsService.setPaymentQrForProvider(provider, raw);
          if (decodedBytes != null && decodedBytes.isNotEmpty) {
            unawaited(CloudSyncService.instance.pushPaymentQrToCloud(provider, decodedBytes));
          }
          return Response.ok(jsonEncode({'message': 'Payment QR updated', 'provider': provider}));
        }

        await _settingsService.setPaymentQr(raw);
        if (decodedBytes != null && decodedBytes.isNotEmpty) {
          unawaited(CloudSyncService.instance.pushPaymentQrToCloud('default', decodedBytes));
        }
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
          try {
            final clean = qr.contains(',') ? qr.split(',').last : qr;
            final bytes = base64Decode(clean);
            if (bytes.isNotEmpty) {
              unawaited(CloudSyncService.instance.pushPaymentQrToCloud(provider, bytes));
            }
          } catch (_) {}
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
      const maxRestoreBytes = 100 * 1024 * 1024;
      File? tempFile;
      try {
        final dbPath = await getDatabasesPath();
        final tempPath = join(
          dbPath,
          'temp_restore_${DateTime.now().millisecondsSinceEpoch}.db',
        );
        tempFile = File(tempPath);
        final sink = tempFile.openWrite();
        var totalBytes = 0;
        var tooLarge = false;
        try {
          await for (final chunk in request.read()) {
            totalBytes += chunk.length;
            if (totalBytes > maxRestoreBytes) {
              tooLarge = true;
              break;
            }
            sink.add(chunk);
          }
          await sink.flush();
        } finally {
          await sink.close();
        }

        if (tooLarge) {
          return Response(413, body: 'Backup file exceeds 100MB limit');
        }
        if (totalBytes == 0) {
          return Response.badRequest(body: 'Empty backup file');
        }

        final restoredMeta = await DatabaseHelper.instance.restoreProductsFromBackup(tempPath);
        if (restoredMeta.isNotEmpty) {
          await _settingsService.restoreFromAppMeta(restoredMeta);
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
      } finally {
        if (tempFile != null) {
          try {
            if (await tempFile.exists()) {
              await tempFile.delete();
            }
          } catch (_) {}
        }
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
      File? stagedFile;
      var handedOff = false;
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

        // Purge stale LAN staging artifacts so /data never fills up across OTA pushes
        try {
          final dir = Directory(stagingDir);
          if (await dir.exists()) {
            await for (final entity in dir.list()) {
              if (entity is File) {
                try {
                  await entity.delete();
                } catch (_) {}
              }
            }
          }
        } catch (_) {}

        final ext = target == 'system' ? 'zip' : 'apk';
        stagedFile = File(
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
        handedOff = true;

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
      } finally {
        if (!handedOff && stagedFile != null) {
          try {
            if (await stagedFile.exists()) {
              await stagedFile.delete();
            }
          } catch (_) {}
        }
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

    // Endpoint: Rotate Admin PIN remotely (requires valid current Bearer PIN)
    router.post('/admin/pin', (Request request) async {
      try {
        final payload = await request.readAsString();
        final decoded = jsonDecode(payload);
        if (decoded is! Map) {
          return _jsonResponse(400, {
            'error': 'Expected JSON object',
            'code': 'INVALID_BODY',
          });
        }
        final newPin = (decoded['newPin'] ?? decoded['new_pin'] ?? '').toString().trim();
        if (!RegExp(r'^[0-9]{4,6}$').hasMatch(newPin)) {
          return _jsonResponse(400, {
            'error': 'PIN must be 4 to 6 numeric digits',
            'code': 'INVALID_PIN_FORMAT',
          });
        }
        await _settingsService.setPin(newPin);
        _pin = newPin;
        return _jsonResponse(200, {
          'message': 'Admin PIN updated',
        });
      } catch (e) {
        return _jsonResponse(500, {
          'error': 'Failed to update PIN: $e',
          'code': 'PIN_UPDATE_FAILED',
        });
      }
    });

    // Endpoint: Remote Maintenance Commands (Manager App / Future Web Console)
    router.post('/admin/command', (Request request) async {
      try {
        final payload = await request.readAsString();
        final decoded = jsonDecode(payload);
        if (decoded is! Map) {
          return _jsonResponse(400, {
            'error': 'Expected JSON object',
            'code': 'INVALID_BODY',
          });
        }
        final command = (decoded['command'] ?? '').toString().trim().toLowerCase();
        final params = decoded['params'] is Map
            ? Map<String, dynamic>.from(decoded['params'] as Map)
            : const <String, dynamic>{};

        switch (command) {
          case 'wake_supervisor':
            final ok = await OtaSupervisorService.instance.wakeSupervisor();
            await OtaSupervisorService.instance.requestStatus();
            return _jsonResponse(200, {
              'command': command,
              'ok': ok,
              'message': ok ? 'Supervisor awakened' : 'Supervisor unavailable',
            });

          case 'pause_watchdog':
            final minutes = ((params['minutes'] as num?)?.toInt() ?? 15).clamp(1, 120);
            final reason = (params['reason']?.toString().trim().isNotEmpty == true)
                ? params['reason'].toString().trim()
                : 'remote_admin';
            final ok = await OtaSupervisorService.instance.pauseWatchdog(
              duration: Duration(minutes: minutes),
              reason: reason,
            );
            return _jsonResponse(200, {
              'command': command,
              'ok': ok,
              'minutes': minutes,
              'message': ok ? 'Watchdog paused for $minutes minutes' : 'Supervisor unavailable',
            });

          case 'resume_watchdog':
            final ok = await OtaSupervisorService.instance.resumeWatchdog();
            return _jsonResponse(200, {
              'command': command,
              'ok': ok,
              'message': ok ? 'Watchdog resumed' : 'Supervisor unavailable',
            });

          case 'open_launcher':
            await _settingsService.setPendingPaymentOrderId(null);
            await OtaSupervisorService.instance.pauseWatchdog(
              duration: const Duration(minutes: 15),
              reason: 'remote_open_launcher',
            );
            final pkg = _settingsService.getHomeAppPackage();
            var launched = false;
            if (pkg != null && pkg.isNotEmpty) {
              launched = await _launcherService.openApp(pkg);
            }
            if (!launched) {
              await _launcherService.openLauncherHome();
            }
            return _jsonResponse(200, {
              'command': command,
              'ok': true,
              'message': 'Launcher opened and watchdog paused for 15 minutes',
            });

          case 'list_apps':
            final apps = await _launcherService.listLaunchableApps();
            apps.sort((a, b) {
              final al = (a['label'] ?? a['packageName'] ?? '').toLowerCase();
              final bl = (b['label'] ?? b['packageName'] ?? '').toLowerCase();
              return al.compareTo(bl);
            });
            return _jsonResponse(200, {
              'command': command,
              'ok': true,
              'apps': apps,
            });

          case 'open_notification_settings':
            await _notificationListenerService.openSettings();
            return _jsonResponse(200, {
              'command': command,
              'ok': true,
              'message': 'Notification listener settings opened on kiosk',
            });

          case 'refresh_network':
            await refreshIpAddress();
            return _jsonResponse(200, {
              'command': command,
              'ok': true,
              'ip': _ipAddress,
              'port': _port,
            });

          case 'clear_pending_payment':
            await _settingsService.setPendingPaymentOrderId(null);
            return _jsonResponse(200, {
              'command': command,
              'ok': true,
              'message': 'Pending payment marker cleared',
            });

          case 'reboot_device':
            final forceImmediate = params['forceImmediate'] == true;
            final ok = await OtaSupervisorService.instance.rebootDevice(
              forceImmediate: forceImmediate,
            );
            return _jsonResponse(200, {
              'command': command,
              'ok': ok,
              'message': ok ? 'Reboot command sent to Supervisor' : 'Supervisor unavailable',
            });

          default:
            return _jsonResponse(400, {
              'error': 'Unknown command: $command',
              'code': 'UNKNOWN_COMMAND',
            });
        }
      } catch (e) {
        return _jsonResponse(500, {
          'error': 'Command execution failed: $e',
          'code': 'COMMAND_FAILED',
        });
      }
    });

    // Endpoint: Read public CloudServer pairing state (used by Manager for one-click cloud provisioning)
    router.get('/cloud/config', (Request request) {
      final snap = CloudSyncService.instance.statusNotifier.value;
      return _jsonResponse(200, {
        ..._settingsService.exportCloudConfigPublic(),
        'linkState': snap.state.name,
        'lastHeartbeatMs': snap.lastHeartbeatMs,
        'lastSyncMs': snap.lastSyncMs,
        'lastError': snap.lastError,
      });
    });

    // Endpoint: Provision or update CloudServer pairing credentials from Manager over LAN
    router.post('/cloud/config', (Request request) async {
      try {
        final raw = await request.readAsString();
        final decoded = jsonDecode(raw);
        if (decoded is! Map) {
          return _jsonResponse(400, {'error': 'Expected JSON object'});
        }
        final map = Map<String, dynamic>.from(decoded);
        if (map['clear'] == true) {
          await _settingsService.clearCloudPairing();
        } else {
          final enabled = map['enabled'] is bool
              ? map['enabled'] as bool
              : _settingsService.isCloudEnabled();
          final baseUrl = map['baseUrl']?.toString() ?? _settingsService.getCloudBaseUrl();
          final storeId = map['storeId']?.toString() ?? _settingsService.getCloudStoreId();
          final token = map['deviceToken']?.toString();
          await _settingsService.saveCloudPairing(
            enabled: enabled,
            baseUrl: baseUrl,
            storeId: storeId,
            deviceToken: token,
          );
        }
        await CloudSyncService.instance.reconfigureFromSettings();
        return _jsonResponse(200, {
          'ok': true,
          ..._settingsService.exportCloudConfigPublic(),
        });
      } catch (e) {
        return _jsonResponse(400, {'error': 'Invalid cloud config: $e'});
      }
    });

    router.post('/cloud/reconnect', (Request request) async {
      await CloudSyncService.instance.reconfigureFromSettings();
      return _jsonResponse(200, {'ok': true});
    });

    final handler = Pipeline()
        .addMiddleware(logRequests())
        .addMiddleware(corsMiddleware)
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
        while (true) {
          final datagram = socket.receive();
          if (datagram == null) break;
          final msg = utf8.decode(datagram.data, allowMalformed: true).trim();
          if (msg != discoveryProbeToken) continue;
          final ip = await _resolveIpAddress() ?? _ipAddress;
          if (ip == null || ip.isEmpty) continue;
          _ipAddress = ip;
          final reply = jsonEncode({
            'type': 'secgo_kiosk',
            'deviceId': _deviceId,
            'kioskId': _settingsService.getKioskId(),
            'storeName': _settingsService.getStoreName(),
            'ip': ip,
            'port': _port,
          });
          try {
            socket.send(utf8.encode(reply), datagram.address, datagram.port);
          } catch (_) {}
        }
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
