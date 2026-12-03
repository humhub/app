import UIKit
import Flutter
import Firebase

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if #available(iOS 10.0, *) {
      UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate
    }
    GeneratedPluginRegistrant.register(with: self)
    #if DEBUG
    registerE2eHooks()
    #endif
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  #if DEBUG
  /// Lets integration_test/universal_link_test.dart deliver a universal link
  /// the way iOS does, and see whether the app stayed in front. Debug builds only.
  private func registerE2eHooks() {
    guard let registrar = registrar(forPlugin: "HumHubE2eHooks") else { return }
    let channel = FlutterMethodChannel(name: "humhub/e2e", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "continueUserActivity":
        guard let self, let link = call.arguments as? String, let url = URL(string: link) else {
          result(FlutterError(code: "bad-args", message: "Expected a URL string", details: nil))
          return
        }
        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = url
        result(self.application(UIApplication.shared, continue: activity, restorationHandler: { _ in }))
      case "isActive":
        result(UIApplication.shared.applicationState == .active)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
  #endif
}
