import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/app_harness.dart';
import 'support/e2e_env.dart';
import 'support/e2e_test.dart';

/// humhub/app-internal#176: HumHub 1.20 opens images and videos in its own
/// media viewer (humhub/humhub#8768), which replaced blueimp Gallery.
///
/// Uses only the viewer's documented contract (docs/develop/ui-js-gallery.md
/// in the core repo): the `data-ui-gallery` markup, the dialog's name, its
/// named buttons and the `humhub:ui:gallery:opened` / `closed` events, never
/// PhotoSwipe's `.pswp*` classes.
///
/// Skipped on backends before 1.20, which seed no media post. Not covered,
/// as a test can't do them: pinch zoom and the player's native fullscreen.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final skip = E2eEnv.mediaPostUrl.isEmpty;

  e2eTest('the media viewer zooms an image, not the WebView', (tester) async {
    final viewer = await _MediaViewer.start(tester);
    await viewer.open(tester, _image);

    final before = await viewer.imageWidth();
    await viewer.press(tester, _button('Zoom'));
    await AppHarness.waitUntil(tester, () async => await viewer.imageWidth() > before * 1.5);

    // The page itself keeps its scale: the viewer's zoom doesn't fight the WebView's.
    expect(await viewer.js('window.visualViewport.scale'), 1);
    final settings = await viewer.harness.webViewController.getSettings();
    expect(settings?.supportZoom, isNot(true), reason: 'WebView zoom is enabled');
  }, skip: skip);

  e2eTest('the download button of the media viewer saves the file in the app', (tester) async {
    final viewer = await _MediaViewer.start(tester);
    await viewer.open(tester, _image);

    // An `<a download>` to the original file, which HumHub serves inline.
    await viewer.press(tester, '$_dialog a[download]:not([hidden])');
    // The app downloaded the file and offers what to do with it.
    await AppHarness.waitUntil(
      tester,
      () => find.byIcon(Icons.share_outlined).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 60),
    );
    await tester.pump(const Duration(seconds: 1)); // The sheet slides in.
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump(const Duration(seconds: 1));

    // The WebView didn't navigate to the file.
    expect((await viewer.harness.currentUrl()).toString(), E2eEnv.mediaPostUrl);
    expect(await viewer.js('window.__e2eGallery'), 'opened');
  }, skip: skip);

  e2eTest('a video plays inline in the media viewer', (tester) async {
    final viewer = await _MediaViewer.start(tester);
    // On Android a real tap, which starts the video.
    await viewer.open(tester, _video);

    final video = 'document.querySelector(${jsonEncode('$_dialog video')})';
    await viewer.harness.waitForElement(tester, '$_dialog video');
    expect(await viewer.js('$video.hasAttribute("playsinline")'), true);

    // Without a real tap (iOS), muted: the WebView only lets a user gesture start sound.
    await viewer.js('(function(v) { if (v.paused) { v.muted = true; v.play(); } })($video)');
    await AppHarness.waitUntil(
      tester,
      () async => await viewer.js('(function(v) { return !v.paused && v.currentTime > 0; })($video)') == true,
    );
    expect(
      await viewer.js('(function(v) { return !document.fullscreenElement && !v.webkitDisplayingFullscreen; })($video)'),
      true,
      reason: 'The video went fullscreen instead of playing inline',
    );
  }, skip: skip);

  // The Android back button; iOS has none.
  e2eTest('Back closes the media viewer and the page stays', (tester) async {
    final viewer = await _MediaViewer.start(tester, previousUrl: E2eEnv.deepLinkTargetUrl);

    // A real tap: Chromium skips a history entry made without a user gesture on Back.
    await viewer.open(tester, _image);
    await tester.binding.handlePopRoute();
    await viewer.waitForState(tester, 'closed');
    expect((await viewer.harness.currentUrl()).toString(), E2eEnv.mediaPostUrl);
    expect(await viewer.js('document.querySelector(${jsonEncode(_image)}) !== null'), true);

    // Closed with ×, the viewer leaves no history entry: Back leaves the page.
    await viewer.open(tester, _image);
    await viewer.press(tester, _button('Close'));
    await viewer.waitForState(tester, 'closed');
    await tester.binding.handlePopRoute();
    await viewer.harness.waitForUrl(tester, (url) => url.toString() == E2eEnv.deepLinkTargetUrl);
  }, skip: skip || !Platform.isAndroid);
}

