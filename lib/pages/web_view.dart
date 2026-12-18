import 'dart:async';
import 'dart:io';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_keyboard_visibility/flutter_keyboard_visibility.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:humhub/models/auth_web_view_args.dart';
import 'package:humhub/models/channel_message.dart';
import 'package:humhub/models/feature_flag.dart';
import 'package:humhub/models/hum_hub.dart';
import 'package:humhub/models/manifest.dart';
import 'package:humhub/models/remote_config.dart';
import 'package:humhub/pages/auth_web_view.dart';
import 'package:humhub/pages/opener/opener.dart';
import 'package:humhub/util/black_list_rules.dart';
import 'package:humhub/util/const.dart';
import 'package:humhub/util/crypt.dart';
import 'package:humhub/util/extensions.dart';
import 'package:humhub/util/file_download_manager.dart';
import 'package:humhub/util/file_upload_manager.dart';
import 'package:humhub/util/init_from_url.dart';
import 'package:humhub/util/loading_provider.dart';
import 'package:humhub/util/providers.dart';
import 'package:humhub/util/openers/universal_opener_controller.dart';
import 'package:humhub/util/push/provider.dart';
import 'package:humhub/util/push/register_token_plugin.dart';
import 'package:humhub/util/router.dart';
import 'package:humhub/util/unread_counts.dart';
import 'package:humhub/util/web_view_global_controller.dart';
import 'package:humhub/components/file_actions_bottom_sheet.dart';
import 'package:loggy/loggy.dart';
import 'package:humhub/util/router.dart' as m;
import 'package:url_launcher/url_launcher.dart';
import 'package:humhub/l10n/generated/app_localizations.dart';

import 'console.dart';

class WebView extends ConsumerStatefulWidget {
  const WebView({super.key});
  static const String path = '/web_view';

  @override
  WebViewAppState createState() => WebViewAppState();
}

class WebViewAppState extends ConsumerState<WebView> with RouteAware {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  late Manifest _manifest;
  late URLRequest _initialRequest;
  late PullToRefreshController _pullToRefreshController;
  HeadlessInAppWebView? _headlessWebView;
  bool _isInit = false;
  Timer? _pageIdleTimer;
  bool _pushTokenRegistered = false;
  static const _pageIdleDuration = Duration(seconds: 5);

  StreamSubscription<bool>? _keyboardSubscription;
  final KeyboardVisibilityController _keyboardVisibilityController =
      KeyboardVisibilityController();
  EdgeInsets get noKeyboardBottomPadding =>
      MediaQuery.of(context).padding.copyWith(bottom: 0);
  late EdgeInsets initKeyboardPadding = MediaQuery.of(context).padding;
  bool keyboardVisible = false;

