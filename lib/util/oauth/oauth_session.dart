import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:humhub/models/global_package_info.dart';
import 'package:humhub/util/oauth/oauth_metadata.dart';
import 'package:humhub/util/oauth/oauth_token_store.dart';
import 'package:humhub/util/oauth/oauth_user_agent.dart';
import 'package:humhub/util/oauth/pkce.dart';
import 'package:loggy/loggy.dart';

/// Opens [url] in the system browser (ASWebAuthenticationSession / Custom Tab)
/// and completes with the callback URL. Throws [OAuthCancelled] if the user closes it.
typedef OAuthBrowser = Future<String> Function(
    String url, String callbackScheme);

class OAuthCancelled implements Exception {
  const OAuthCancelled();
}

enum WebSessionStatus { ok, gate, signedOut, unavailable }

class WebSessionResult {
  final WebSessionStatus status;

  /// For [WebSessionStatus.ok] the one-time handoff URL, for [WebSessionStatus.gate]
  /// the page the user has to complete first (e.g. a forced password change).
  final String? url;

  /// Must be sent with the first request of [url], otherwise HumHub rejects the code.
  final Map<String, String> headers;

  const WebSessionResult(this.status, {this.url, this.headers = const {}});
}

/// OAuth sign-in of the app against one HumHub instance (authorization code + PKCE).
class OAuthSession {
  static const clientId = 'humhub-app';
  static const _maxRetryAfter = Duration(seconds: 30);
  static final Map<String, OAuthSession> _sessions = {};

  final String baseUrl;
  final String callbackScheme;
  final Dio _dio;
  final OAuthTokenStore _store;
  final OAuthBrowser _browser;
  final Future<String> Function() _userAgent;
  final Future<void> Function(Duration) _wait;

  Future<OAuthMetadata?>? _metadata;
  String? _accessToken;
  DateTime? _accessTokenExpiry;
  Future<String?>? _refreshing;
  Future<bool>? _signingIn;

  OAuthSession({
    required String baseUrl,
    required this.callbackScheme,
    Dio? dio,
    OAuthTokenStore store = const SecureOAuthTokenStore(),
    OAuthBrowser? browser,
    Future<String> Function()? userAgent,
    Future<void> Function(Duration)? wait,
  })  : baseUrl = baseUrl.endsWith('/')
            ? baseUrl.substring(0, baseUrl.length - 1)
            : baseUrl,
        _dio = dio ?? Dio(),
        _store = store,
        _browser = browser ?? _systemBrowser,
        _userAgent = userAgent ?? (() => OAuthUserAgent.value),
        _wait = wait ?? Future.delayed;

  /// One session per instance so the single-flight refresh covers every caller.
  /// The callback scheme is the app ID, so white-label builds use their own.
  static OAuthSession of(String baseUrl) {
    final session = OAuthSession(
        baseUrl: baseUrl, callbackScheme: GlobalPackageInfo.info.packageName);
    return _sessions.putIfAbsent(session.baseUrl, () => session);
  }

  String get redirectUri => '$callbackScheme:/oauth/callback';

  /// Null when the instance is older than 1.20; the WebView login stays in use then.
  /// Only a found server is cached, so a network error or a later upgrade to 1.20
  /// is picked up on the next call.
  Future<OAuthMetadata?> metadata() =>
      _metadata ??= OAuthMetadata.discover(_dio, baseUrl).then((meta) {
        if (meta == null) _metadata = null;
        return meta;
      });

  Future<bool> get isSupported async => await metadata() != null;

  Future<bool> get hasSignIn async =>
      await _store.readRefreshToken(baseUrl) != null;

  /// Runs the browser sign-in. Returns false if the user cancels or denies.
  Future<bool> signIn() =>
      _signingIn ??= _signIn().whenComplete(() => _signingIn = null);

