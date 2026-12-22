import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:humhub/util/oauth/oauth_session.dart';
import 'package:humhub/util/oauth/pkce.dart';

import 'fakes.dart';

void main() {
  late MemoryTokenStore store;
  late FakeAdapter adapter;

  setUp(() {
    store = MemoryTokenStore();
    adapter = FakeAdapter((o) async {
      if (o.uri.path == '/.well-known/oauth-authorization-server') {
        return jsonBody(200, metadataJson);
      }
      if (o.uri.path == '/oauth/token') {
        return jsonBody(200, {
          'access_token': 'access',
          'refresh_token': 'refresh',
          'expires_in': 3600
        });
      }
      return jsonBody(404, {});
    });
  });

  OAuthSession sessionWith(OAuthBrowser browser) => OAuthSession(
        baseUrl: baseUrl,
        callbackScheme: 'com.example.whitelabel',
        dio: fakeDio(adapter),
        store: store,
        browser: browser,
        userAgent: () async => 'HumHub/1.0.0 (Android 15; Google Pixel 8)',
      );

  test('sends PKCE S256 and exchanges the code with the verifier', () async {
    late Uri authorize;
    final session = sessionWith((url, scheme) async {
      authorize = Uri.parse(url);
      expect(scheme, 'com.example.whitelabel');
      return 'com.example.whitelabel:/oauth/callback?code=c0de&state=${authorize.queryParameters['state']}';
    });

    expect(await session.signIn(), isTrue);

    final q = authorize.queryParameters;
    expect(authorize.path, '/oauth/authorize');
    expect(q['client_id'], 'humhub-app');
    expect(q['response_type'], 'code');
    expect(q['code_challenge_method'], 'S256');
    expect(q['redirect_uri'], 'com.example.whitelabel:/oauth/callback');
    expect(q.containsKey('scope'), isFalse);

    final exchange =
        adapter.requests.firstWhere((r) => r.uri.path == '/oauth/token');
    final form = exchange.data as Map;
    expect(form['grant_type'], 'authorization_code');
    expect(form['code'], 'c0de');
    expect(Pkce.challengeFor(form['code_verifier'] as String),
        q['code_challenge']);
    expect(exchange.contentType, Headers.formUrlEncodedContentType);
    expect(store.tokens[baseUrl], 'refresh');
    expect(await session.accessToken(), 'access');
  });

  test('wrong state is rejected without a code exchange', () async {
    final session = sessionWith((url, scheme) async =>
        'com.example.whitelabel:/oauth/callback?code=c0de&state=forged');
    expect(await session.signIn(), isFalse);
    expect(
        adapter.requests.where((r) => r.uri.path == '/oauth/token'), isEmpty);
    expect(store.tokens, isEmpty);
  });

  test('denied consent and cancel return false', () async {
    expect(
      await sessionWith((url, _) async =>
              'com.example.whitelabel:/oauth/callback?error=access_denied&state=${Uri.parse(url).queryParameters['state']}')
          .signIn(),
      isFalse,
    );
    expect(
        await sessionWith((_, __) async => throw const OAuthCancelled())
            .signIn(),
        isFalse);
  });
}
