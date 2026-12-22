import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:humhub/util/oauth/oauth_metadata.dart';
import 'package:humhub/util/oauth/oauth_session.dart';

import 'fakes.dart';

void main() {
  Future<OAuthMetadata?> discoverWith(
          Future<ResponseBody> Function(RequestOptions) handler) =>
      OAuthMetadata.discover(fakeDio(FakeAdapter(handler)), '$baseUrl/');

  test('valid metadata is used', () async {
    final meta = await discoverWith((_) async => jsonBody(200, metadataJson));
    expect(meta?.tokenEndpoint, '$baseUrl/oauth/token');
    expect(meta?.revocationEndpoint, '$baseUrl/oauth/revoke');
  });

  test('requests the well-known URL without a double slash', () async {
    final adapter = FakeAdapter((_) async => jsonBody(200, metadataJson));
    await OAuthMetadata.discover(fakeDio(adapter), '$baseUrl/');
    expect(adapter.requests.single.uri.toString(),
        '$baseUrl/.well-known/oauth-authorization-server');
  });

  test('404 (HumHub < 1.20) falls back to the WebView login', () async {
    expect(
        await discoverWith((_) async => jsonBody(404, {'name': 'Not Found'})),
        isNull);
  });

  test('HTML page from a catch-all route falls back', () async {
    expect(
        await discoverWith(
            (_) async => htmlBody(200, '<html>Dashboard</html>')),
        isNull);
  });

  test('JSON without a token endpoint falls back', () async {
    expect(
        await discoverWith((_) async => jsonBody(
            200, {'authorization_endpoint': '$baseUrl/oauth/authorize'})),
        isNull);
  });

  test('network error falls back', () async {
    expect(
      await discoverWith((o) async => throw DioException(
          requestOptions: o, type: DioExceptionType.connectionError)),
      isNull,
    );
  });

  test('a failed discovery is retried on the next call', () async {
    var calls = 0;
    final adapter = FakeAdapter((o) async {
      calls++;
      if (calls == 1) {
        throw DioException(
            requestOptions: o, type: DioExceptionType.connectionError);
      }
      return jsonBody(200, metadataJson);
    });
    final session = OAuthSession(
        baseUrl: baseUrl,
        callbackScheme: 'com.humhub.app',
        dio: fakeDio(adapter),
        store: MemoryTokenStore());
    expect(await session.isSupported, isFalse);
    expect(await session.isSupported, isTrue);
    expect(await session.isSupported, isTrue);
    expect(calls, 2);
  });
}
