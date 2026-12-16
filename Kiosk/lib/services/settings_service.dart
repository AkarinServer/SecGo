import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:kiosk/config/store_config.dart';
import 'package:kiosk/db/database_helper.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

class KioskScanMode {
  static const String usbHid = 'usb_hid';
  static const String camera = 'camera';
  static const String manualOnly = 'manual_only';

  static String normalize(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case camera:
        return camera;
      case manualOnly:
        return manualOnly;
      case usbHid:
      default:
        return usbHid;
    }
  }
}

class SettingsService {
  static const String _pinKey = 'admin_pin';
  static const String _deviceIdKey = 'device_id';
  static const String _paymentQrKey = 'payment_qr';
  static const String _paymentQrsKey = 'payment_qrs';
  static const String _pendingPaymentOrderIdKey = 'pending_payment_order_id';
  static const String _homeAppPackageKey = 'home_app_package';
  static const String _homeAppLabelKey = 'home_app_label';
  static const String _storeNameKey = 'store_name';
  static const String _kioskIdKey = 'kiosk_id';
  static const String _welcomeMessageKey = 'welcome_message';
  static const String _scanModeKey = 'scan_mode';
  static const String _voiceEnabledKey = 'voice_enabled';
  static const String _bagEnabledKey = 'bag_enabled';
  static const String _bagPriceKey = 'bag_price';
  static const String _idleTimeoutMinutesKey = 'idle_timeout_minutes';
  static const String _backgroundServerEnabledKey = 'background_server_enabled';

  static SharedPreferences? _prefs;
  static final ValueNotifier<int> configVersion = ValueNotifier<int>(0);

  Future<void> init() async {
    _prefs ??= await SharedPreferences.getInstance();
    await mirrorToDatabase();
  }

  SharedPreferences get _store {
    final p = _prefs;
    if (p == null) {
      throw StateError('SettingsService.init() must be awaited before use.');
    }
    return p;
  }

  void _notifyChanged() {
    configVersion.value++;
  }

  String? getPin() {
    return _store.getString(_pinKey);
  }

  Future<void> setPin(String pin) async {
    await _store.setString(_pinKey, pin);
    _notifyChanged();
  }

  bool hasPin() {
    return _store.containsKey(_pinKey);
  }

  String getStoreName() {
    final v = _store.getString(_storeNameKey)?.trim();
    return (v == null || v.isEmpty) ? StoreConfig.storeName : v;
  }

  Future<void> setStoreName(String name) async {
    final v = name.trim();
    if (v.isEmpty) {
      await _store.remove(_storeNameKey);
    } else {
      await _store.setString(_storeNameKey, v);
    }
    _notifyChanged();
    unawaited(mirrorToDatabase());
  }

  String getKioskId() {
    final v = _store.getString(_kioskIdKey)?.trim();
    if (v != null && v.isNotEmpty) return v;
    final devId = getDeviceId();
    if (devId != null && devId.length >= 4) {
      return devId.substring(0, 4).toUpperCase();
    }
    return '0001';
  }

  Future<void> setKioskId(String id) async {
    final v = id.trim();
    if (v.isEmpty) {
      await _store.remove(_kioskIdKey);
    } else {
      await _store.setString(_kioskIdKey, v);
    }
    _notifyChanged();
    unawaited(mirrorToDatabase());
  }

  String getWelcomeMessage() {
    final v = _store.getString(_welcomeMessageKey)?.trim();
    return (v == null || v.isEmpty) ? '自助结账 · 扫码或触屏开始' : v;
  }

  Future<void> setWelcomeMessage(String msg) async {
    final v = msg.trim();
    if (v.isEmpty) {
      await _store.remove(_welcomeMessageKey);
    } else {
      await _store.setString(_welcomeMessageKey, v);
    }
    _notifyChanged();
    unawaited(mirrorToDatabase());
  }

  String getScanMode() {
    return KioskScanMode.normalize(_store.getString(_scanModeKey));
  }

  Future<void> setScanMode(String mode) async {
    await _store.setString(_scanModeKey, KioskScanMode.normalize(mode));
    _notifyChanged();
    unawaited(mirrorToDatabase());
  }

  bool isVoiceEnabled() {
    return _store.getBool(_voiceEnabledKey) ?? true;
  }

