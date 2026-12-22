import 'package:flutter_test/flutter_test.dart';
import 'package:humhub/util/oauth/pkce.dart';

void main() {
  test('S256 challenge matches the RFC 7636 example', () {
    expect(
      Pkce.challengeFor('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'),
      'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
    );
  });

  test('generated verifier is unpadded base64url within RFC limits', () {
    final pkce = Pkce.generate();
    expect(pkce.verifier.length, inInclusiveRange(43, 128));
    expect(pkce.verifier, matches(RegExp(r'^[A-Za-z0-9_-]+$')));
    expect(pkce.challenge, Pkce.challengeFor(pkce.verifier));
    expect(pkce.challenge, isNot(contains('=')));
  });

  test('verifiers differ between sign-ins', () {
    expect(Pkce.generate().verifier, isNot(Pkce.generate().verifier));
  });
}
