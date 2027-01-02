import 'package:shared_preferences/shared_preferences.dart';

class SettingsService {
  static const String _keyApiUrl = 'api_url';
  static const String _keyApiAppCode = 'api_app_code';
  // Defaulting to AliCloud API for Universal
  static const String defaultUniversalApiUrl =
      'https://barcode100.market.alicloudapi.com/getBarcode?Code=';

  Future<String> getApiUrl() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_keyApiUrl)?.trim();
    if (saved == null || saved.isEmpty) {
      return defaultUniversalApiUrl;
    }
    return saved;
  }

  Future<void> setApiUrl(String url) async {
    final prefs = await SharedPreferences.getInstance();
    final cleaned = url.trim();
    if (cleaned.isEmpty) {
      await prefs.remove(_keyApiUrl);
    } else {
      await prefs.setString(_keyApiUrl, cleaned);
    }
  }

  Future<String> getApiAppCode() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keyApiAppCode)?.trim() ?? '';
  }

  Future<void> setApiAppCode(String appCode) async {
    final prefs = await SharedPreferences.getInstance();
    final cleaned = appCode.trim();
    if (cleaned.isEmpty) {
      await prefs.remove(_keyApiAppCode);
    } else {
      await prefs.setString(_keyApiAppCode, cleaned);
    }
  }
}
