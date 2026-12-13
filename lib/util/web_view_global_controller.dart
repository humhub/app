import 'dart:convert';
import 'dart:io';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:humhub/models/global_package_info.dart';
import 'package:humhub/models/global_user_agent.dart';
import 'package:humhub/models/manifest.dart';
import 'package:humhub/util/permission_handler.dart';
import 'package:loggy/loggy.dart';
import 'package:permission_handler/permission_handler.dart' as permission_handler;
import 'package:url_launcher/url_launcher.dart';

class WebViewGlobalController {
  static InAppWebViewController? _value;

  static InAppWebViewController? get value => _value;

  /// [openCreateWindowInWebView]
  ///
  /// Determines if a URL should open in a new browser window or within the current web view.
  ///
  /// - Opens in a new window if:
  ///   - The URL is for file downloads (`file/file/download` after base URL).
  ///   - The URL is a @username profile redirect (`/u` after base URL).
  ///   - The URL is a @space redirect (`/s` after base URL).
  ///
  /// [ref] is reference to the app state.
  /// [url] is the URL to evaluate.
  /// @return `true` if the URL should open in a new window, `false` otherwise.
  static bool openCreateWindowInWebView({required String url, required Manifest manifest}) {
    String? baseUrl = manifest.startUrl;
    if (url.startsWith('$baseUrl/file/file/download')) return true;
    if (url.startsWith('$baseUrl/u')) return true;
    if (url.startsWith('$baseUrl/s')) return true;
    return false;
  }

  static List<String> commonSchemes = [
    'tel',
    'mailto',
    'sms',
    'sip',
    'whatsapp',
    'viber',
    'slack',
    'msteams',
  ];

  static void setValue(InAppWebViewController newValue) {
    _value = newValue;
  }

  /// Forgets the controller of a WebView from a previous app run (e2e tests).
  @visibleForTesting
  static void reset() {
    _value = null;
  }

  static dynamic ajaxPost({required String url, required String data, Map<String, String>? headers}) async {
    String jsonHeaders = jsonEncode(headers);
    String jsCode4 = """
          \$.ajax({
              url: '$url',
              type: 'POST',
              data: $data,
              headers: $jsonHeaders,
              async: false, // IMPORTANT: it needs to be sync
          });
    """;
    return await value?.evaluateJavascript(source: jsCode4);
  }

  static void ajaxSetHeaders({Map<String, String>? headers}) {
    String jsCode = "\$.ajaxSetup({headers: ${jsonEncode(headers).toString()}});";
    value?.evaluateJavascript(source: jsCode);
  }

  static void onLongPressHitTestResult(InAppWebViewController controller, InAppWebViewHitTestResult hitResult) async {
    if (hitResult.extra != null && ([InAppWebViewHitTestResultType.SRC_ANCHOR_TYPE, InAppWebViewHitTestResultType.EMAIL_TYPE].contains(hitResult.type))) {
      Clipboard.setData(
        ClipboardData(text: hitResult.extra!),
      );
    }
  }

  /// [handleCommonURISchemes]
  ///
  /// Intercepts and handles specific URI schemes to launch external apps or services.
  ///
  /// - Supported URI schemes:
  ///   - Communication: `tel:`, `mailto:`, `sms:`, `sip:`
  ///   - Messaging/Social Apps: `whatsapp:`, `viber:`, `slack:`, `msteams:`
  ///
  /// [webUri] : The URI to evaluate and handle. Must use a supported scheme.
  ///
  /// - Behavior:
  ///   - Launches the appropriate app or service for supported schemes.
  ///   - Logs an error if the URI cannot be handled or the scheme is unsupported.
  ///
  /// @return [NavigationActionPolicy.CANCEL] if handled, otherwise [NavigationActionPolicy.ALLOW].
  static handleCommonURISchemes({required Uri webUri}) async {
    // Extract the scheme from the URI
    final scheme = webUri.scheme;
    try {
      if (commonSchemes.contains(scheme)) {
        // Try launching the URI
        bool canLaunch = await canLaunchUrl(webUri);
        if (canLaunch) {
          await launchUrl(webUri);
        } else {
          logError('Could not launch ${webUri.toString()}');
        }

        // Return cancel navigation policy
        return NavigationActionPolicy.CANCEL;
      }
    } catch (er) {
      logError(er);
      return NavigationActionPolicy.CANCEL;
    }
  }

