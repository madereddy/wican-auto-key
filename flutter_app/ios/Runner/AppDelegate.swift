import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterStreamHandler {
  private let methodChannelName = "com.local.wican/ios_proximity"
  private let eventChannelName = "com.local.wican/ios_proximity_events"
  private var eventSink: FlutterEventSink?
  private var channelsAttached = false

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    UNUserNotificationCenter.current().delegate = self

    // Initialize native CoreBluetooth bridge immediately so iOS State Restoration works on wake
    let bridge = WicanIosProximityBridge.shared
    bridge.onEvent = { [weak self] payload in
      self?.eventSink?(payload)
    }

    if let controller = window?.rootViewController as? FlutterViewController {
      attachChannels(to: controller)
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// Idempotent channel registration called from either AppDelegate or SceneDelegate (UIScene).
  func attachChannels(to controller: FlutterViewController) {
    guard !channelsAttached else { return }
    channelsAttached = true

    let bridge = WicanIosProximityBridge.shared
    let methodChannel = FlutterMethodChannel(
      name: methodChannelName,
      binaryMessenger: controller.binaryMessenger
    )
    methodChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "configureProximity":
        guard let args = call.arguments as? [String: Any],
              let vehicleJson = args["vehicleJson"] as? String else {
          result(FlutterError(code: "BAD_ARGS", message: "Missing vehicleJson", details: nil))
          return
        }
        result(bridge.configure(vehicleJson: vehicleJson))

      case "stopProximity":
        bridge.stop()
        result(true)

      case "forceArmForTesting":
        bridge.forceArmForTesting()
        result(true)

      case "getStatus":
        result(bridge.currentStatus())

      case "noteLockCommand":
        guard let args = call.arguments as? [String: Any],
              let locked = args["locked"] as? Bool else {
          result(FlutterError(code: "BAD_ARGS", message: "Missing locked", details: nil))
          return
        }
        bridge.noteLockCommand(locked: locked)
        result(true)

      case "runScriptNative":
        guard let args = call.arguments as? [String: Any],
              let scriptName = args["scriptName"] as? String else {
          result(FlutterError(code: "BAD_ARGS", message: "Missing scriptName", details: nil))
          return
        }
        let checkVoltage = (args["checkVoltage"] as? Bool) ?? false
        bridge.runScriptOneShot(scriptName: scriptName, checkVoltage: checkVoltage) { res in
          DispatchQueue.main.async {
            switch res {
            case .success(let (status, body)):
              result(["statusCode": status, "body": body])
            case .failure(let err):
              result(FlutterError(code: "BLE_ERR", message: err.localizedDescription, details: nil))
            }
          }
        }

      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let eventChannel = FlutterEventChannel(
      name: eventChannelName,
      binaryMessenger: controller.binaryMessenger
    )
    eventChannel.setStreamHandler(self)
  }

  // MARK: - FlutterStreamHandler

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    self.eventSink = nil
    return nil
  }

  // MARK: - UNUserNotificationCenterDelegate (Tap-to-Confirm & Panic Buttons)

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    WicanIosProximityBridge.shared.handleNotificationAction(actionIdentifier: response.actionIdentifier)
    completionHandler()
  }
}
