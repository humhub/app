import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:humhub/util/oauth/oauth_session.dart';
import 'package:loggy/loggy.dart';

/// Connects a WebView to the app's OAuth sign-in: whenever the WebView ends up on
/// the login page of a 1.20+ instance, it signs in through the system browser if
/// needed and hands the session over to the WebView. Older instances keep the
/// regular login form.
class OAuthWebViewHandoff {
  /// A handoff that lands on the login page again within this time failed
  /// (e.g. cookies blocked), so the login form is shown instead of looping.
  static const _loopWindow = Duration(seconds: 15);

  final String baseUrl;
  bool _busy = false;
  bool _declined = false;
  DateTime? _lastHandoff;

  OAuthWebViewHandoff({required this.baseUrl});

  OAuthSession get session => OAuthSession.of(baseUrl);

  static bool isLoginPage(Uri? url) =>
      url != null && url.path.contains('/user/auth/login');

  static bool isLogoutPage(Uri? url) =>
      url != null &&
      (url.path.contains('/user/auth/logout') ||
          url.queryParameters['r'] == 'user/auth/logout');

  /// Returns true when it took over the navigation, so the caller shouldn't
  /// touch the login form.
  Future<bool> onLoginPage(
      InAppWebViewController controller, Map<String, String> headers) async {
    if (_busy || _declined) return false;
    final last = _lastHandoff;
    if (last != null && DateTime.now().difference(last) < _loopWindow) {
      logWarning(
          'OAuth handoff led back to the login page, showing the login form');
      return false;
    }
    _busy = true;
    try {
      if (!await session.isSupported) return false;
      if (!await session.hasSignIn && !await _signIn()) return false;

      var result = await session.webSession();
      if (result.status == WebSessionStatus.signedOut) {
        if (!await _signIn()) return false;
        result = await session.webSession();
      }

      switch (result.status) {
        case WebSessionStatus.ok:
          _lastHandoff = DateTime.now();
          await controller.loadUrl(
              urlRequest: URLRequest(
                  url: WebUri(result.url!),
                  headers: {...headers, ...result.headers}));
          return true;
        case WebSessionStatus.gate:
          logInfo('OAuth gate, opening ${result.url}');
          await controller.loadUrl(
              urlRequest:
                  URLRequest(url: WebUri(result.url!), headers: headers));
          return true;
        case WebSessionStatus.signedOut:
        case WebSessionStatus.unavailable:
          return false;
      }
    } catch (e) {
      logError('OAuth handoff failed: $e');
      return false;
    } finally {
      _busy = false;
    }
  }

  /// A logout in the WebView also ends the app sign-in on the server. Drop the
  /// local tokens and don't reopen the browser on the login page that follows.
  Future<void> onLogout() async {
    _declined = true;
    await session.signOut();
  }

  Future<bool> _signIn() async {
    final ok = await session.signIn();
    // Cancelled or denied: leave the user on the login form for this WebView.
    if (!ok) _declined = true;
    return ok;
  }

  /// App sign-out: revoke the refresh token and drop the instance's cookies.
  static Future<void> signOut(String baseUrl) async {
    await OAuthSession.of(baseUrl).signOut();
    await CookieManager.instance().deleteCookies(url: WebUri(baseUrl));
  }
}
