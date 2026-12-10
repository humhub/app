import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:humhub/components/app_lock_gate.dart';
import 'package:humhub/flavored/models/humhub.f.dart';
import 'package:humhub/flavored/util/intent_plugin.f.dart';
import 'package:humhub/flavored/util/router.f.dart';
import 'package:humhub/models/remote_config.dart';
import 'package:humhub/util/const.dart';
import 'package:humhub/util/loading_provider.dart';
import 'package:humhub/util/notifications/plugin.dart';
import 'package:humhub/util/override_locale.dart';
import 'package:humhub/util/push/push_plugin.dart';
import 'package:humhub/util/storage_service.dart';
import 'package:humhub/l10n/generated/app_localizations.dart';

import 'components/connectivity_wrapper.dart';

class FlavoredApp extends ConsumerStatefulWidget {
  const FlavoredApp({super.key});

  @override
  FlavoredAppState createState() => FlavoredAppState();
}

class FlavoredAppState extends ConsumerState<FlavoredApp> {
  @override
  Widget build(BuildContext context) {
    ref.watch(humHubFRemoteConfigProvider);
    SecureStorageService.clearSecureStorageOnReinstall();
    return LoadingProvider(
      child: IntentPluginF(
        child: NotificationPlugin(
          child: PushPlugin(
            child: OverrideLocale(
              builder: (overrideLocale) => Builder(
                builder: (context) => MaterialApp(
                  scaffoldMessengerKey: Keys.scaffoldMessengerStateKey,
                  navigatorObservers: [routeObserver],
                  debugShowCheckedModeBanner: false,
                  initialRoute: '/',
                  routes: RouterF.routes,
                  localizationsDelegates:
                      AppLocalizations.localizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  navigatorKey: Keys.navigatorKey,
                  builder: (context, child) => AppLockGate(
                    child: ConnectivityWrapper(
                      onResumed: () => ref.invalidate(humHubFRemoteConfigProvider),
                      child: child!,
                    ),
                  ),
                  theme: ThemeData(
                    fontFamily: 'OpenSans',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final humHubFProvider = Provider<HumHubF>((ref) {
  return HumHubF();
});

final humHubFRemoteConfigProvider = FutureProvider<RemoteConfig?>((ref) async {
  final instance = ref.read(humHubFProvider);
  return RemoteConfig.get(instance.manifest, instance.customHeaders);
});
