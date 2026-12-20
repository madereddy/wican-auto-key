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
        // `vehiclesJson` = JSON array of every paired car (multi-car guard);
        // the legacy single `vehicleJson` object is still accepted.
        guard let args = call.arguments as? [String: Any] else {
          result(FlutterError(code: "BAD_ARGS", message: "Missing arguments", details: nil))
          return
        }
        let vehiclesJson = args["vehiclesJson"] as? String
        let vehicleJson = args["vehicleJson"] as? String
        guard vehiclesJson != nil || vehicleJson != nil else {
          result(FlutterError(code: "BAD_ARGS", message: "Missing vehiclesJson", details: nil))
          return
        }
        let selectedId = args["selectedVehicleId"] as? String
        result(bridge.configure(
          vehiclesJson: vehiclesJson,
          vehicleJson: vehicleJson,
          selectedVehicleId: selectedId
        ))

      case "stopProximity":
        bridge.stop()
        result(true)

      case "forceArmForTesting":
        let forceArgs = call.arguments as? [String: Any]
        bridge.forceArmForTesting(vehicleId: forceArgs?["vehicleId"] as? String)
        result(true)

      case "getStatus":
        result(bridge.currentStatus())

      case "noteLockCommand":
        guard let args = call.arguments as? [String: Any],
              let locked = args["locked"] as? Bool else {
          result(FlutterError(code: "BAD_ARGS", message: "Missing locked", details: nil))
          return
        }
        bridge.noteLockCommand(locked: locked, vehicleId: args["vehicleId"] as? String)
        result(true)

      case "runScriptNative":
        guard let args = call.arguments as? [String: Any],
              let scriptName = args["scriptName"] as? String else {
          result(FlutterError(code: "BAD_ARGS", message: "Missing scriptName", details: nil))
          return
        }
        let checkVoltage = (args["checkVoltage"] as? Bool) ?? false
        let targetVehicleId = args["vehicleId"] as? String
        bridge.runScriptOneShot(
          scriptName: scriptName,
          checkVoltage: checkVoltage,
          vehicleId: targetVehicleId
        ) { res in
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
    // The posting code puts the car's id in userInfo["vehicleId"], so each
    // Unlock / Lock Me In / Panic button acts on the car it was shown for.
    WicanIosProximityBridge.shared.handleNotificationAction(
      actionIdentifier: response.actionIdentifier,
      userInfo: response.notification.request.content.userInfo
    )
    completionHandler()
  }
}
