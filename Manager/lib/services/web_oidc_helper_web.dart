import 'dart:async';
import 'dart:js_interop';
import 'dart:math';

@JS('window.open')
external JSObject? _windowOpen(String url, String target, String features);

@JS('window.location.origin')
external String get _locationOrigin;

@JS('window.addEventListener')
external void _addWindowListener(String event, JSFunction handler);

@JS('window.removeEventListener')
external void _removeWindowListener(String event, JSFunction handler);

extension type _MessageEvent._(JSObject _) implements JSObject {
  external String get origin;
  external JSAny? get data;
}

extension type _OidcResultPayload._(JSObject _) implements JSObject {
  external String? get type;
  external String? get idToken;
  external String? get state;
  external String? get error;
}

bool get supportsWebOidcPopup => true;

String _randomNonce() {
  final rng = Random.secure();
  const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  return List.generate(24, (_) => chars[rng.nextInt(chars.length)]).join();
}

/// Opens Google or Microsoft OIDC authorization popup on Flutter Web (WASM & JS)
/// and resolves with the signed OIDC `id_token` posted back by `/auth_callback.html`.
Future<String?> launchWebOidcPopup({
  required String provider,
  required String clientId,
  String tenantId = 'common',
}) async {
  final cleanClientId = clientId.trim();
  if (cleanClientId.isEmpty) {
    throw StateError('Missing OIDC clientId for $provider');
  }

  final state = _randomNonce();
  final nonce = _randomNonce();
  final redirectUri = '$_locationOrigin/auth_callback.html';

  final Uri authUri;
  if (provider == 'google') {
    authUri = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
      'client_id': cleanClientId,
      'redirect_uri': redirectUri,
      'response_type': 'id_token',
      'scope': 'openid email profile',
      'nonce': nonce,
      'state': state,
      'prompt': 'select_account',
    });
  } else if (provider == 'microsoft') {
    final tenant = tenantId.trim().isEmpty ? 'common' : tenantId.trim();
    authUri = Uri.https('login.microsoftonline.com', '/$tenant/oauth2/v2.0/authorize', {
      'client_id': cleanClientId,
      'redirect_uri': redirectUri,
      'response_type': 'id_token',
      'response_mode': 'fragment',
      'scope': 'openid email profile',
      'nonce': nonce,
      'state': state,
      'prompt': 'select_account',
    });
  } else {
    throw ArgumentError('Unsupported OIDC provider: $provider');
  }

  final completer = Completer<String?>();
  late final JSFunction jsHandler;

  void cleanup() {
    _removeWindowListener('message', jsHandler);
  }

  jsHandler = ((_MessageEvent event) {
    if (event.origin != _locationOrigin) return;
    final raw = event.data;
    if (raw == null || !raw.isA<JSObject>()) return;
    final payload = raw as _OidcResultPayload;
    if (payload.type != 'secgo_oidc_callback') return;
    if (payload.state != state) return;
    cleanup();
    if (completer.isCompleted) return;
    final err = payload.error;
    if (err != null && err.isNotEmpty) {
      completer.completeError(Exception('OIDC error: $err'));
      return;
    }
    completer.complete(payload.idToken);
  }).toJS;

  _addWindowListener('message', jsHandler);

  final popup = _windowOpen(
    authUri.toString(),
    'secgo_oidc_login',
    'width=520,height=680,menubar=no,toolbar=no,status=no',
  );
  if (popup == null) {
    cleanup();
    throw StateError('Browser blocked login popup; please allow popups for this site.');
  }

  return completer.future.timeout(
    const Duration(minutes: 3),
    onTimeout: () {
      cleanup();
      return null;
    },
  );
}
