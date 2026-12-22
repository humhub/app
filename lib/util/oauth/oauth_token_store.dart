import 'package:humhub/util/storage_service.dart';

/// Keeps the refresh token per instance. Only the refresh token is persisted
/// (Keychain / Keystore); the access token never leaves memory.
abstract class OAuthTokenStore {
  Future<String?> readRefreshToken(String baseUrl);
  Future<void> writeRefreshToken(String baseUrl, String token);
  Future<void> deleteRefreshToken(String baseUrl);
}

class SecureOAuthTokenStore implements OAuthTokenStore {
  const SecureOAuthTokenStore();

  String _key(String baseUrl) =>
      '${SecureStorageService.keys.oauthRefreshTokenPrefix}$baseUrl';

  @override
  Future<String?> readRefreshToken(String baseUrl) =>
      SecureStorageService.instance.read(key: _key(baseUrl));

  @override
  Future<void> writeRefreshToken(String baseUrl, String token) =>
      SecureStorageService.write(key: _key(baseUrl), value: token);

  @override
  Future<void> deleteRefreshToken(String baseUrl) =>
      SecureStorageService.instance.delete(key: _key(baseUrl));
}
