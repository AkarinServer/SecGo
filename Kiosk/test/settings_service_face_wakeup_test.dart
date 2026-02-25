import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:kiosk/services/settings_service.dart';

void main() {
  group('SettingsService face wakeup setting', () {
    late Directory tempDir;
    late SettingsService service;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('kiosk_face_wakeup_');
      Hive.init(tempDir.path);
      service = SettingsService();
      await service.init();
    });

    tearDown(() async {
      await Hive.close();
      await tempDir.delete(recursive: true);
    });

    test('defaults to enabled on fresh install', () {
      expect(service.getFaceWakeupEnabled(), isTrue);
    });

    test('persists configured value', () async {
      await service.setFaceWakeupEnabled(false);
      expect(service.getFaceWakeupEnabled(), isFalse);

      await service.setFaceWakeupEnabled(true);
      expect(service.getFaceWakeupEnabled(), isTrue);
    });
  });
}
