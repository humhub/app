import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:humhub/models/global_package_info.dart';

/// User-Agent for the OAuth and API calls. HumHub shows it as the device name
/// under Security & Privacy → Devices & Access, so it names the app, OS and model,
/// e.g. `HumHub/1.4.0 (iOS 18.2; iPhone 15 Pro)`.
class OAuthUserAgent {
  static String? _value;

  static Future<String> get value async => _value ??= await _build();

  static Future<String> _build() async {
    final info = GlobalPackageInfo.info;
    final appName = info.appName.isNotEmpty ? info.appName : 'HumHub';
    final app = '$appName/${info.version}';
    try {
      final deviceInfo = DeviceInfoPlugin();
      if (Platform.isIOS) {
        final ios = await deviceInfo.iosInfo;
        return format(
            app: app, os: 'iOS ${ios.systemVersion}', model: ios.modelName);
      }
      if (Platform.isAndroid) {
        final android = await deviceInfo.androidInfo;
        return format(
            app: app,
            os: 'Android ${android.version.release}',
            model: '${android.manufacturer} ${android.model}');
      }
    } catch (_) {
      // Fall through: a missing model only makes the device name less specific.
    }
    return format(app: app, os: Platform.operatingSystem);
  }

  static String format(
      {required String app, required String os, String? model}) {
    final details = [
      os,
      if (model != null && model.trim().isNotEmpty) model.trim()
    ].join('; ');
    return '$app ($details)';
  }
}