  static bool isCommonURIScheme({required Uri webUri}) {
    return commonSchemes.contains(webUri.scheme) ? true : false;
  }

  /// Whether [action]'s request should be intercepted (CANCEL) and reloaded
  /// with custom headers reattached.
  ///
  /// Android's WebView always re-invokes shouldOverrideUrlLoading, so it is
  /// safe to unconditionally reattach there (existing behavior).
  ///
  /// WKWebView (iOS) drops custom HTTP headers across HTTP redirects but only
  /// calls shouldOverrideUrlLoading again for the redirected request with
  /// navigationType == OTHER. We intercept OTHER only when our identifying
  /// header is missing from the outgoing request — once reattached and
  /// reloaded, the header IS present on the next call, so this returns false
  /// and we ALLOW, avoiding an infinite reload loop.
  static bool shouldReattachCustomHeaders({
    required NavigationAction action,
    String headerKeyToCheck = 'x-humhub-app',
  }) {
    if (!action.isForMainFrame) return false;
    if (Platform.isAndroid) return true;
    if (action.navigationType == NavigationType.LINK_ACTIVATED ||
        action.navigationType == NavigationType.FORM_SUBMITTED) {
      return true;
    }
    final requestHeaders = action.request.headers;
    final hasHeader = requestHeaders != null &&
        requestHeaders.keys
            .any((k) => k.toLowerCase() == headerKeyToCheck.toLowerCase());
    return !hasHeader;
  }

  static const _legacyGalleryHandler = 'onLegacyGallery';

  /// Lets the user pinch-zoom images in the blueimp Gallery of HumHub before
  /// 1.20 (humhub/app-internal#47), with the zoom off everywhere else. Reported by
  /// [listenToLegacyGallery]; register once per WebView.
  ///
  /// HumHub 1.20 replaced blueimp with a media viewer that zooms by itself
  /// (humhub/app-internal#176). It has no `#blueimp-gallery`, so there the
  /// gallery is never reported open and the WebView's zoom stays off.
  static void addLegacyGalleryHandler(InAppWebViewController controller) {
    var zoom = false;
    controller.addJavaScriptHandler(
      handlerName: _legacyGalleryHandler,
      callback: (args) async {
        final open = args.isNotEmpty && args[0] == true;
        if (open == zoom) return;
        zoom = open;
        if (!open) await _zoomOut(controller);
        await controller.setSettings(settings: settings(zoom: open));
      },
    );
  }

  /// Reports to [addLegacyGalleryHandler] whether blueimp Gallery is open.
  /// Safe to call on every page load: it reports the current state (closed if
  /// the page has no blueimp, so a zoom left on by the previous page is turned
  /// off) and watches each `#blueimp-gallery` element only once.
  static Future<void> listenToLegacyGallery() async {
    await _value?.evaluateJavascript(source: """
      (function() {
        if (!window.flutter_inappwebview) return;
        var gallery = document.getElementById('blueimp-gallery');
        function isOpen() { return !!gallery && gallery.style.display === 'block'; }
        window.flutter_inappwebview.callHandler('$_legacyGalleryHandler', isOpen());
        if (!gallery || gallery.__hhZoomObserved) return;
        gallery.__hhZoomObserved = true;
        var open = isOpen();
        new MutationObserver(function() {
          if (isOpen() === open) return;
          open = isOpen();
          window.flutter_inappwebview.callHandler('$_legacyGalleryHandler', open);
        }).observe(gallery, {attributes: true, attributeFilter: ['style']});
      })();
    """);
  }

