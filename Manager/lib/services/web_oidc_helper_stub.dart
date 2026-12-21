/// Stub OIDC helper for unsupported platforms.
Future<String?> launchWebOidcPopup({
  required String provider,
  required String clientId,
  String tenantId = 'common',
  String baseUrl = 'https://secgo.akarin.moe',
}) async {
  return null;
}

bool get supportsWebOidcPopup => false;
