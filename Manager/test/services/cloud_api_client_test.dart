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

    test('OIDC token exchange stores session and calls store-scoped CloudServer APIs', () async {
      final mockClient = MockClient((req) async {
        if (req.url.path == '/api/session' && req.method == 'POST') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['provider'], 'google');
          expect(body['idToken'], 'fake_google_jwt');
          return http.Response(
            jsonEncode({
              'token': 'session_tok_43chars_aaaaaaaaaaaaaaaaaaaaaaa',
              'subject': 'google:owner@example.com',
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

        if (req.url.path == '/api/stores/store-1/devices/kiosk-01/commands' &&
            req.method == 'POST') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['type'], 'reboot');
          return http.Response(
            jsonEncode({
              'ok': true,
              'pushedRealtime': true,
              'command': {
                'id': 'cmd_abc',
                'deviceId': 'kiosk-01',
                'type': 'reboot',
                'safeOnly': true,
                'status': 'pending',
                'createdBy': 'google:owner@example.com',
                'createdAt': 1700000000000,
                'updatedAt': 1700000000000,
                'payload': {},
              },
            }),
            200,
          );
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

        return http.Response('Not found', 404);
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
      final devices = await api.listDevices();
      expect(devices.length, 1);
      expect(devices.first.deviceId, 'kiosk-01');
      expect(devices.first.wsConnected, isTrue);

      final cmdRes = await api.enqueueCommand(deviceId: 'kiosk-01', type: 'reboot');
      expect(cmdRes.pushedRealtime, isTrue);
      expect(cmdRes.command.id, 'cmd_abc');

      final barcodeProduct = await api.lookupBarcode('6901234567890');
      expect(barcodeProduct, isNotNull);
      expect(barcodeProduct!.name, 'Iced Green Tea');
      expect(barcodeProduct.price, 4.5);
    });
  });
}
