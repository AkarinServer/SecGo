import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk/services/cloud_sync_service.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('CloudSyncService helpers', () {
    test('buildHttpUri and buildWebSocketUri normalize base URL and encode storeId', () {
      final httpUri = CloudSyncService.buildHttpUri(
        'https://cloud.secgo.app///',
        'store 01',
        '/products/sync',
      );
      expect(
        httpUri.toString(),
        'https://cloud.secgo.app/api/stores/store%2001/products/sync',
      );

      final wssUri = CloudSyncService.buildWebSocketUri(
        'https://cloud.secgo.app/',
        'default',
      );
      expect(wssUri.toString(), 'wss://cloud.secgo.app/api/stores/default/ws');

      final wsUri = CloudSyncService.buildWebSocketUri(
        'http://127.0.0.1:8787',
        'default',
      );
      expect(wsUri.toString(), 'ws://127.0.0.1:8787/api/stores/default/ws');
    });

    test('computeBackoffDelay grows exponentially and caps at 60s', () {
      expect(CloudSyncService.computeBackoffDelay(0), const Duration(seconds: 2));
      expect(CloudSyncService.computeBackoffDelay(1), const Duration(seconds: 4));
      expect(CloudSyncService.computeBackoffDelay(2), const Duration(seconds: 8));
      expect(CloudSyncService.computeBackoffDelay(5), const Duration(seconds: 60));
      expect(CloudSyncService.computeBackoffDelay(99), const Duration(seconds: 60));
    });

    test('SettingsService persists cloud pairing without exposing raw token in public export', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsService();
      await settings.init();

      expect(settings.isCloudConfigured(), isFalse);

      await settings.saveCloudPairing(
        enabled: true,
        baseUrl: 'https://cloud.secgo.app/',
        storeId: 'store-a',
        deviceToken: 'secret_device_token_123',
      );

      expect(settings.isCloudConfigured(), isTrue);
      expect(settings.getCloudBaseUrl(), 'https://cloud.secgo.app');
      expect(settings.getCloudStoreId(), 'store-a');
      expect(settings.getCloudDeviceToken(), 'secret_device_token_123');

      final pub = settings.exportCloudConfigPublic();
      expect(pub['configured'], isTrue);
      expect(pub['hasToken'], isTrue);
      expect(pub.containsKey('deviceToken'), isFalse);

      await settings.clearCloudPairing();
      expect(settings.isCloudConfigured(), isFalse);
      expect(settings.getCloudDeviceToken(), isEmpty);
    });
  });
}
