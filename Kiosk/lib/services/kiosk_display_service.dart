import 'dart:io';

import 'package:flutter/services.dart';

/// Controls the HST-D1 eDP LCD window backlight and immersive kiosk display.
class KioskDisplayService {
  KioskDisplayService._();

  static final KioskDisplayService instance = KioskDisplayService._();
  static const MethodChannel _channel = MethodChannel('com.secgo.kiosk/display');

  /// Standby LCD backlight level (8%) — readable at close range while saving
  /// backlight power and extending eDP LCD panel lifespan during idle periods.
  static const double standbyBrightness = 0.08;

  Future<void> dimForStandby() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('setScreenBrightness', {
        'brightness': standbyBrightness,
      });
    } catch (_) {}
  }

  Future<void> restoreBrightness() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('setScreenBrightness', {
        'brightness': null,
      });
    } catch (_) {}
  }
}
