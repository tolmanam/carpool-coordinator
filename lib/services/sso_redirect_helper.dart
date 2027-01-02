/// Platform-neutral helper for building Matrix SSO redirect URLs and
/// extracting the returned `loginToken` query parameter.
///
/// Supports Android App Links, Web query parameters, and future Apple
/// Universal Links without importing `dart:io`.
abstract class SsoRedirectHelper {
  String buildRedirectUrl();

  String? extractLoginToken(Uri callbackUri);
}

/// Default [SsoRedirectHelper] for URI-based SSO callbacks (Web origin URL,
/// Android App Link, or Apple Universal Link).
class UriSsoRedirectHelper implements SsoRedirectHelper {
  final Uri baseRedirectUri;

  const UriSsoRedirectHelper(this.baseRedirectUri);

  @override
  String buildRedirectUrl() => baseRedirectUri.toString();

  @override
  String? extractLoginToken(Uri callbackUri) {
    final token = callbackUri.queryParameters['loginToken']?.trim();
    if (token == null || token.isEmpty) return null;
    return token;
  }
}
