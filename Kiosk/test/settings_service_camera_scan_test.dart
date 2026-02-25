import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kiosk/services/settings_service.dart';

void main() {
  group('SettingsService camera barcode recognition', () {
    late Directory tempDir;
    late SettingsService service;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('kiosk_settings_test_');
      Hive.init(tempDir.path);
      service = SettingsService();
      await service.init();
    });

    tearDown(() async {
      await Hive.close();
      await tempDir.delete(recursive: true);
    });

    test('defaults to disabled on fresh install', () {
      expect(service.getCameraBarcodeRecognitionEnabled(), isFalse);
    });

    test('persists toggle value once configured', () async {
      await service.setCameraBarcodeRecognitionEnabled(true);
      expect(service.getCameraBarcodeRecognitionEnabled(), isTrue);

      await service.setCameraBarcodeRecognitionEnabled(false);
      expect(service.getCameraBarcodeRecognitionEnabled(), isFalse);
    });

    test('defaults to enabled for existing installs without explicit toggle', () async {
      await service.setPin('1234');

      expect(service.getCameraBarcodeRecognitionEnabled(), isTrue);
    });
  });
}
