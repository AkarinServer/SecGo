import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:url_launcher/url_launcher.dart';

const String _kNativeCallbackScheme = 'secgomanager';

bool _googleSignInInitialized = false;
String? _googleInitializedServerClientId;

bool get supportsWebOidcPopup => true;

String _randomNonce([int length = 24]) {
  final rng = Random.secure();
  const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  return List.generate(length, (_) => chars[rng.nextInt(chars.length)]).join();
}

Uri _buildAuthUri({
  required String provider,
  required String clientId,
  required String tenantId,
  required String redirectUri,
  required String state,
  required String nonce,
}) {
  if (provider == 'google') {
    return Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
      'client_id': clientId,
      'redirect_uri': redirectUri,
      'response_type': 'id_token',
      'scope': 'openid email profile',
      'nonce': nonce,
      'state': state,
      'prompt': 'select_account',
    });
  }
  if (provider == 'microsoft') {
    final tenant = tenantId.trim().isEmpty ? 'common' : tenantId.trim();
    return Uri.https('login.microsoftonline.com', '/$tenant/oauth2/v2.0/authorize', {
      'client_id': clientId,
      'redirect_uri': redirectUri,
      'response_type': 'id_token',
      'response_mode': 'fragment',
      'scope': 'openid email profile',
      'nonce': nonce,
      'state': state,
      'prompt': 'select_account',
    });
  }
  throw ArgumentError('Unsupported OIDC provider: $provider');
}

String? _extractIdTokenFromCallbackUri(Uri uri, String expectedState) {
  final params = <String, String>{...uri.queryParameters};
  if (uri.fragment.isNotEmpty) {
    try {
      params.addAll(Uri.splitQueryString(uri.fragment));
    } catch (_) {}
  }
  final returnedState = params['state'] ?? '';
  if (returnedState != expectedState) {
    throw StateError('OIDC state mismatch');
  }
  final err = params['error'] ?? params['error_description'] ?? '';
  if (err.isNotEmpty) {
    throw Exception('OIDC error: $err');
  }
  final idToken = params['id_token']?.trim() ?? '';
  return idToken.isEmpty ? null : idToken;
}

Future<({bool handled, String? idToken})> _tryNativeGoogleSignIn(String serverClientId) async {
  try {
    if (!_googleSignInInitialized) {
      await GoogleSignIn.instance.initialize(serverClientId: serverClientId);
      _googleSignInInitialized = true;
      _googleInitializedServerClientId = serverClientId;
    } else if (_googleInitializedServerClientId != serverClientId) {
      debugPrint('GoogleSignIn already initialized with another clientId; falling back to web auth');
      return (handled: false, idToken: null);
    }

    if (!GoogleSignIn.instance.supportsAuthenticate()) {
      return (handled: false, idToken: null);
    }

    final account = await GoogleSignIn.instance.authenticate(
      scopeHint: const ['openid', 'email', 'profile'],
    );
    final idToken = account.authentication.idToken?.trim();
    if (idToken != null && idToken.isNotEmpty) {
      return (handled: true, idToken: idToken);
    }
    return (handled: false, idToken: null);
  } on GoogleSignInException catch (e) {
    if (e.code == GoogleSignInExceptionCode.canceled ||
        e.code == GoogleSignInExceptionCode.interrupted) {
      return (handled: true, idToken: null);
    }
    debugPrint('Native GoogleSignIn unavailable (${e.code}): ${e.description}; falling back');
    return (handled: false, idToken: null);
  } on UnsupportedError {
    return (handled: false, idToken: null);
  } on MissingPluginException {
    return (handled: false, idToken: null);
  } catch (e) {
    debugPrint('Native GoogleSignIn fallback triggered: $e');
    return (handled: false, idToken: null);
  }
}

Future<String?> _authenticateViaNativeWebAuth({
  required String provider,
  required String clientId,
  required String tenantId,
  required String cleanBaseUrl,
  required bool useWebview,
}) async {
  final csrf = _randomNonce(24);
  final nonce = _randomNonce(24);
  final state = 'native_scheme:$_kNativeCallbackScheme:$csrf';
  final redirectUri = '$cleanBaseUrl/auth_callback.html';
  final authUri = _buildAuthUri(
    provider: provider,
    clientId: clientId,
    tenantId: tenantId,
    redirectUri: redirectUri,
    state: state,
    nonce: nonce,
  );

  try {
    final resultUrl = await FlutterWebAuth2.authenticate(
      url: authUri.toString(),
      callbackUrlScheme: _kNativeCallbackScheme,
      options: FlutterWebAuth2Options(
        useWebview: useWebview,
        preferEphemeral: false,
        windowName: 'SecGo 登录',
      ),
    );
    return _extractIdTokenFromCallbackUri(Uri.parse(resultUrl), state);
  } on PlatformException catch (e) {
    if (e.code == 'CANCELED') return null;
    rethrow;
  }
}