/// The viewer's dialog, named by `ui.gallery`'s `text.dialog`.
const _dialog = '[aria-modal="true"][aria-label="Media viewer"]';

/// The media tiles of the seeded post.
const _image = '.wall-entry a[data-ui-gallery]:not([type])';
const _video = '.wall-entry a[data-ui-gallery][type^="video/"]';

String _button(String title) => '$_dialog [title="$title"]';

class _MediaViewer {
  _MediaViewer(this.harness);

  final AppHarness harness;

  /// Logs in and opens the media post, after [previousUrl] if given.
  static Future<_MediaViewer> start(WidgetTester tester, {String? previousUrl}) async {
    final harness = await AppHarness.boot(tester);
    await harness.connectAndLogin(tester);
    final viewer = _MediaViewer(harness);
    for (final url in [if (previousUrl != null) previousUrl, E2eEnv.mediaPostUrl]) {
      await harness.webViewController.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
      await harness.waitForUrl(tester, (current) => current.toString() == url);
      await harness.waitForElement(tester, '#topbar-first');
    }
    await harness.waitForElement(tester, _image);
    await harness.expectNoErrorPage();
    // Kept on the page, so a test can wait for the viewer's events.
    await viewer.js('''
      (function() {
        window.__e2eGallery = 'closed';
        humhub.modules.event.on('humhub:ui:gallery:opened', function() { window.__e2eGallery = 'opened'; });
        humhub.modules.event.on('humhub:ui:gallery:closed', function() { window.__e2eGallery = 'closed'; });
      })();
    ''');
    return viewer;
  }

  Future<dynamic> js(String source) => harness.webViewController.evaluateJavascript(source: source);

  /// Taps the element matching [selector]: on Android a real touch on the
  /// WebView, i.e. a user gesture. Flutter's synthetic touches don't reach
  /// iOS' WKWebView, so there it's a click in JavaScript.
  Future<void> press(WidgetTester tester, String selector) async {
    await harness.waitForElement(tester, selector);
    if (!Platform.isAndroid) {
      expect(
          await js('(function(e) { e.click(); return true; })(document.querySelector(${jsonEncode(selector)}))'), true);
      return;
    }
    final rect = await js('(function(e) { var r = e.getBoundingClientRect(); '
        'return [r.left + r.width / 2, r.top + r.height / 2, window.innerWidth]; })'
        '(document.querySelector(${jsonEncode(selector)}))') as List;
    final webView = tester.getRect(find.byType(InAppWebView));
    final scale = webView.width / (rect[2] as num);
    await tester.tapAt(webView.topLeft + Offset((rect[0] as num) * scale, (rect[1] as num) * scale));
    await tester.pump();
  }

  Future<void> open(WidgetTester tester, String tile) async {
    await js('document.querySelector(${jsonEncode(tile)}).scrollIntoView({block: "center"})');
    await press(tester, tile);
    await waitForState(tester, 'opened');
    await harness.waitForElement(tester, _dialog);
  }

  Future<void> waitForState(WidgetTester tester, String state) =>
      AppHarness.waitUntil(tester, () async => await js('window.__e2eGallery') == state);

  /// The rendered width of the widest image in the viewer, i.e. the current
  /// slide's at its zoom level.
  Future<double> imageWidth() async {
    final width = await js(
      'Math.max.apply(null, [0].concat(Array.prototype.map.call('
      'document.querySelectorAll(${jsonEncode('$_dialog img')}), '
      'function(i) { return i.getBoundingClientRect().width; })))',
    );
    return (width as num).toDouble();
  }
}