  /// Zooms back out to the page's scale (Android; a no-op on iOS).
  static Future<void> _zoomOut(InAppWebViewController controller) async {
    for (var i = 0; i < 20; i++) {
      if (await controller.zoomOut() != true) return;
    }
  }

  static const _downloadLinkHandler = 'onDownloadLink';

  /// Sends the downloads [listenToDownloadLinks] intercepts to [onDownload].
  static void addDownloadLinkHandler(InAppWebViewController controller,
      void Function(DownloadStartRequest request) onDownload) {
    controller.addJavaScriptHandler(
      handlerName: _downloadLinkHandler,
      callback: (args) {
        onDownload(DownloadStartRequest(
          url: WebUri(args[0] as String),
          suggestedFilename: args[1] as String?,
          mimeType: args[2] as String?,
          contentLength: -1,
        ));
      },
    );
  }

  /// Downloads the target of a same-origin `<a download>` link (e.g. the download
  /// button of HumHub 1.20's media viewer) through [addDownloadLinkHandler]
  /// instead of navigating to it. HumHub serves images, videos and PDFs inline,
  /// so Android's WebView would show the file as a page rather than download it
  /// (humhub/app-internal#176). The file name comes from the response's
  /// Content-Disposition, like for a download the WebView starts itself.
  static Future<void> listenToDownloadLinks() async {
    await _value?.evaluateJavascript(source: """
      (function() {
        if (window.__hhDownloadLinkListenerAdded) return;
        window.__hhDownloadLinkListenerAdded = true;

        function fileName(disposition) {
          if (!disposition) return null;
          var match = /filename\\*=UTF-8''([^;]+)/i.exec(disposition);
          if (match) {
            try { return decodeURIComponent(match[1]); } catch (e) {}
          }
          match = /filename="?([^";]+)"?/i.exec(disposition);
          return match ? match[1] : null;
        }

        // Capturing, so it runs before the page's own handlers.
        document.addEventListener('click', function(evt) {
          var link = evt.target && evt.target.closest ? evt.target.closest('a[download][href]') : null;
          if (!link || link.origin !== window.location.origin) return;
          evt.preventDefault();
          var url = link.href;
          var name = link.getAttribute('download') || null;
          fetch(url, {method: 'HEAD', credentials: 'same-origin'})
            .then(function(response) {
              return [fileName(response.headers.get('Content-Disposition')), response.headers.get('Content-Type')];
            })
            .catch(function() { return [null, null]; })
            .then(function(info) {
              window.flutter_inappwebview.callHandler('$_downloadLinkHandler', url, info[0] || name, info[1]);
            });
        }, true);
      })();
    """);
  }

  static void appendViewportFitCover() {
    value?.evaluateJavascript(source: """
    (function() {
      var metaTags = document.getElementsByTagName('meta');
      for (var i = 0; i < metaTags.length; i++) {
        if (metaTags[i].name.toLowerCase() === 'viewport') {
          var content = metaTags[i].content;
          if (!content.includes('viewport-fit=cover')) {
            metaTags[i].content = content + ', viewport-fit=cover';
          }
        }
      }
    })();
  """);
  }

  static Future<void> setWebViewSafeAreaPadding({required EdgeInsets safeArea}) async {
    await value?.evaluateJavascript(source: """
      (function() {
        var style = document.createElement('style');
        style.innerHTML = `
          :root {
            --hh-mobile-app-safe-area-inset-top: ${safeArea.top}px;
            --hh-mobile-app-safe-area-inset-right: ${safeArea.right}px;
            --hh-mobile-app-safe-area-inset-bottom: ${safeArea.bottom}px;
            --hh-mobile-app-safe-area-inset-left: ${safeArea.left}px;
          }
        `;
        document.head.appendChild(style);
      })();
    """);
  }

