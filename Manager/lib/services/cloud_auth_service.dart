import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class CloudSession {
  final String baseUrl;
  final String storeId;
  final String token;
  final String subject;
  final String role;
  final String device;
  final int expiresAtMs;

  const CloudSession({
    required this.baseUrl,
    required this.storeId,
    required this.token,
    required this.subject,
    required this.role,
    required this.device,
    required this.expiresAtMs,
  });

  bool get isExpired =>
      expiresAtMs > 0 && DateTime.now().millisecondsSinceEpoch >= expiresAtMs;

  CloudSession copyWith({String? storeId}) {
    return CloudSession(
      baseUrl: baseUrl,
      storeId: storeId ?? this.storeId,
      token: token,
      subject: subject,
      role: role,
      device: device,
      expiresAtMs: expiresAtMs,
    );
  }
}

class CloudOidcClientConfig {
  final String googleClientId;
  final String microsoftClientId;
  final String microsoftTenantId;

  const CloudOidcClientConfig({
    this.googleClientId = '',
    this.microsoftClientId = '',
    this.microsoftTenantId = 'common',
  });
}

/// Manages Cloudflare CloudServer admin OIDC authentication, persistent session,
/// and active multi-store selection across Flutter Web (WASM/JS) and Native apps.
class CloudAuthService extends ChangeNotifier {
  CloudAuthService._();

  static final CloudAuthService instance = CloudAuthService._();

  static const String builtInBaseUrl = 'https://secgo.akarin.moe';
  static const String builtInGoogleClientId =
      '210125550439-vk8915j2gkintlhj75vscth5bdv55l9a.apps.googleusercontent.com';
  static const String builtInMicrosoftClientId = '8feed48a-822a-4308-981c-7909d032de83';
  static const String builtInMicrosoftTenantId = 'common';

  static const String _keyBaseUrl = 'secgo_cloud_base_url';
  static const String _keyStoreId = 'secgo_cloud_store_id';
  static const String _keyToken = 'secgo_cloud_token';
  static const String _keySubject = 'secgo_cloud_subject';
  static const String _keyRole = 'secgo_cloud_role';
  static const String _keyDevice = 'secgo_cloud_device';
  static const String _keyExpires = 'secgo_cloud_expires';
  static const String _keyGoogleClientId = 'secgo_cloud_google_client_id';
  static const String _keyMsClientId = 'secgo_cloud_ms_client_id';
  static const String _keyMsTenantId = 'secgo_cloud_ms_tenant_id';

  CloudSession? _session;
  String _baseUrl = builtInBaseUrl;
  String _storeId = 'default';
  CloudOidcClientConfig _oidcConfig = const CloudOidcClientConfig(
    googleClientId: builtInGoogleClientId,
    microsoftClientId: builtInMicrosoftClientId,
    microsoftTenantId: builtInMicrosoftTenantId,
  );
  bool _initialized = false;

  CloudSession? get session => (_session != null && !_session!.isExpired) ? _session : null;
  bool get isSignedIn => session != null;
  String get baseUrl => _baseUrl;
  String get storeId => _storeId;
  CloudOidcClientConfig get oidcConfig => _oidcConfig;

  static String _nonEmpty(String? primary, String fallback, String builtIn) {
    final p = primary?.trim() ?? '';
    if (p.isNotEmpty) return p;
    final f = fallback.trim();
    if (f.isNotEmpty) return f;
    return builtIn;
  }

  Future<void> init({
    String defaultBaseUrl = '',
    String defaultGoogleClientId = '',
    String defaultMicrosoftClientId = '',
    String defaultMicrosoftTenantId = 'common',
  }) async {
    if (_initialized) return;
    final prefs = await SharedPreferences.getInstance();
    final webOrigin = (kIsWeb && (Uri.base.scheme == 'https' || Uri.base.scheme == 'http'))
        ? Uri.base.origin
        : '';
    _baseUrl = _nonEmpty(
      prefs.getString(_keyBaseUrl),
      defaultBaseUrl.isNotEmpty ? defaultBaseUrl : webOrigin,
      builtInBaseUrl,
    ).replaceAll(RegExp(r'/+$'), '');
    _storeId = _nonEmpty(prefs.getString(_keyStoreId), 'default', 'default');

    _oidcConfig = CloudOidcClientConfig(
      googleClientId: _nonEmpty(
        prefs.getString(_keyGoogleClientId),
        defaultGoogleClientId,
        builtInGoogleClientId,
      ),
      microsoftClientId: _nonEmpty(
        prefs.getString(_keyMsClientId),
        defaultMicrosoftClientId,
        builtInMicrosoftClientId,
      ),
      microsoftTenantId: _nonEmpty(
        prefs.getString(_keyMsTenantId),
        defaultMicrosoftTenantId,
        builtInMicrosoftTenantId,
      ),
    );

    final token = (prefs.getString(_keyToken) ?? '').trim();
    final subject = (prefs.getString(_keySubject) ?? '').trim();
    final role = (prefs.getString(_keyRole) ?? 'admin').trim();
    final device = (prefs.getString(_keyDevice) ?? '').trim();
    final expires = prefs.getInt(_keyExpires) ?? 0;

    if (token.isNotEmpty && _baseUrl.isNotEmpty) {
      final candidate = CloudSession(
        baseUrl: _baseUrl,
        storeId: _storeId,
        token: token,
        subject: subject,
        role: role,
        device: device,
        expiresAtMs: expires,
      );
      if (!candidate.isExpired) {
        _session = candidate;
      }
    }
    _initialized = true;
    notifyListeners();
  }

