import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/app_harness.dart';
import 'support/e2e_env.dart';
import 'support/e2e_test.dart';

/// Debug-only hooks in ios/Runner/AppDelegate.swift.
const _e2eHooks = MethodChannel('humhub/e2e');

/// Unlike deep_link_test.dart, delivers the link through AppDelegate's
/// continueUserActivity, as iOS does, so Flutter's own deep linking sees it
/// too. With that enabled, the link also opened in Safari
/// (humhub/app-internal#173).
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  e2eTest('a universal link opens in the app only, not also in Safari', (tester) async {
    final harness = await AppHarness.boot(tester);

    final link = Uri.https('go.humhub.com', '/', {'url': E2eEnv.deepLinkTargetUrl});
    await _e2eHooks.invokeMethod('continueUserActivity', link.toString());
    await AppHarness.waitForWebView(tester);
    await harness.waitForUrl(tester, (url) => url.toString().startsWith(E2eEnv.serverUrl));

    // Safari takes over within moments of the link arriving.
    final until = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(until)) {
      expect(await _e2eHooks.invokeMethod<bool>('isActive'), isTrue, reason: 'The link also opened outside the app');
      await tester.pump(const Duration(milliseconds: 250));
    }
  }, skip: !Platform.isIOS);
}