  Future<void> setVoiceEnabled(bool enabled) async {
    await _store.setBool(_voiceEnabledKey, enabled);
    _notifyChanged();
    unawaited(mirrorToDatabase());
  }

  bool isBagEnabled() {
    return _store.getBool(_bagEnabledKey) ?? true;
  }

  Future<void> setBagEnabled(bool enabled) async {
    await _store.setBool(_bagEnabledKey, enabled);
    _notifyChanged();
    unawaited(mirrorToDatabase());
  }

  double getBagPrice() {
    final v = _store.getDouble(_bagPriceKey);
    if (v == null || v.isNaN || v < 0) return 0.50;
    return v;
  }

  Future<void> setBagPrice(double price) async {
    if (price.isNaN || price < 0) return;
    await _store.setDouble(_bagPriceKey, price);
    _notifyChanged();
    unawaited(mirrorToDatabase());
  }

  int getIdleTimeoutMinutes() {
    return (_store.getInt(_idleTimeoutMinutesKey) ?? 3).clamp(1, 60);
  }

  Future<void> setIdleTimeoutMinutes(int minutes) async {
    await _store.setInt(_idleTimeoutMinutesKey, minutes.clamp(1, 60));
    _notifyChanged();
    unawaited(mirrorToDatabase());
  }

  bool isBackgroundServerEnabled() {
    return _store.getBool(_backgroundServerEnabledKey) ?? true;
  }

  Future<void> setBackgroundServerEnabled(bool enabled) async {
    await _store.setBool(_backgroundServerEnabledKey, enabled);
    _notifyChanged();
  }

  String? getPaymentQr() {
    final qrs = getPaymentQrs();
    if (qrs.isEmpty) return _store.getString(_paymentQrKey);
    return qrs['alipay'] ?? qrs['wechat'] ?? qrs['default'] ?? qrs.values.first;
  }

  Future<void> setPaymentQr(String base64) async {
    await _store.setString(_paymentQrKey, base64);
    final current = getPaymentQrs();
    current['default'] = base64;
    await _store.setString(_paymentQrsKey, jsonEncode(current));
    _notifyChanged();
    unawaited(mirrorToDatabase());
  }

