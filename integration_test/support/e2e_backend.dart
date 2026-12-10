import 'dart:convert';

import 'package:dio/dio.dart';

import 'e2e_env.dart';

/// Checks on the backend's state, through the e2e module's web controllers
/// (scripts/e2e/seed_module/controllers).
class E2eBackend {
  static final _dio = Dio(BaseOptions(
    baseUrl: E2eEnv.serverUrl,
    // Parsed here, so an unexpected answer (e.g. an HTML page) can be reported.
    responseType: ResponseType.plain,
    validateStatus: (_) => true,
  ));

  /// Whether fcm-push has [token] registered, for any user.
  static Future<bool> isPushTokenRegistered(String token) async {
    // Through `r`, so it works with and without pretty URLs.
    final res = await _dio.get('/index.php', queryParameters: {'r': 'e2e/push-token', 'token': token});
    final registered = _decode(res)?['registered'];
    if (registered is! bool) throw StateError(_describe(res));
    return registered;
  }

  static Map<String, dynamic>? _decode(Response res) {
    try {
      final data = jsonDecode(res.data as String);
      return data is Map<String, dynamic> ? data : null;
    } on FormatException {
      return null;
    }
  }

  static String _describe(Response res) {
    final body = (res.data as String? ?? '').replaceAll(RegExp(r'\s+'), ' ');
    return 'Unexpected answer from ${res.realUri}: HTTP ${res.statusCode}, '
        '${res.headers.value(Headers.contentTypeHeader)}, body: '
        '${body.length > 300 ? '${body.substring(0, 300)}…' : body}';
  }
}
