import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:humhub/util/oauth/oauth_token_store.dart';

class FakeAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<RequestOptions> requests = [];

  FakeAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody jsonBody(int status, Object body,
        {Map<String, List<String>> headers = const {}}) =>
    ResponseBody.fromString(jsonEncode(body), status, headers: {
      Headers.contentTypeHeader: ['application/json'],
      ...headers,
    });

ResponseBody htmlBody(int status, String body) =>
    ResponseBody.fromString(body, status, headers: {
      Headers.contentTypeHeader: ['text/html'],
    });

Dio fakeDio(FakeAdapter adapter) => Dio()..httpClientAdapter = adapter;

class MemoryTokenStore implements OAuthTokenStore {
  final Map<String, String> tokens = {};

  @override
  Future<String?> readRefreshToken(String baseUrl) async => tokens[baseUrl];

  @override
  Future<void> writeRefreshToken(String baseUrl, String token) async =>
      tokens[baseUrl] = token;

  @override
  Future<void> deleteRefreshToken(String baseUrl) async =>
      tokens.remove(baseUrl);
}

const baseUrl = 'https://develop.example.com';

const metadataJson = {
  'issuer': baseUrl,
  'authorization_endpoint': '$baseUrl/oauth/authorize',
  'token_endpoint': '$baseUrl/oauth/token',
  'revocation_endpoint': '$baseUrl/oauth/revoke',
};