  Future<bool> _signIn() async {
    final meta = await metadata();
    if (meta == null) return false;

    final pkce = Pkce.generate();
    final state = Pkce.randomUrlSafe(32);
    final authorizeUrl =
        Uri.parse(meta.authorizationEndpoint).replace(queryParameters: {
      ...Uri.parse(meta.authorizationEndpoint).queryParameters,
      'response_type': 'code',
      'client_id': clientId,
      'redirect_uri': redirectUri,
      'code_challenge': pkce.challenge,
      'code_challenge_method': 'S256',
      'state': state,
    });

    final String callback;
    try {
      callback = await _browser(authorizeUrl.toString(), callbackScheme);
    } on OAuthCancelled {
      logInfo('OAuth sign-in cancelled');
      return false;
    }

    final params = Uri.parse(callback).queryParameters;
    if (params['state'] != state) {
      logError('OAuth callback with wrong state, ignoring it');
      return false;
    }
    final code = params['code'];
    if (code == null) {
      logInfo('OAuth sign-in not completed: ${params['error']}');
      return false;
    }

    final response = await _post(meta.tokenEndpoint, {
      'grant_type': 'authorization_code',
      'client_id': clientId,
      'redirect_uri': redirectUri,
      'code': code,
      'code_verifier': pkce.verifier,
    });
    if (response.statusCode != 200) {
      logError(
          'OAuth code exchange failed: ${response.statusCode} ${response.data}');
      return false;
    }
    await _storeTokens(response.data);
    return true;
  }

  /// A valid access token, refreshed when needed. Null means signed out.
  Future<String?> accessToken({bool forceRefresh = false}) async {
    final expiry = _accessTokenExpiry;
    if (!forceRefresh &&
        _accessToken != null &&
        expiry != null &&
        DateTime.now().isBefore(expiry)) {
      return _accessToken;
    }
    return refresh();
  }

  /// Refresh tokens rotate and reusing an old one revokes the whole sign-in,
  /// so concurrent callers share one request instead of each starting their own.
  Future<String?> refresh() =>
      _refreshing ??= _refresh().whenComplete(() => _refreshing = null);