  @override
  void initState() {
    super.initState();
    _keyboardSubscription =
        _keyboardVisibilityController.onChange.listen((bool visible) async {
      keyboardVisible = visible;
      await WebViewGlobalController.setWebViewSafeAreaPadding(
          safeArea:
              !keyboardVisible ? initKeyboardPadding : noKeyboardBottomPadding);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_isInit) {
      _initialRequest = _initRequest;
      // Opening an instance clears its count, like the app start did for the badge before. An instance that
      // sends `updateNotificationCount` replaces it with what is really unread as soon as its page has loaded.
      UnreadCounts.set(_manifest.startUrl, 0);
      logInfo('Initializing WebView with manifest: ${_manifest.name}');
      _pullToRefreshController = PullToRefreshController(
        settings: PullToRefreshSettings(
          color: HexColor(_manifest.themeColor),
        ),
        onRefresh: () async {
          WebViewGlobalController.value?.loadUrl(
              urlRequest: URLRequest(
                  url: await WebViewGlobalController.value?.getUrl(),
                  headers: ref.read(humHubProvider).customHeaders));
        },
      );
      routeObserver.subscribe(this, ModalRoute.of(context) as PageRoute);
      _isInit = true;
    }
  }

  /// Called when a route pushed on top of WebView (e.g. Settings, Console, Help,
  /// AuthWebView) is popped. Those screens lock orientation to portrait, and since
  /// popping back doesn't re-run WebView's own route builder, the lock would
  /// otherwise persist indefinitely.
  @override
  void didPopNext() {
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: HexColor(_manifest.themeColor),
      body: SafeArea(
        bottom: false,
        child: PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, result) => exitApp(context, ref),
          child: FileUploadManagerWidget(
            child: InAppWebView(
              preventGestureDelay: true,
              initialUrlRequest: _initialRequest,
              initialSettings: WebViewGlobalController.settings(),
              pullToRefreshController: _pullToRefreshController,
              shouldOverrideUrlLoading: _shouldOverrideUrlLoading,
              onWebViewCreated: _onWebViewCreated,
              shouldInterceptFetchRequest: _shouldInterceptFetchRequest,
              onCreateWindow: _onCreateWindow,
              onLoadStop: _onLoadStop,
              onLoadStart: _onLoadStart,
              onProgressChanged: _onProgressChanged,
              onReceivedError: _onReceivedError,
              onWebContentProcessDidTerminate: _onWebContentProcessDidTerminate,
              onDownloadStartRequest: _onDownloadStartRequest,
              onLongPressHitTestResult:
                  WebViewGlobalController.onLongPressHitTestResult,
              onReceivedHttpError: (controller, request, errorResponse) {
                logError(errorResponse);
              },
              onPermissionRequest: (controller, request) async {
                return PermissionResponse(
                    resources: request.resources,
                    action: PermissionResponseAction.GRANT);
              },
              onGeolocationPermissionsShowPrompt:
                  WebViewGlobalController.onGeolocationPermissionsShowPrompt,
            ),
          ),
        ),
      ),
    );
  }

  URLRequest get _initRequest {
    final args = ModalRoute.of(context)!.settings.arguments;
    String? url;
    Map<String, String> headers = ref.read(humHubProvider).customHeaders;
    if (args is Manifest) {
      _manifest = args;
    }
    if (args is UniversalOpenerController) {
      UniversalOpenerController controller = args;
      // Deferred: setInstance notifies listeners, which must not happen during build.
      unawaited(Future.microtask(
          () => ref.read(humHubProvider).setInstance(controller.humhub)));
      // The provider still holds the previous instance until then.
      headers = controller.humhub.customHeaders;
      _manifest = controller.humhub.manifest!;
      url = controller.url;
    }
    if (args == null) {
      _manifest = m.AppRouter.initParams;
    }
    if (args is ManifestWithRemoteMsg) {
      ManifestWithRemoteMsg manifestPush = args;
      _manifest = manifestPush.manifest;
      url = manifestPush.remoteMessage.data['url'];
    }
    String? payloadFromPush = InitFromUrl.usePayload();
    if (payloadFromPush != null) url = payloadFromPush;
    return URLRequest(
        url: WebUri(url ?? _manifest.startUrl), headers: headers);
  }

  bool _isAuthWebViewDestination(RemoteConfig? remoteConfig, Uri url) {
    return (remoteConfig?.whiteListedUrls == null &&
            remoteConfig?.authClientUrls == null) ||
        remoteConfig!.isTrustedUrl(url);
  }

  Future<NavigationActionPolicy?> _shouldOverrideUrlLoading(
      InAppWebViewController controller, NavigationAction action) async {
    WebViewGlobalController.ajaxSetHeaders(
        headers: ref.read(humHubProvider).customHeaders);
    WebViewGlobalController.listenToKeyboardFocus();
    WebViewGlobalController.listenToDownloadLinks();
    WebViewGlobalController.listenToLegacyGallery();
    WebViewGlobalController.appendViewportFitCover();
    await WebViewGlobalController.setWebViewSafeAreaPadding(
        safeArea:
            !keyboardVisible ? initKeyboardPadding : noKeyboardBottomPadding);

    if (WebViewGlobalController.isCommonURIScheme(
        webUri: action.request.url!)) {
      return WebViewGlobalController.handleCommonURISchemes(
          webUri: action.request.url!);
    }

    final url = action.request.url!.rawValue;

    logDebug('Navigation attempt: ${action.request.url}');

    /// First BLOCK everything that rules out as blocked.
    if (BlackListRules.check(url)) {
      logInfo('Blocked navigation to $url by blacklist rules');
      return NavigationActionPolicy.CANCEL;
    }
    // Route external main-frame URLs based on whiteListedUrls presence
    final remoteConfig = ref.read(humHubProvider).remoteConfig;
    if (!url.startsWith(_manifest.startUrl) && action.isForMainFrame) {
      if (_isAuthWebViewDestination(remoteConfig, action.request.url!.uriValue)) {
        logInfo('Whitelisted/legacy SSO URL, launching AuthWebView for $url');
        unawaited(_launchAuthWebView(action.request));
        return NavigationActionPolicy.CANCEL;
      }
      logInfo('External link detected, launching external application for $url');
      await launchUrl(action.request.url!.uriValue,
          mode: LaunchMode.externalApplication);
      return NavigationActionPolicy.CANCEL;
    }
    // 2nd Append customHeader if url is in app redirect and CANCEL the requests without custom headers
    if (WebViewGlobalController.shouldReattachCustomHeaders(action: action)) {
      Map<String, String> mergedMap = {
        ...?_initialRequest.headers,
        ...?action.request.headers
      };
      URLRequest newRequest = action.request.copyWith(headers: mergedMap);
      controller.loadUrl(urlRequest: newRequest);
      return NavigationActionPolicy.CANCEL;
    }
    return NavigationActionPolicy.ALLOW;
  }

  _onWebViewCreated(InAppWebViewController controller) async {
    LoadingProvider.of(ref).showLoading();
    _headlessWebView = HeadlessInAppWebView();
    _headlessWebView!.run();
    await controller.addWebMessageListener(
      WebMessageListener(
        jsObjectName: "flutterChannel",
        onPostMessage:
            (inMessage, sourceOrigin, isMainFrame, replyProxy) async {
          logInfo(inMessage);
          ChannelMessage message = ChannelMessage.fromJson(inMessage!.data);
          await _handleJSMessage(message, _headlessWebView!);
          logDebug('flutterChannel triggered: ${message.type}');
        },
      ),
    );
    WebViewGlobalController.addDownloadLinkHandler(
        controller, (request) => _onDownloadStartRequest(controller, request));
    WebViewGlobalController.addLegacyGalleryHandler(controller);
    WebViewGlobalController.setValue(controller);
  }

  void _scheduleTokenRegistrationCheck() {
    _pageIdleTimer?.cancel();
    _pageIdleTimer = Timer(_pageIdleDuration, () {
      if (_pushTokenRegistered) return;
      if (ref.read(humHubProvider).openerState != OpenerState.hidden) return;
      _pushTokenRegistered = true;
      unawaited(registerPushToken(ref));
    });
  }

  Future<FetchRequest?> _shouldInterceptFetchRequest(
      InAppWebViewController controller, FetchRequest request) async {
    logDebug("_shouldInterceptFetchRequest");
    request.headers?.addAll(_initialRequest.headers!);
    return request;
  }

  Future<bool?> _onCreateWindow(InAppWebViewController controller,
      CreateWindowAction createWindowAction) async {
    WebUri? urlToOpen = createWindowAction.request.url;

    if (urlToOpen == null) return Future.value(false);
    if (WebViewGlobalController.openCreateWindowInWebView(
      url: urlToOpen.rawValue,
      manifest: ref.read(humHubProvider).manifest!,
    )) {
      controller.loadUrl(urlRequest: createWindowAction.request);
      return Future.value(false);
    }

    final remoteConfig = ref.read(humHubProvider).remoteConfig;
    if (_isAuthWebViewDestination(remoteConfig, urlToOpen.uriValue)) {
      unawaited(_launchAuthWebView(createWindowAction.request));
      return Future.value(true);
    }

    if (await canLaunchUrl(urlToOpen)) {
      await launchUrl(urlToOpen, mode: LaunchMode.externalApplication);
    } else {
      logError('Could not launch $urlToOpen');
    }

    return Future.value(true);
  }

  _onLoadStop(InAppWebViewController controller, Uri? url) async {
    logDebug('Page load stopped: $url');
    if (url!.path.contains('/user/auth/login')) {
      WebViewGlobalController.setLoginForm();
    }
    WebViewGlobalController.ajaxSetHeaders(
        headers: ref.read(humHubProvider).customHeaders);
    WebViewGlobalController.listenToKeyboardFocus();
    WebViewGlobalController.listenToDownloadLinks();
    WebViewGlobalController.listenToLegacyGallery();
    WebViewGlobalController.appendViewportFitCover();
    await WebViewGlobalController.setWebViewSafeAreaPadding(
        safeArea:
            !keyboardVisible ? initKeyboardPadding : noKeyboardBottomPadding);
    unawaited(WebViewGlobalController.persistSessionCookies(
        forUrl: _manifest.startUrl));
    if (!mounted) return;
    LoadingProvider.of(ref).dismissAll();
    unawaited(uploadPendingSharedFiles(ref: ref, context: context));
    _scheduleTokenRegistrationCheck();
  }

  void _onLoadStart(InAppWebViewController controller, Uri? url) async {
    logDebug('Page load started: $url');
    _pageIdleTimer?.cancel();
    WebViewGlobalController.ajaxSetHeaders(
        headers: ref.read(humHubProvider).customHeaders);
    WebViewGlobalController.listenToKeyboardFocus();
    WebViewGlobalController.listenToDownloadLinks();
    WebViewGlobalController.listenToLegacyGallery();
    WebViewGlobalController.appendViewportFitCover();
    await WebViewGlobalController.setWebViewSafeAreaPadding(
        safeArea:
            !keyboardVisible ? initKeyboardPadding : noKeyboardBottomPadding);
  }

  _onProgressChanged(InAppWebViewController controller, int progress) {
    if (progress == 100) {
      _pullToRefreshController.endRefreshing();
      LoadingProvider.of(ref).dismissAll();
    }
  }

  void _onReceivedError(InAppWebViewController controller,
      WebResourceRequest request, WebResourceError error) {
    if (request.isForMainFrame != true) return;
    logWarning('Main-frame load error: ${error.type} ${error.description}');
    LoadingProvider.of(ref).dismissAll();
  }

  Future<void> _onWebContentProcessDidTerminate(
      InAppWebViewController controller) async {
    logWarning('WebView content process terminated, reloading');
    final url = await controller.getUrl();
    if (url == null || !url.rawValue.startsWith(_manifest.startUrl)) {
      logError(
          'Cannot reload WebView after content process termination: URL is missing or not a valid HumHub URL, restarting app');
      Keys.navigatorKey.currentState?.pushNamedAndRemoveUntil(
          OpenerPage.path, (Route<dynamic> route) => false);
      return;
    }
    controller.loadUrl(
        urlRequest: URLRequest(
            url: url, headers: ref.read(humHubProvider).customHeaders));
  }

  _concludeAuth(URLRequest request) {
    Map<String, String> mergedMap = {
      ...ref.read(humHubProvider).customHeaders,
      ...?request.headers,
    };
    WebViewGlobalController.value!
        .loadUrl(urlRequest: request.copyWith(headers: mergedMap));
  }

  Future<void> _launchAuthWebView(URLRequest request) async {
    final result = await Navigator.of(context).pushNamed(
      AuthWebView.path,
      arguments: AuthWebViewArgs(
        manifest: _manifest,
        request: request,
      ),
    );

    if (!mounted || result is! URLRequest) return;
    _concludeAuth(result);
  }

  Future<void> _handleJSMessage(
      ChannelMessage message, HeadlessInAppWebView headlessWebView) async {
    switch (message.action) {
      case ChannelAction.authClientRedirect:
        final data = message.data as AuthClientRedirectChannelData;
        data.handle(
          isSupported: FeatureFlag.supportsAuthClientRedirect,
          onIgnored: logInfo,
          onLaunchable: (request, url) async {
            if (_supportsAuthClientRedirect) {
              logInfo('Launching browser from authClientRedirect for $url');
              await launchUrl(request.url!.uriValue,
                  mode: LaunchMode.externalApplication);
              return;
            }

            logInfo('Launching AuthWebView from authClientRedirect for $url');
            unawaited(_launchAuthWebView(request));
          },
        );
        break;
      case ChannelAction.showOpener:
        logInfo('Action: showOpener');
        ref.read(humHubProvider).setOpenerState(OpenerState.shown);
        Navigator.of(context).pushNamedAndRemoveUntil(
            OpenerPage.path, (Route<dynamic> route) => false);
        break;
      case ChannelAction.hideOpener:
        logInfo('Action: hideOpener');
        ref.read(humHubProvider).setOpenerState(OpenerState.hidden);
        ref.read(humHubProvider).setHash(
              Crypt.generateRandomString(32),
            );
        break;
      case ChannelAction.registerFcmDevice:
        logInfo('Action: registerFcmDevice');
        String? token = ref.read(pushTokenProvider).value ??
            await FirebaseMessaging.instance.getTokenSafe();
        if (token != null) {
          WebViewGlobalController.ajaxPost(
            url: message.url!,
            data: '{ token: \'$token\' }',
            headers: ref.read(humHubProvider).customHeaders,
          );
        }
        break;
      case ChannelAction.updateNotificationCount:
        logInfo('Action: updateNotificationCount');
        final data = message.data as UpdateNotificationCountChannelData;
        UnreadCounts.set(_manifest.startUrl, data.count);
        break;
      case ChannelAction.nativeConsole:
        logInfo('Action: nativeConsole');
        Navigator.of(context).pushNamed(ConsolePage.routeName);
        break;
      case ChannelAction.unregisterFcmDevice:
        logInfo('Action: unregisterFcmDevice');
        String? token = ref.read(pushTokenProvider).value ??
            await FirebaseMessaging.instance.getTokenSafe();
        if (token != null) {
          WebViewGlobalController.ajaxPost(
            url: message.url!,
            data: '{ token: \'$token\' }',
            headers: ref.read(humHubProvider).customHeaders,
          );
        }
        // Sent after logout: the unread count of the previous user must not stay on the app icon.
        UnreadCounts.set(_manifest.startUrl, 0);
        break;
      case ChannelAction.fileUploadSettings:
        logInfo('Action: fileUploadSettings');
        FileUploadSettingsChannelData data =
            message.data as FileUploadSettingsChannelData;
        ref.read(humHubProvider.notifier).setFileUploadSettings(data.settings);
        uploadPendingSharedFiles(ref: ref, context: context);
        break;
      case ChannelAction.openExternal:
        logInfo('Action: openExternal');
        final raw = message.url;
        if (raw == null || raw.isEmpty) {
          return;
        }
        final uri = Uri.tryParse(raw);
        if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
          return;
        }
        await launchUrl(uri, mode: LaunchMode.externalApplication);
        break;
      case ChannelAction.none:
        logInfo('Action: none');
        break;
    }
  }

  bool get _supportsAuthClientRedirect {
    final remoteConfig = ref.read(humHubProvider).remoteConfig;
    final supportsAuthClientRedirect =
        remoteConfig?.supportsAuthClientRedirect == true;
    logDebug(
        'authClientRedirect supported by backend version: $supportsAuthClientRedirect (${remoteConfig?.appVersion ?? 'unknown'})');
    return supportsAuthClientRedirect;
  }

  Future<bool> exitApp(BuildContext context, WidgetRef ref) async {
    logInfo('Attempting to exit app');
    bool canGoBack = await WebViewGlobalController.value!.canGoBack();
    if (canGoBack) {
      logDebug('WebView can go back, navigating back');
      WebViewGlobalController.value!.goBack();
      return Future.value(false);
    } else {
      logDebug('Showing exit confirmation dialog');
      bool? exitConfirmed;
      if (context.mounted) {
        exitConfirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            shape: const RoundedRectangleBorder(
                borderRadius: BorderRadius.all(Radius.circular(10.0))),
            title:
                Text(AppLocalizations.of(context)!.web_view_exit_popup_title),
            content:
                Text(AppLocalizations.of(context)!.web_view_exit_popup_content),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(AppLocalizations.of(context)!.no),
              ),
              TextButton(
                onPressed: () {
                  ref.read(humHubProvider).openerState.isShown
                      ? Navigator.of(context).pushNamedAndRemoveUntil(
                          OpenerPage.path, (Route<dynamic> route) => false)
                      : SystemNavigator.pop();
                },
                child: Text(AppLocalizations.of(context)!.yes),
              ),
            ],
          ),
        );
      }
      return exitConfirmed ?? false;
    }
  }

  void _onDownloadStartRequest(InAppWebViewController controller,
      DownloadStartRequest downloadStartRequest) async {
    logInfo('Download started: ${downloadStartRequest.url}');
    PersistentBottomSheetController? persistentController;

    // Initialize the download progress
    double downloadProgress = 0;

    // Timer to control when to show the bottom sheet
    Timer? downloadTimer;
    bool isDone = false;

    FileDownloadManager(
      downloadStartRequest: downloadStartRequest,
      controller: controller,
      onSuccess: (File file, String filename) async {
        // Hide the bottom sheet if it is visible
        Navigator.popUntil(context, ModalRoute.withName(WebView.path));
        logInfo('Download succeeded: $filename at ${file.path}');
        isDone = true;
        FileActionsBottomSheet.show(context, file, filename);
      },
      onStart: () async {
        downloadProgress = 0;
        // Start the timer for 1 second
        downloadTimer = Timer(const Duration(seconds: 1), () {
          // Show the persistent bottom sheet if not already shown
          if (!isDone) {
            persistentController =
                _scaffoldKey.currentState!.showBottomSheet((context) {
              return Container(
                width: MediaQuery.of(context).size.width,
                height: 100,
                color: const Color(0xff313033),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        "${AppLocalizations.of(context)!.downloading}...",
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, color: Colors.white),
                      ),
                      Stack(
                        alignment: Alignment.center,
                        children: [
                          CircularProgressIndicator(
                            value: downloadProgress / 100,
                            backgroundColor: Colors.grey,
                            color: Colors.green,
                          ),
                          downloadProgress.toStringAsFixed(0) == "100"
                              ? const Icon(
                                  Icons.check,
                                  color: Colors.green,
                                  size: 25,
                                )
                              : Text(
                                  downloadProgress.toStringAsFixed(0),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white,
                                  ),
                                ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            });
          }
        });
      },
      onProgress: (progress) async {
        downloadProgress = progress;
        if (persistentController != null) {
          persistentController!.setState!(() {});
        }
      },
      onError: (er) {
        logError('Download failed: $er');
        downloadTimer?.cancel();
        if (persistentController != null) {
          Navigator.popUntil(context, ModalRoute.withName(WebView.path));
        }
        Keys.scaffoldMessengerStateKey.currentState?.showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context)!.generic_error),
          ),
        );
      },
    ).download();

    // Ensure to cancel the timer if download finishes before 1 second
    Future.delayed(const Duration(seconds: 1), () {
      if (downloadProgress >= 100) {
        downloadTimer?.cancel();
      }
    });
  }

  @override
  void dispose() {
    logInfo('Disposing WebView and controllers');
    if (_headlessWebView != null) _headlessWebView!.dispose();
    _keyboardSubscription?.cancel();
    _pageIdleTimer?.cancel();
    routeObserver.unsubscribe(this);
    super.dispose();
  }
}
