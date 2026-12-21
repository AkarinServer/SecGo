import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:manager/services/cloud_api_client.dart';
import 'package:manager/services/cloud_auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('CloudAuthService & CloudApiClient', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await CloudAuthService.instance.signOut();
    });

    test('OIDC token exchange stores session and calls upgraded CloudServer APIs', () async {
      final mockClient = MockClient((req) async {
        if (req.url.path == '/api/session' && req.method == 'POST') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['provider'], 'google');
          expect(body['idToken'], 'fake_google_jwt');
          return http.Response(
            jsonEncode({
              'token': 'session_tok_43chars_aaaaaaaaaaaaaaaaaaaaaaa',
              'subject': 'owner@example.com',
              'role': 'owner',
              'device': 'web_123',
              'expires': DateTime.now().add(const Duration(days: 30)).millisecondsSinceEpoch,
            }),
            200,
          );
        }

        expect(
          req.headers['Authorization'],
          'Bearer session_tok_43chars_aaaaaaaaaaaaaaaaaaaaaaa',
        );

        if (req.url.path == '/api/stores' && req.method == 'GET') {
          return http.Response(
            jsonEncode({
              'stores': [
                {'storeId': 'default', 'label': '主门店', 'createdAt': 1000, 'lastSeenAt': 2000},
                {'storeId': 'store-1', 'label': '分店一', 'createdAt': 1500, 'lastSeenAt': 2500},
              ],
            }),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }

        if (req.url.path == '/api/stores' && req.method == 'POST') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['storeId'], 'store-2');
          return http.Response(jsonEncode({'ok': true, 'storeId': 'store-2'}), 200);
        }

        if (req.url.path == '/api/sessions' && req.method == 'GET') {
          return http.Response(
            jsonEncode({
              'currentDevice': 'web_123',
              'sessions': [
                {
                  'device': 'web_123',
                  'subject': 'owner@example.com',
                  'label': 'SecGo Web Console',
                  'provider': 'google',
                  'role': 'owner',
                  'createdAt': 1000,
                  'expires': 9999999999999,
                },
                {
                  'device': 'app_456',
                  'subject': 'staff@example.com',
                  'label': 'SecGo Manager App',
                  'provider': 'microsoft',
                  'role': 'admin',
                  'createdAt': 1200,
                  'expires': 9999999999999,
                },
              ],
            }),
            200,
          );
        }

        if (req.url.path == '/api/sessions/revoke-others' && req.method == 'POST') {
          return http.Response(jsonEncode({'ok': true, 'revoked': 1}), 200);
        }

        if (req.url.path == '/api/admin/allowlist' && req.method == 'GET') {
          return http.Response(
            jsonEncode({
              'role': 'owner',
              'canManage': true,
              'bootstrap': {
                'google': ['owner@example.com'],
                'microsoft': [],
              },
              'dynamic': [
                {
                  'provider': 'all',
                  'email': 'staff@example.com',
                  'addedBy': 'owner@example.com',
                  'addedAt': 1700000000000,
                },
              ],
            }),
            200,
          );
        }

        if (req.url.path == '/api/admin/allowlist' && req.method == 'DELETE') {
          return http.Response(jsonEncode({'ok': true, 'revokedSessions': 2}), 200);
        }

        if (req.url.path == '/api/stores/store-1/devices' && req.method == 'GET') {
          return http.Response(
            jsonEncode({
              'storeId': 'store-1',
              'devices': [
                {
                  'deviceId': 'kiosk-01',
                  'storeId': 'store-1',
                  'label': 'Front Counter',
                  'scopes': ['control', 'sync'],
                  'online': true,
                  'wsConnected': true,
                  'lastHeartbeatAt': 1700000000000,
                  'configRev': 2,
                  'qrRev': 1,
                  'telemetry': {'kioskVersionName': '1.2.0'},
                },
              ],
            }),
            200,
          );
        }

        if (req.url.path == '/api/stores/store-1/orders' && req.method == 'GET') {
          expect(req.url.queryParameters['status'], 'paid');
          expect(req.url.queryParameters['untilMs'], '1800000000000');
          return http.Response(
            jsonEncode({
              'orders': [
                {
                  'id': 'ord_1',
                  'device_id': 'kiosk-01',
                  'items': [
                    {'barcode': '6901', 'name': 'Tea', 'price': 4.5, 'quantity': 2},
                  ],
                  'total_amount': 9.0,
                  'timestamp': 1700000000000,
                  'status': 'paid_alipay',
                },
              ],
              'summary': {
                'paidCount': 350,
                'totalRevenue': 3150.0,
                'alipayRevenue': 2000.0,
                'wechatRevenue': 1000.0,
                'manualRevenue': 150.0,
              },
            }),
            200,
          );
        }

        if (req.url.path == '/api/stores/store-1/devices/kiosk-01/commands' &&
            req.method == 'POST') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['type'], 'update_pin');
          expect(body['payload'], {'newPin': '5678'});
          return http.Response(
            jsonEncode({
              'ok': true,
              'pushedRealtime': true,
              'command': {
                'id': 'cmd_abc',
                'deviceId': 'kiosk-01',
                'type': 'update_pin',
                'safeOnly': true,
                'status': 'pending',
                'createdBy': 'owner@example.com',
                'createdAt': 1700000000000,
                'updatedAt': 1700000000000,
                'payload': {'newPin': '5678'},
              },
            }),
            200,
          );
        }

        if (req.url.path == '/api/stores/store-1/devices/kiosk-01/backups/bkp_1' &&
            req.method == 'DELETE') {
          return http.Response(jsonEncode({'ok': true}), 200);
        }

        if (req.url.path == '/api/stores/store-1/pitr/bookmarks' && req.method == 'GET') {
          return http.Response(
            jsonEncode({
              'bookmarks': [
                {
                  'bookmark': 'bm_001',
                  'label': 'Before price change',
                  'createdBy': 'owner@example.com',
                  'createdAt': 1700000000000,
                },
              ],
            }),
            200,
          );
        }

        if (req.url.path == '/api/stores/store-1/pitr/bookmark' && req.method == 'POST') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['label'], 'Nightly snapshot');
          return http.Response(jsonEncode({'bookmark': 'bm_002'}), 200);
        }

        if (req.url.path == '/api/barcode/6901234567890' && req.method == 'GET') {
          return http.Response(
            jsonEncode({
              'barcode': '6901234567890',
              'name': 'Iced Green Tea',
              'price': 4.5,
              'brand': 'TeaCo',
              'source': 'cache',
            }),
            200,
          );
        }

        return http.Response('Not found: ${req.method} ${req.url.path}', 404);
      });

      final signInRes = await CloudAuthService.instance.signInWithOidcToken(
        baseUrl: 'https://cloud.secgo.app/',
        storeId: 'store-1',
        provider: 'google',
        idToken: 'fake_google_jwt',
        client: mockClient,
      );
      expect(signInRes.ok, isTrue);
      expect(CloudAuthService.instance.isSignedIn, isTrue);

      final api = CloudApiClient(client: mockClient);

      final stores = await api.listStores();
      expect(stores.length, 2);
      await api.createStore(storeId: 'store-2', label: '分店二');

      final sess = await api.listSessions();
      expect(sess.currentDevice, 'web_123');
      expect(sess.sessions.length, 2);
      expect(await api.revokeOtherSessions(), 1);

      final allow = await api.getAdminAllowlist();
      expect(allow.canManage, isTrue);
      expect(allow.role, 'owner');
      expect(await api.removeAdminAllowlistEmail(email: 'staff@example.com', provider: 'all'), 2);

      final devices = await api.listDevices();
      expect(devices.length, 1);
      expect(devices.first.deviceId, 'kiosk-01');

      final orderRes = await api.queryOrders(
        status: 'paid',
        untilMs: 1800000000000,
      );
      expect(orderRes.orders.first.deviceId, 'kiosk-01');
      expect(orderRes.summary.paidCount, 350);
      expect(orderRes.summary.totalRevenue, 3150.0);

      final cmdRes = await api.enqueueCommand(
        deviceId: 'kiosk-01',
        type: 'update_pin',
        payload: {'newPin': '5678'},
      );
      expect(cmdRes.pushedRealtime, isTrue);

      await api.deleteBackup('kiosk-01', 'bkp_1');

      final bookmarks = await api.listPitrBookmarks();
      expect(bookmarks.single.bookmark, 'bm_001');
      expect(await api.createPitrBookmark(label: 'Nightly snapshot'), 'bm_002');

      final barcodeProduct = await api.lookupBarcode('6901234567890');
      expect(barcodeProduct, isNotNull);
      expect(barcodeProduct!.name, 'Iced Green Tea');
    });
  });
}
