import 'package:dio/dio.dart';

import 'e2e_env.dart';

/// Checks on the backend's state, through the e2e module's web controllers
/// (scripts/e2e/seed_module/controllers).
class E2eBackend {
  static final _dio = Dio(BaseOptions(baseUrl: E2eEnv.serverUrl));

  /// Whether fcm-push has [token] registered, for any user.
  static Future<bool> isPushTokenRegistered(String token) async {
    // Through `r`, so it works with and without pretty URLs.
    final res = await _dio.get('/index.php', queryParameters: {'r': 'e2e/push-token', 'token': token});
    return res.data['registered'] == true;
  }
}