  Future<void> saveServerConfig({
    required String baseUrl,
    required String storeId,
    String? googleClientId,
    String? microsoftClientId,
    String? microsoftTenantId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    _baseUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    _storeId = storeId.trim().isEmpty ? 'default' : storeId.trim();
    await prefs.setString(_keyBaseUrl, _baseUrl);
    await prefs.setString(_keyStoreId, _storeId);

    if (googleClientId != null || microsoftClientId != null || microsoftTenantId != null) {
      _oidcConfig = CloudOidcClientConfig(
        googleClientId: (googleClientId ?? _oidcConfig.googleClientId).trim(),
        microsoftClientId: (microsoftClientId ?? _oidcConfig.microsoftClientId).trim(),
        microsoftTenantId: (microsoftTenantId ?? _oidcConfig.microsoftTenantId).trim().isEmpty
            ? 'common'
            : (microsoftTenantId ?? _oidcConfig.microsoftTenantId).trim(),
      );
      await prefs.setString(_keyGoogleClientId, _oidcConfig.googleClientId);
      await prefs.setString(_keyMsClientId, _oidcConfig.microsoftClientId);
      await prefs.setString(_keyMsTenantId, _oidcConfig.microsoftTenantId);
    }

    if (_session != null) {
      _session = CloudSession(
        baseUrl: _baseUrl,
        storeId: _storeId,
        token: _session!.token,
        subject: _session!.subject,
        role: _session!.role,
        device: _session!.device,
        expiresAtMs: _session!.expiresAtMs,
      );
    }
    notifyListeners();
  }

  Future<void> switchStore(String storeId) async {
    final clean = storeId.trim().isEmpty ? 'default' : storeId.trim();
    if (_storeId == clean) return;
    _storeId = clean;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyStoreId, clean);
    if (_session != null) {
      _session = _session!.copyWith(storeId: clean);
    }
    notifyListeners();
  }

  /// Exchanges a Google or Microsoft OIDC ID Token at `POST /api/session`.
  Future<({bool ok, String? error})> signInWithOidcToken({
    required String baseUrl,
    required String storeId,
    required String provider,
    required String idToken,
    String label = 'SecGo Manager',
    http.Client? client,
  }) async {
    final cleanBase = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final cleanStore = storeId.trim().isEmpty ? 'default' : storeId.trim();
    if (!cleanBase.startsWith('http://') && !cleanBase.startsWith('https://')) {
      return (ok: false, error: 'Invalid CloudServer URL');
    }

    final httpClient = client ?? http.Client();
    try {
      final resp = await httpClient
          .post(
            Uri.parse('$cleanBase/api/session'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'provider': provider.trim().toLowerCase(),
              'idToken': idToken.trim(),
              'label': label,
            }),
          )
          .timeout(const Duration(seconds: 15));

      final body = resp.body.isNotEmpty ? jsonDecode(resp.body) : null;
      if (resp.statusCode != 200 || body is! Map) {
        final err = body is Map ? body['error']?.toString() : null;
        return (ok: false, error: err ?? 'HTTP ${resp.statusCode}');
      }

      final token = body['token']?.toString() ?? '';
      if (token.isEmpty) {
        return (ok: false, error: 'Missing session token in response');
      }

      await _persistSession(
        CloudSession(
          baseUrl: cleanBase,
          storeId: cleanStore,
          token: token,
          subject: body['subject']?.toString() ?? '',
          role: body['role']?.toString() ?? 'admin',
          device: body['device']?.toString() ?? '',
          expiresAtMs: (body['expires'] as num?)?.toInt() ?? 0,
        ),
      );
      return (ok: true, error: null);
    } catch (e) {
      return (ok: false, error: e.toString());
    } finally {
      if (client == null) httpClient.close();
    }
  }

  /// Direct session token entry (useful for CLI/testing or migrating an existing session).
  Future<void> setDirectSession({
    required String baseUrl,
    required String storeId,
    required String token,
    String subject = 'admin',
    String role = 'admin',
  }) async {
    final cleanBase = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final cleanStore = storeId.trim().isEmpty ? 'default' : storeId.trim();
    await _persistSession(
      CloudSession(
        baseUrl: cleanBase,
        storeId: cleanStore,
        token: token.trim(),
        subject: subject,
        role: role,
        device: 'direct',
        expiresAtMs: DateTime.now().add(const Duration(days: 30)).millisecondsSinceEpoch,
      ),
    );
  }

  Future<void> _persistSession(CloudSession s) async {
    final prefs = await SharedPreferences.getInstance();
    _baseUrl = s.baseUrl;
    _storeId = s.storeId;
    _session = s;
    await prefs.setString(_keyBaseUrl, s.baseUrl);
    await prefs.setString(_keyStoreId, s.storeId);
    await prefs.setString(_keyToken, s.token);
    await prefs.setString(_keySubject, s.subject);
    await prefs.setString(_keyRole, s.role);
    await prefs.setString(_keyDevice, s.device);
    await prefs.setInt(_keyExpires, s.expiresAtMs);
    notifyListeners();
  }

  Future<void> signOut() async {
    final prefs = await SharedPreferences.getInstance();
    _session = null;
    await prefs.remove(_keyToken);
    await prefs.remove(_keySubject);
    await prefs.remove(_keyRole);
    await prefs.remove(_keyDevice);
    await prefs.remove(_keyExpires);
    notifyListeners();
  }
}
