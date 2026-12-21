/// Stub OIDC popup helper for non-web platforms.
Future<String?> launchWebOidcPopup({
  required String provider,
  required String clientId,
  String tenantId = 'common',
}) async {
  return null;
}

bool get supportsWebOidcPopup => false;
