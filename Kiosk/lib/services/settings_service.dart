import 'package:hive_flutter/hive_flutter.dart';
import 'package:uuid/uuid.dart';

class SettingsService {
  static const String _boxName = 'settings';
  static const String _pinKey = 'admin_pin';
  static const String _deviceIdKey = 'device_id';
  static const String _paymentQrKey = 'payment_qr';
  static const String _paymentQrsKey = 'payment_qrs';
  static const String _pendingPaymentOrderIdKey = 'pending_payment_order_id';
  static const String _homeAppPackageKey = 'home_app_package';
  static const String _homeAppLabelKey = 'home_app_label';
  static const String _paymentDiscountFoldsKey = 'payment_discount_folds';
  static const String _cameraBarcodeRecognitionEnabledKey =
      'camera_barcode_recognition_enabled';
  static const String _faceWakeupEnabledKey = 'face_wakeup_enabled';

  Future<void> init() async {
    await Hive.openBox(_boxName);
  }

  Box get _box => Hive.box(_boxName);

  String? getPin() {
    return _box.get(_pinKey);
  }

  Future<void> setPin(String pin) async {
    await _box.put(_pinKey, pin);
  }

  bool hasPin() {
    return _box.containsKey(_pinKey);
  }

  String? getPaymentQr() {
    final qrs = getPaymentQrs();
    if (qrs.isEmpty) return _box.get(_paymentQrKey);
    return qrs['alipay'] ?? qrs['wechat'] ?? qrs['default'] ?? qrs.values.first;
  }

  Future<void> setPaymentQr(String base64) async {
    await _box.put(_paymentQrKey, base64);
    final current = getPaymentQrs();
    current['default'] = base64;
    await _box.put(_paymentQrsKey, current);
  }

  Map<String, String> getPaymentQrs() {
    final v = _box.get(_paymentQrsKey);
    if (v is Map) {
      final result = <String, String>{};
      for (final entry in v.entries) {
        final k = entry.key?.toString();
        final val = entry.value?.toString();
        if (k == null || k.isEmpty) continue;
        if (val == null || val.isEmpty) continue;
        result[k] = val;
      }
      if (result.isNotEmpty) return result;
    }
    final legacy = _box.get(_paymentQrKey);
    if (legacy is String && legacy.isNotEmpty) {
      return {'default': legacy};
    }
    return {};
  }

  Future<void> setPaymentQrForProvider(String provider, String base64) async {
    final key = provider.trim().toLowerCase();
    if (key.isEmpty) return;
    final current = getPaymentQrs();
    current[key] = base64;
    await _box.put(_paymentQrsKey, current);
  }

  Map<String, double> getPaymentDiscountFolds() {
    final v = _box.get(_paymentDiscountFoldsKey);
    if (v is! Map) return {};
    final result = <String, double>{};
    for (final entry in v.entries) {
      final key = entry.key?.toString().trim().toLowerCase();
      if (key == null || key.isEmpty) continue;
      final raw = entry.value;
      double? fold;
      if (raw is num) {
        fold = raw.toDouble();
      } else if (raw is String) {
        fold = double.tryParse(raw.trim());
      }
      if (fold == null || !fold.isFinite || fold <= 0 || fold > 10) continue;
      result[key] = fold;
    }
    return result;
  }

  double getPaymentDiscountFold(String provider) {
    final key = provider.trim().toLowerCase();
    if (key.isEmpty) return 10.0;
    return getPaymentDiscountFolds()[key] ?? 10.0;
  }

  Future<void> setPaymentDiscountFold(String provider, double fold) async {
    final key = provider.trim().toLowerCase();
    if (key.isEmpty) return;
    if (!fold.isFinite || fold <= 0 || fold > 10) return;
    final current = getPaymentDiscountFolds();
    current[key] = fold;
    await _box.put(_paymentDiscountFoldsKey, current);
  }

  bool getCameraBarcodeRecognitionEnabled() {
    final stored = _box.get(_cameraBarcodeRecognitionEnabledKey);
    if (stored is bool) return stored;

    // Keep upgraded installs behavior unchanged (camera recognition on),
    // while fresh installs default to off.
    return _box.isEmpty ? false : true;
  }

  Future<void> setCameraBarcodeRecognitionEnabled(bool enabled) async {
    await _box.put(_cameraBarcodeRecognitionEnabledKey, enabled);
  }

  bool getFaceWakeupEnabled() {
    final stored = _box.get(_faceWakeupEnabledKey);
    if (stored is bool) return stored;
    return true;
  }

  Future<void> setFaceWakeupEnabled(bool enabled) async {
    await _box.put(_faceWakeupEnabledKey, enabled);
  }

  String? getDeviceId() {
    return _box.get(_deviceIdKey);
  }

  String? getPendingPaymentOrderId() {
    final v = _box.get(_pendingPaymentOrderIdKey);
    if (v is String && v.isNotEmpty) return v;
    return null;
  }

  Future<void> setPendingPaymentOrderId(String? orderId) async {
    final id = orderId?.trim();
    if (id == null || id.isEmpty) {
      await _box.delete(_pendingPaymentOrderIdKey);
      return;
    }
    await _box.put(_pendingPaymentOrderIdKey, id);
  }

  String? getHomeAppPackage() {
    final v = _box.get(_homeAppPackageKey);
    if (v is String) {
      final s = v.trim();
      return s.isEmpty ? null : s;
    }
    return null;
  }

  Future<void> setHomeAppPackage(String? packageName) async {
    final v = packageName?.trim();
    if (v == null || v.isEmpty) {
      await _box.delete(_homeAppPackageKey);
      return;
    }
    await _box.put(_homeAppPackageKey, v);
  }

  String? getHomeAppLabel() {
    final v = _box.get(_homeAppLabelKey);
    if (v is String) {
      final s = v.trim();
      return s.isEmpty ? null : s;
    }
    return null;
  }

  Future<void> setHomeAppLabel(String? label) async {
    final v = label?.trim();
    if (v == null || v.isEmpty) {
      await _box.delete(_homeAppLabelKey);
      return;
    }
    await _box.put(_homeAppLabelKey, v);
  }

  Future<void> clearHomeAppSelection() async {
    await _box.delete(_homeAppPackageKey);
    await _box.delete(_homeAppLabelKey);
  }

  Future<String> getOrCreateDeviceId() async {
    final existing = getDeviceId();
    if (existing != null && existing.isNotEmpty) {
      return existing;
    }
    final id = const Uuid().v4();
    await _box.put(_deviceIdKey, id);
    return id;
  }
}