  Map<String, String> getPaymentQrs() {
    final raw = _store.getString(_paymentQrsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final result = <String, String>{};
          for (final entry in decoded.entries) {
            final k = entry.key?.toString();
            final val = entry.value?.toString();
            if (k == null || k.isEmpty) continue;
            if (val == null || val.isEmpty) continue;
            result[k] = val;
          }
          if (result.isNotEmpty) return result;
        }
      } catch (_) {}
    }
    final legacy = _store.getString(_paymentQrKey);
    if (legacy != null && legacy.isNotEmpty) {
      return {'default': legacy};
    }
    return {};
  }

  Future<void> setPaymentQrForProvider(String provider, String base64) async {
    final key = provider.trim().toLowerCase();
    if (key.isEmpty) return;
    final current = getPaymentQrs();
    current[key] = base64;
    await _store.setString(_paymentQrsKey, jsonEncode(current));
    _notifyChanged();
    unawaited(mirrorToDatabase());
  }

  String? getDeviceId() {
    return _store.getString(_deviceIdKey);
  }

  String? getPendingPaymentOrderId() {
    final v = _store.getString(_pendingPaymentOrderIdKey);
    if (v != null && v.isNotEmpty) return v;
    return null;
  }

  Future<void> setPendingPaymentOrderId(String? orderId) async {
    final id = orderId?.trim();
    if (id == null || id.isEmpty) {
      await _store.remove(_pendingPaymentOrderIdKey);
      return;
    }
    await _store.setString(_pendingPaymentOrderIdKey, id);
  }

  String? getHomeAppPackage() {
    final v = _store.getString(_homeAppPackageKey)?.trim();
    return (v == null || v.isEmpty) ? null : v;
  }

  Future<void> setHomeAppPackage(String? packageName) async {
    final v = packageName?.trim();
    if (v == null || v.isEmpty) {
      await _store.remove(_homeAppPackageKey);
      return;
    }
    await _store.setString(_homeAppPackageKey, v);
  }

  String? getHomeAppLabel() {
    final v = _store.getString(_homeAppLabelKey)?.trim();
    return (v == null || v.isEmpty) ? null : v;
  }

  Future<void> setHomeAppLabel(String? label) async {
    final v = label?.trim();
    if (v == null || v.isEmpty) {
      await _store.remove(_homeAppLabelKey);
      return;
    }
    await _store.setString(_homeAppLabelKey, v);
  }

  Future<void> clearHomeAppSelection() async {
    await _store.remove(_homeAppPackageKey);
    await _store.remove(_homeAppLabelKey);
  }

  Future<String> getOrCreateDeviceId() async {
    final existing = getDeviceId();
    if (existing != null && existing.isNotEmpty) {
      return existing;
    }
    final id = const Uuid().v4();
    await _store.setString(_deviceIdKey, id);
    return id;
  }

  Map<String, dynamic> exportStoreConfig() {
    return {
      'storeName': getStoreName(),
      'kioskId': getKioskId(),
      'welcomeMessage': getWelcomeMessage(),
      'scanMode': getScanMode(),
      'voiceEnabled': isVoiceEnabled(),
      'bagEnabled': isBagEnabled(),
      'bagPrice': getBagPrice(),
      'idleTimeoutMinutes': getIdleTimeoutMinutes(),
      'backgroundServerEnabled': isBackgroundServerEnabled(),
    };
  }

  Future<void> applyStoreConfig(Map<String, dynamic> config) async {
    if (config.containsKey('storeName')) {
      final v = config['storeName']?.toString().trim() ?? '';
      if (v.isEmpty) {
        await _store.remove(_storeNameKey);
      } else {
        await _store.setString(_storeNameKey, v);
      }
    }
    if (config.containsKey('kioskId')) {
      final v = config['kioskId']?.toString().trim() ?? '';
      if (v.isEmpty) {
        await _store.remove(_kioskIdKey);
      } else {
        await _store.setString(_kioskIdKey, v);
      }
    }
    if (config.containsKey('welcomeMessage')) {
      final v = config['welcomeMessage']?.toString().trim() ?? '';
      if (v.isEmpty) {
        await _store.remove(_welcomeMessageKey);
      } else {
        await _store.setString(_welcomeMessageKey, v);
      }
    }
    if (config.containsKey('scanMode')) {
      await _store.setString(_scanModeKey, KioskScanMode.normalize(config['scanMode']?.toString()));
    }
    if (config['voiceEnabled'] is bool) {
      await _store.setBool(_voiceEnabledKey, config['voiceEnabled'] as bool);
    }
    if (config['bagEnabled'] is bool) {
      await _store.setBool(_bagEnabledKey, config['bagEnabled'] as bool);
    }
    if (config['bagPrice'] is num) {
      final p = (config['bagPrice'] as num).toDouble();
      if (!p.isNaN && p >= 0) {
        await _store.setDouble(_bagPriceKey, p);
      }
    }
    if (config['idleTimeoutMinutes'] is num) {
      await _store.setInt(
        _idleTimeoutMinutesKey,
        (config['idleTimeoutMinutes'] as num).toInt().clamp(1, 60),
      );
    }
    if (config['backgroundServerEnabled'] is bool) {
      await _store.setBool(
        _backgroundServerEnabledKey,
        config['backgroundServerEnabled'] as bool,
      );
    }
    _notifyChanged();
    await mirrorToDatabase();
  }

  Future<void> mirrorToDatabase() async {
    if (_prefs == null) return;
    try {
      final entries = <String, String>{
        'store_config_json': jsonEncode(exportStoreConfig()),
      };
      final qrs = getPaymentQrs();
      if (qrs.isNotEmpty) {
        entries['payment_qrs_json'] = jsonEncode(qrs);
      }
      await DatabaseHelper.instance.saveAppMeta(entries);
    } catch (e) {
      debugPrint('SettingsService mirrorToDatabase skipped: $e');
    }
  }

  Future<void> restoreFromAppMeta(Map<String, String> meta) async {
    if (_prefs == null || meta.isEmpty) return;
    final qrRaw = meta['payment_qrs_json'];
    if (qrRaw != null && qrRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(qrRaw);
        if (decoded is Map && decoded.isNotEmpty) {
          await _store.setString(_paymentQrsKey, qrRaw);
        }
      } catch (_) {}
    }
    final cfgRaw = meta['store_config_json'];
    if (cfgRaw != null && cfgRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(cfgRaw);
        if (decoded is Map) {
          await applyStoreConfig(Map<String, dynamic>.from(decoded));
          return;
        }
      } catch (_) {}
    }
    _notifyChanged();
  }
}
