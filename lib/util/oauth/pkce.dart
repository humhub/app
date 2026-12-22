import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// PKCE pair (RFC 7636) with the S256 method, the only one HumHub accepts.
class Pkce {
  final String verifier;
  final String challenge;

  Pkce._(this.verifier) : challenge = challengeFor(verifier);

  factory Pkce.generate({Random? random}) =>
      Pkce._(randomUrlSafe(64, random: random));

  /// Visible for tests: Base64url without padding of SHA-256 of [verifier].
  static String challengeFor(String verifier) =>
      base64UrlNoPadding(sha256.convert(ascii.encode(verifier)).bytes);

  static String base64UrlNoPadding(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  /// [byteLength] random bytes, Base64url encoded. 64 bytes give an 86 char verifier,
  /// inside the 43..128 range RFC 7636 allows.
  static String randomUrlSafe(int byteLength, {Random? random}) {
    final rnd = random ?? Random.secure();
    return base64UrlNoPadding(
        List<int>.generate(byteLength, (_) => rnd.nextInt(256)));
  }
}