  static Future<void> listenToKeyboardFocus() async {
    await _value?.evaluateJavascript(source: """
      (function() {
        if (window.__hhKeyboardFocusListenerAdded) return;
        window.__hhKeyboardFocusListenerAdded = true;

        function scrollFocusedIntoView() {
          var target = document.activeElement;
          if (!target || typeof target.scrollIntoView !== 'function') return;
          var tag = target.tagName;
          if (tag !== 'INPUT' && tag !== 'TEXTAREA' && !target.isContentEditable) return;
          target.scrollIntoView({block: 'center', behavior: 'smooth'});
        }

        document.addEventListener('focusin', function() {
          setTimeout(scrollFocusedIntoView, 300);
        });

        if (window.visualViewport) {
          window.visualViewport.addEventListener('resize', function() {
            setTimeout(scrollFocusedIntoView, 50);
          });
        }
      })();
    """);
  }

  static void setLoginForm() {
    // Disable remember me checkbox on login and set def. value to true: check if the page is actually login page, if it is inject JS that hides element
    value!.evaluateJavascript(source: "document.querySelector('#login-rememberme').checked=true");
    value!.evaluateJavascript(source: "document.querySelector('#account-login-form > div.form-group.field-login-rememberme').style.display='none';");
  }

  /// iOS WKWebView (unlike Safari, which restores session cookies as a
  /// deliberate UX feature, and unlike Android's WebView, which never evicts
  /// them at all) discards session-only cookies (no Expires/Max-Age, e.g.
  /// PHPSESSID) the moment the app process ends. External auth (SAML/OIDC)
  /// only ever gets a session cookie from HumHub, so those logins don't
  /// survive an app restart on iOS. Re-set any such cookie for our own
  /// domain with a far-future expiry so the OS treats it as persistent.
  ///
  /// Runs on every page load (not just right after login), so the window
  /// keeps sliding forward for as long as the user keeps opening the app.
  static Future<void> persistSessionCookies(
      {required String forUrl,
      Duration renewalPeriod = const Duration(days: 90)}) async {
    if (!Platform.isIOS) return;
    final url = WebUri(forUrl);
    final cookies = await CookieManager.instance().getCookies(url: url);
    final expiresDate =
        DateTime.now().add(renewalPeriod).millisecondsSinceEpoch;
    for (final cookie in cookies) {
      if (cookie.isSessionOnly != true) continue;
      await CookieManager.instance().setCookie(
        url: url,
        name: cookie.name,
        value: cookie.value.toString(),
        domain: cookie.domain,
        path: cookie.path ?? '/',
        isSecure: cookie.isSecure,
        isHttpOnly: cookie.isHttpOnly,
        sameSite: cookie.sameSite,
        expiresDate: expiresDate,
      );
    }
  }

  static Future<GeolocationPermissionShowPromptResponse> onGeolocationPermissionsShowPrompt(
      InAppWebViewController controller, String origin) async {
    await PermissionHandler.requestPermissions(
        [permission_handler.Permission.locationWhenInUse]);
    final granted =
        await permission_handler.Permission.locationWhenInUse.isGranted;
    return GeolocationPermissionShowPromptResponse(
      origin: origin,
      allow: granted,
      retain: true,
    );
  }

  static InAppWebViewSettings settings({bool zoom = false}) {
    final userAgent = GlobalUserAgent.value;
    return InAppWebViewSettings(
      useShouldOverrideUrlLoading: true,
      useShouldInterceptFetchRequest: false,
      javaScriptEnabled: true,
      javaScriptCanOpenWindowsAutomatically: true,
      supportMultipleWindows: true,
      useHybridComposition: true,
      allowsInlineMediaPlayback: true,
      mediaPlaybackRequiresUserGesture: true,
      domStorageEnabled: true,
      supportZoom: zoom,
      userAgent: userAgent,
      applicationNameForUserAgent: GlobalPackageInfo.info.appName,
      allowFileAccessFromFileURLs: true,
      allowUniversalAccessFromFileURLs: true,
    );
  }
}
