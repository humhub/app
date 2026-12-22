import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:loggy/loggy.dart';

/// Authorization server metadata (RFC 8414) of a HumHub 1.20+ instance.
class OAuthMetadata {
  final String authorizationEndpoint;
  final String tokenEndpoint;
  final String? revocationEndpoint;

  const OAuthMetadata({
    required this.authorizationEndpoint,
    required this.tokenEndpoint,
    this.revocationEndpoint,
  });

  static String discoveryUrl(String baseUrl) {
    final base = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    return '$base/.well-known/oauth-authorization-server';
  }

  /// Returns null when the instance has no OAuth server (older than 1.20), so the
  /// caller keeps the WebView login. Anything that isn't valid metadata counts as
  /// "no OAuth": a 404, an HTML page from a catch-all route, or a network error.
  static Future<OAuthMetadata?> discover(Dio dio, String baseUrl) async {
    try {
      final response = await dio.get<dynamic>(
        discoveryUrl(baseUrl),
        options: Options(
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
          headers: {'accept': 'application/json'},
        ),
      );
      if (response.statusCode != 200 || response.data is! String) return null;
      final json = jsonDecode(response.data as String);
      if (json is! Map<String, dynamic>) return null;
      return OAuthMetadata.fromJson(json);
    } catch (e) {
      logDebug('OAuth discovery failed for $baseUrl: $e');
      return null;
    }
  }

  static OAuthMetadata? fromJson(Map<String, dynamic> json) {
    final authorization = json['authorization_endpoint'];
    final token = json['token_endpoint'];
    final revocation = json['revocation_endpoint'];
    if (authorization is! String || authorization.isEmpty) return null;
    if (token is! String || token.isEmpty) return null;
    return OAuthMetadata(
      authorizationEndpoint: authorization,
      tokenEndpoint: token,
      revocationEndpoint:
          revocation is String && revocation.isNotEmpty ? revocation : null,
    );
  }
}
