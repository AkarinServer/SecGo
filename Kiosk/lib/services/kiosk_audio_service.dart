import 'dart:io';

import 'package:flutter/services.dart';
import 'package:kiosk/services/settings_service.dart';

class KioskAudioService {
  KioskAudioService._();

  static final KioskAudioService instance = KioskAudioService._();
  static const MethodChannel _channel = MethodChannel('com.secgo.kiosk/audio');

  final SettingsService _settings = SettingsService();

  bool get _enabled {
    try {
      return _settings.isVoiceEnabled();
    } catch (_) {
      return true;
    }
  }

  Future<bool> isTtsReady() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('isTtsReady') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> hasExternalHidKeyboard() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('hasExternalHidKeyboard') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> playScanSuccess() async {
    if (!Platform.isAndroid || !_enabled) return;
    try {
      await _channel.invokeMethod('playScanSuccess');
    } catch (_) {}
  }

  Future<void> playScanError({bool speakHint = true}) async {
    if (!Platform.isAndroid || !_enabled) return;
    try {
      await _channel.invokeMethod('playScanError');
      if (speakHint) {
        await _channel.invokeMethod<bool>('speak', {'text': '未找到该商品'});
      }
    } catch (_) {}
  }

  Future<void> announceCheckout(double amount) async {
    if (!Platform.isAndroid || !_enabled) return;
    final formatted = amount.toStringAsFixed(2);
    try {
      await _channel.invokeMethod<bool>('speak', {'text': '请扫码支付 $formatted 元'});
    } catch (_) {}
  }

  Future<void> announcePaymentSuccess() async {
    if (!Platform.isAndroid || !_enabled) return;
    try {
      await _channel.invokeMethod('playPaymentSuccess');
      await _channel.invokeMethod<bool>('speak', {'text': '支付成功，谢谢惠顾'});
    } catch (_) {}
  }
}
