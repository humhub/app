import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:humhub/util/extensions.dart';
import 'package:integration_test/integration_test.dart';

import 'support/app_harness.dart';
import 'support/e2e_backend.dart';
import 'support/e2e_test.dart';

/// Removing a network from the network picker also removes this device's push
/// token from that network, which otherwise keeps sending it notifications
/// (humhub/app#373).
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  e2eTest('removing a network unregisters its push token', (tester) async {
    // Emulators and simulators get no FCM token.
    final token = 'e2e-${DateTime.now().millisecondsSinceEpoch}';
    debugFcmTokenOverride = token;
    addTearDown(() => debugFcmTokenOverride = null);

    final harness = await AppHarness.boot(tester);
    await harness.connect(tester);
    await harness.login(tester);

    // The app registers the token once the page has been idle for a few seconds.
    await AppHarness.waitUntil(
      tester,
      () => E2eBackend.isPushTokenRegistered(token),
      timeout: const Duration(seconds: 60),
    );

    // Back to the network picker, as HumHub's "Switch network" does.
    await harness.webViewController
        .evaluateJavascript(source: "flutterChannel.postMessage(JSON.stringify({type: 'showOpener'}))");
    await AppHarness.waitUntil(tester, () => find.byType(Dismissible).evaluate().isNotEmpty);

    await tester.drag(find.byType(Dismissible), const Offset(-600, 0));
    await AppHarness.waitUntil(tester, () async => !await E2eBackend.isPushTokenRegistered(token));
  });
}