  Future<String?> _refresh() async {
    final meta = await metadata();
    final refreshToken = await _store.readRefreshToken(baseUrl);
    if (meta == null || refreshToken == null) return null;

    final response = await _post(meta.tokenEndpoint, {
      'grant_type': 'refresh_token',
      'client_id': clientId,
      'refresh_token': refreshToken,
    });
    if (response.statusCode == 200) {
      await _storeTokens(response.data);
      return _accessToken;
    }
    if (response.statusCode == 400 || response.statusCode == 401) {
      // invalid_grant: expired, revoked or signed out on the web or by an admin.
      logInfo(
          'OAuth refresh rejected (${response.statusCode}), signing out locally');
      await _clearTokens();
      return null;
    }
    throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: 'OAuth refresh failed');
  }

  /// Requests a one-time code that turns into a web session in the WebView.
  Future<WebSessionResult> webSession({String? returnUrl}) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final String? token;
      try {
        token = await accessToken(forceRefresh: attempt > 0);
      } catch (e) {
        logError('OAuth token refresh failed: $e');
        return const WebSessionResult(WebSessionStatus.unavailable);
      }
      if (token == null) {
        return const WebSessionResult(WebSessionStatus.signedOut);
      }

      final Response<dynamic> response;
      try {
        response = await _post('$baseUrl/api/v2/oauth/web-session', null,
            bearer: token);
      } catch (e) {
        logError('OAuth web session request failed: $e');
        return const WebSessionResult(WebSessionStatus.unavailable);
      }
      final data = _json(response.data);
      switch (response.statusCode) {
        case 200:
          final url = data['url'];
          if (url is! String) {
            return const WebSessionResult(WebSessionStatus.unavailable);
          }
          final headers =
              (data['headers'] as Map?)?.map((k, v) => MapEntry('$k', '$v')) ??
                  {};
          return WebSessionResult(WebSessionStatus.ok,
              url: _withReturnUrl(url, returnUrl), headers: headers);
        case 401:
          continue;
        case 403:
          final gateUrl = data['url'];
          if (data['gate'] != null && gateUrl is String) {
            return WebSessionResult(WebSessionStatus.gate, url: gateUrl);
          }
          return const WebSessionResult(WebSessionStatus.unavailable);
        default:
          logError('OAuth web session failed: ${response.statusCode}');
          return const WebSessionResult(WebSessionStatus.unavailable);
      }
    }
    await _clearTokens();
    return const WebSessionResult(WebSessionStatus.signedOut);
  }

  /// Revokes the refresh token on the instance and forgets it locally.
  /// The caller clears the WebView cookies.
  Future<void> signOut() async {
    final refreshToken = await _store.readRefreshToken(baseUrl);
    await _clearTokens();
    if (refreshToken == null) return;
    final revocation = (await metadata())?.revocationEndpoint;
    if (revocation == null) return;
    try {
      await _post(revocation, {'token': refreshToken, 'client_id': clientId});
    } catch (e) {
      logError('OAuth revoke failed: $e');
    }
  }

  Future<void> _storeTokens(dynamic body) async {
    final data = _json(body);
    final access = data['access_token'];
    final refreshToken = data['refresh_token'];
    if (access is! String) {
      throw const FormatException('Token response without access_token');
    }
    _accessToken = access;
    final expiresIn =
        data['expires_in'] is num ? (data['expires_in'] as num).toInt() : 3600;
    // Refresh a minute early so a request doesn't leave with a token that expires on the way.
    _accessTokenExpiry = DateTime.now()
        .add(Duration(seconds: expiresIn > 120 ? expiresIn - 60 : expiresIn));
    if (refreshToken is String) {
      await _store.writeRefreshToken(baseUrl, refreshToken);
    }
  }

  Future<void> _clearTokens() async {
    _accessToken = null;
    _accessTokenExpiry = null;
    await _store.deleteRefreshToken(baseUrl);
  }

  /// POSTs and waits out a 429 (Retry-After) a couple of times. Rate limiting
  /// isn't a sign-out, so it never surfaces as one.
  Future<Response<dynamic>> _post(String url, Map<String, String>? form,
      {String? bearer}) async {
    final userAgent = await _userAgent();
    for (var attempt = 0;; attempt++) {
      final response = await _dio.post<dynamic>(
        url,
        data: form,
        options: Options(
          contentType: form != null ? Headers.formUrlEncodedContentType : null,
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
          headers: {
            'user-agent': userAgent,
            'accept': 'application/json',
            if (bearer != null) 'authorization': 'Bearer $bearer',
          },
        ),
      );
      if (response.statusCode != 429 || attempt >= 2) return response;
      await _wait(retryAfter(response.headers.value('retry-after')));
    }
  }

  static Duration retryAfter(String? header) {
    final seconds = int.tryParse(header?.trim() ?? '');
    if (seconds == null || seconds < 1) return const Duration(seconds: 1);
    final delay = Duration(seconds: seconds);
    return delay > _maxRetryAfter ? _maxRetryAfter : delay;
  }

  static Map<String, dynamic> _json(dynamic body) {
    if (body is Map<String, dynamic>) return body;
    if (body is String && body.isNotEmpty) {
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map<String, dynamic>) return decoded;
      } catch (_) {}
    }
    return {};
  }

  static String _withReturnUrl(String url, String? returnUrl) {
    if (returnUrl == null || returnUrl.isEmpty) return url;
    final uri = Uri.parse(url);
    return uri.replace(queryParameters: {
      ...uri.queryParameters,
      'returnUrl': returnUrl
    }).toString();
  }

  static Future<String> _systemBrowser(
      String url, String callbackScheme) async {
    try {
      return await FlutterWebAuth2.authenticate(
        url: url,
        callbackUrlScheme: callbackScheme,
        // Shares the browser's cookies, so an existing HumHub/SSO login in the browser is reused.
        options: const FlutterWebAuth2Options(preferEphemeral: false),
      );
    } on PlatformException catch (e) {
      if (e.code == 'CANCELED') throw const OAuthCancelled();
      rethrow;
    }
  }
}