Future<String?> _authenticateViaBrowserLoopback({
  required String provider,
  required String clientId,
  required String tenantId,
  required String cleanBaseUrl,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final csrf = _randomNonce(24);
  final nonce = _randomNonce(24);
  final state = 'native_loopback:${server.port}:$csrf';
  final redirectUri = '$cleanBaseUrl/auth_callback.html';
  final authUri = _buildAuthUri(
    provider: provider,
    clientId: clientId,
    tenantId: tenantId,
    redirectUri: redirectUri,
    state: state,
    nonce: nonce,
  );

  final completer = Completer<String?>();
  late final StreamSubscription<HttpRequest> sub;

  Future<void> closeServer() async {
    try {
      await sub.cancel();
    } catch (_) {}
    try {
      await server.close(force: true);
    } catch (_) {}
  }

  sub = server.listen((HttpRequest req) async {
    if (req.uri.path != '/callback') {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    String? idToken;
    String? errorMsg;
    try {
      idToken = _extractIdTokenFromCallbackUri(req.uri, state);
    } catch (e) {
      errorMsg = e.toString();
    }

    final ok = errorMsg == null && idToken != null && idToken.isNotEmpty;
    final statusTitle = ok ? '登录成功，正在返回 SecGo Manager...' : '登录失败：${errorMsg ?? "未收到令牌"}';
    final html = '''<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8">
  <title>SecGo 登录完成</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; text-align: center; margin-top: 64px; color: #1e293b; }
    .card { display: inline-block; padding: 28px 36px; border-radius: 14px; background: #f8fafc; box-shadow: 0 4px 20px rgba(0,0,0,0.08); }
    p { margin: 8px 0; }
    .hint { color: #64748b; font-size: 13px; }
  </style>
</head>
<body>
  <div class="card">
    <h2>${ok ? '✅ 登录成功' : '❌ 登录未完成'}</h2>
    <p>${const HtmlEscape().convert(statusTitle)}</p>
    <p class="hint">此标签页将自动关闭；如未自动关闭可安全手动关闭并返回应用。</p>
  </div>
  <script>
    setTimeout(function () {
      try { window.open('', '_self'); window.close(); } catch (e) {}
    }, 180);
  </script>
</body>
</html>''';

    req.response.statusCode = HttpStatus.ok;
    req.response.headers.contentType = ContentType.html;
    req.response.write(html);
    await req.response.close();

    if (!completer.isCompleted) {
      if (errorMsg != null) {
        completer.completeError(Exception(errorMsg));
      } else {
        completer.complete(idToken);
      }
    }
    unawaited(closeServer());
  });

  final launched = await launchUrl(authUri, mode: LaunchMode.externalApplication);
  if (!launched) {
    await closeServer();
    throw StateError('无法打开系统浏览器进行登录');
  }

  try {
    return await completer.future.timeout(
      const Duration(minutes: 3),
      onTimeout: () => null,
    );
  } finally {
    await closeServer();
  }
}

/// Cross-platform native OIDC authentication helper:
/// - Android / iOS: native `google_sign_in` (Credential Manager / Google SDK) for Google,
///   with native Chrome Custom Tabs / ASWebAuthenticationSession (`flutter_web_auth_2`)
///   for Microsoft and fallback.
/// - Windows: native WebView2 auth sheet (`flutter_web_auth_2`), with browser loopback fallback.
/// - macOS / Linux: system browser redirect via CloudServer `/auth_callback.html` ->
///   local loopback callback that automatically closes the browser tab.
Future<String?> launchWebOidcPopup({
  required String provider,
  required String clientId,
  String tenantId = 'common',
  String baseUrl = 'https://secgo.akarin.moe',
}) async {
  final cleanClientId = clientId.trim();
  if (cleanClientId.isEmpty) {
    throw StateError('Missing OIDC clientId for $provider');
  }
  final cleanBase = (baseUrl.trim().isEmpty ? 'https://secgo.akarin.moe' : baseUrl.trim())
      .replaceAll(RegExp(r'/+$'), '');

  if (Platform.isAndroid || Platform.isIOS) {
    if (provider == 'google') {
      final nativeRes = await _tryNativeGoogleSignIn(cleanClientId);
      if (nativeRes.handled) {
        return nativeRes.idToken;
      }
    }
    return _authenticateViaNativeWebAuth(
      provider: provider,
      clientId: cleanClientId,
      tenantId: tenantId,
      cleanBaseUrl: cleanBase,
      useWebview: false,
    );
  }

  if (Platform.isWindows) {
    try {
      return await _authenticateViaNativeWebAuth(
        provider: provider,
        clientId: cleanClientId,
        tenantId: tenantId,
        cleanBaseUrl: cleanBase,
        useWebview: true,
      );
    } catch (e) {
      debugPrint('Windows WebView2 auth fallback to browser loopback: $e');
      return _authenticateViaBrowserLoopback(
        provider: provider,
        clientId: cleanClientId,
        tenantId: tenantId,
        cleanBaseUrl: cleanBase,
      );
    }
  }

  // macOS & Linux: open system browser, relay via auth_callback.html to 127.0.0.1 loopback, auto-close tab.
  return _authenticateViaBrowserLoopback(
    provider: provider,
    clientId: cleanClientId,
    tenantId: tenantId,
    cleanBaseUrl: cleanBase,
  );
}
