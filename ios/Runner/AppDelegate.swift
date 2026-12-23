import UIKit
import Flutter
import Firebase

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if #available(iOS 10.0, *) {
      UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    #if DEBUG
    registerE2eHooks(engineBridge.pluginRegistry)
    #endif
  }

  #if DEBUG
  /// Lets integration_test/universal_link_test.dart deliver a universal link
  /// the way iOS does, and see whether the app stayed in front. Debug builds only.
  private func registerE2eHooks(_ registry: FlutterPluginRegistry) {
    guard let registrar = registry.registrar(forPlugin: "HumHubE2eHooks") else { return }
    let channel = FlutterMethodChannel(name: "humhub/e2e", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "continueUserActivity":
        guard let link = call.arguments as? String, let url = URL(string: link) else {
          result(FlutterError(code: "bad-args", message: "Expected a URL string", details: nil))
          return
        }
        // With scenes, iOS hands universal links to the scene delegate, not the app delegate.
        guard let scene = UIApplication.shared.connectedScenes.first,
              let delegate = scene.delegate as? UIWindowSceneDelegate else {
          result(FlutterError(code: "no-scene", message: "No connected scene", details: nil))
          return
        }
        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = url
        delegate.scene?(scene, continue: activity)
        result(true)
      case "isActive":
        result(UIApplication.shared.applicationState == .active)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
  #endif
}
