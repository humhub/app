import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:humhub/util/oauth/oauth_session.dart';

import 'fakes.dart';

void main() {
  late MemoryTokenStore store;
  late List<String> usedRefreshTokens;
  late List<Duration> waits;

  OAuthSession sessionWith(FakeAdapter adapter) => OAuthSession(
        baseUrl: baseUrl,
        callbackScheme: 'com.humhub.app',
        dio: fakeDio(adapter),
        store: store,
        userAgent: () async => 'HumHub/1.0.0 (iOS 18.2; iPhone 15 Pro)',
        wait: (d) async => waits.add(d),
      );

  /// Token endpoint with rotating refresh tokens: an old token used again is rejected.
  Future<ResponseBody> Function(RequestOptions) server(
      {Future<ResponseBody> Function(RequestOptions)? webSession}) {
    var generation = 0;
    return (o) async {
      final path = o.uri.path;
      if (path == '/.well-known/oauth-authorization-server') {
        return jsonBody(200, metadataJson);
      }
      if (path == '/oauth/token') {
        final sent = (o.data as Map)['refresh_token'] as String;
        usedRefreshTokens.add(sent);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        if (sent != 'refresh-$generation') {
          return jsonBody(400, {'error': 'invalid_grant'});
        }
        generation++;
        return jsonBody(200, {
          'access_token': 'access-$generation',
          'refresh_token': 'refresh-$generation',
          'expires_in': 3600,
          'token_type': 'Bearer',
        });
      }
      if (path == '/api/v2/oauth/web-session' && webSession != null) {
        return webSession(o);
      }
      return jsonBody(404, {});
    };
  }

  setUp(() {
    store = MemoryTokenStore()..tokens[baseUrl] = 'refresh-0';
    usedRefreshTokens = [];
    waits = [];
  });

  test('parallel callers share one refresh', () async {
    final adapter = FakeAdapter(server());
    final session = sessionWith(adapter);

    final tokens =
        await Future.wait(List.generate(5, (_) => session.accessToken()));

    expect(tokens.toSet(), {'access-1'});
    expect(usedRefreshTokens, ['refresh-0']);
    expect(store.tokens[baseUrl], 'refresh-1');
  });

  test('a later refresh uses the rotated token', () async {
    final session = sessionWith(FakeAdapter(server()));
    await session.refresh();
    await Future.wait([session.refresh(), session.refresh()]);
    expect(usedRefreshTokens, ['refresh-0', 'refresh-1']);
    expect(store.tokens[baseUrl], 'refresh-2');
  });

  test('refresh request sends the descriptive User-Agent', () async {
    final adapter = FakeAdapter(server());
    await sessionWith(adapter).accessToken();
    final tokenRequest =
        adapter.requests.firstWhere((r) => r.uri.path == '/oauth/token');
    expect(tokenRequest.headers['user-agent'],
        'HumHub/1.0.0 (iOS 18.2; iPhone 15 Pro)');
  });

  test('rejected refresh signs out locally', () async {
    store.tokens[baseUrl] = 'stale';
    final session = sessionWith(FakeAdapter(server()));
    expect(await session.accessToken(), isNull);
    expect(store.tokens.containsKey(baseUrl), isFalse);
  });

  test('web session 401 refreshes once and retries', () async {
    var calls = 0;
    final adapter = FakeAdapter(server(webSession: (o) async {
      calls++;
      if (o.headers['authorization'] == 'Bearer access-1') {
        return jsonBody(401, {});
      }
      return jsonBody(200, {
        'url': '$baseUrl/oauth/web-session?code=abc',
        'headers': {'X-HumHub-Session-Secret': 'secret'},
        'expiresIn': 60,
      });
    }));
    final result =
        await sessionWith(adapter).webSession(returnUrl: '/space/foo');

    expect(result.status, WebSessionStatus.ok);
    expect(result.url,
        '$baseUrl/oauth/web-session?code=abc&returnUrl=%2Fspace%2Ffoo');
    expect(result.headers, {'X-HumHub-Session-Secret': 'secret'});
    expect(calls, 2);
    expect(usedRefreshTokens, ['refresh-0', 'refresh-1']);
  });

  test('web session 403 gate returns the gate URL', () async {
    final adapter = FakeAdapter(server(
        webSession: (_) async => jsonBody(403, {
              'gate': 'password',
              'url': '$baseUrl/user/must-change-password'
            })));
    final result = await sessionWith(adapter).webSession();
    expect(result.status, WebSessionStatus.gate);
    expect(result.url, '$baseUrl/user/must-change-password');
  });

  test('web session 429 waits for Retry-After and does not sign out', () async {
    var calls = 0;
    final adapter = FakeAdapter(server(webSession: (_) async {
      calls++;
      if (calls == 1) {
        return jsonBody(429, {}, headers: {
          'retry-after': ['3']
        });
      }
      return jsonBody(
          200, {'url': '$baseUrl/oauth/web-session?code=abc', 'headers': {}});
    }));
    final result = await sessionWith(adapter).webSession();
    expect(result.status, WebSessionStatus.ok);
    expect(waits, [const Duration(seconds: 3)]);
    expect(store.tokens[baseUrl], isNotNull);
  });

  test('Retry-After is capped', () {
    expect(OAuthSession.retryAfter('600'), const Duration(seconds: 30));
    expect(OAuthSession.retryAfter(null), const Duration(seconds: 1));
  });
}
