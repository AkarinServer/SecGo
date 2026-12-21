import 'dart:async';
import 'dart:convert';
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

@JS('localStorage.getItem')
external String? _localStorageGet(String key);

@JS('localStorage.removeItem')
external void _localStorageRemove(String key);

@JS('BroadcastChannel')
extension type _BroadcastChannel._(JSObject _) implements JSObject {
  external factory _BroadcastChannel(String name);
  external void addEventListener(String event, JSFunction handler);
  external void removeEventListener(String event, JSFunction handler);
  external void close();
}

extension type _MessageEvent._(JSObject _) implements JSObject {
  external String? get origin;
  external JSAny? get data;
}

extension type _StorageEvent._(JSObject _) implements JSObject {
  external String? get key;
  external String? get newValue;
}

bool get supportsWebOidcPopup => true;

String _randomNonce() {
  final rng = Random.secure();
  const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  return List.generate(24, (_) => chars[rng.nextInt(chars.length)]).join();
}

/// Opens Google or Microsoft OIDC authorization popup on Flutter Web (WASM & JS)
/// and resolves with the signed OIDC `id_token` delivered from `/auth_callback.html`
/// over postMessage + BroadcastChannel + localStorage (100% immune to COOP opener isolation).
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

  // Clear any stale result before launching popup
  try {
    _localStorageRemove('secgo_oidc_result');
  } catch (_) {}

  final completer = Completer<String?>();
  _BroadcastChannel? channel;
  Timer? pollTimer;
  late final JSFunction msgHandler;
  late final JSFunction bcHandler;
  late final JSFunction storageHandler;

  void cleanup() {
    pollTimer?.cancel();
    pollTimer = null;
    try {
      _removeWindowListener('message', msgHandler);
    } catch (_) {}
    try {
      _removeWindowListener('storage', storageHandler);
    } catch (_) {}
    try {
      channel?.removeEventListener('message', bcHandler);
      channel?.close();
    } catch (_) {}
    try {
      _localStorageRemove('secgo_oidc_result');
    } catch (_) {}
  }

  void handlePayloadString(String? rawJson) {
    if (rawJson == null || rawJson.isEmpty || completer.isCompleted) return;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map) return;
      if (decoded['type'] != 'secgo_oidc_callback') return;
      if (decoded['state'] != state) return;
      cleanup();
      final err = decoded['error']?.toString() ?? '';
      if (err.isNotEmpty) {
        completer.completeError(Exception('OIDC error: $err'));
        return;
      }
      completer.complete(decoded['idToken']?.toString());
    } catch (_) {}
  }

  msgHandler = ((_MessageEvent event) {
    if (event.origin != null && event.origin != _locationOrigin) return;
    final raw = event.data;
    if (raw != null && raw.isA<JSString>()) {
      handlePayloadString((raw as JSString).toDart);
    }
  }).toJS;

  bcHandler = ((_MessageEvent event) {
    final raw = event.data;
    if (raw != null && raw.isA<JSString>()) {
      handlePayloadString((raw as JSString).toDart);
    }
  }).toJS;

  storageHandler = ((_StorageEvent event) {
    if (event.key == 'secgo_oidc_result') {
      handlePayloadString(event.newValue);
    }
  }).toJS;

  _addWindowListener('message', msgHandler);
  _addWindowListener('storage', storageHandler);
  try {
    channel = _BroadcastChannel('secgo_oidc_auth');
    channel.addEventListener('message', bcHandler);
  } catch (_) {}

  // Lightweight localStorage poll safety net (handles browsers that suppress storage events)
  pollTimer = Timer.periodic(const Duration(milliseconds: 300), (_) {
    try {
      final stored = _localStorageGet('secgo_oidc_result');
      if (stored != null && stored.isNotEmpty) {
        handlePayloadString(stored);
      }
    } catch (_) {}
  });

  final popup = _windowOpen(
    authUri.toString(),
    'secgo_oidc_login',
    'width=520,height=680,menubar=no,toolbar=no,status=no',
  );
  if (popup == null) {
    cleanup();
    throw StateError('浏览器拦截了登录弹窗，请允许弹出窗口后重试');
  }

  return completer.future.timeout(
    const Duration(minutes: 3),
    onTimeout: () {
      cleanup();
      return null;
    },
  );
}
