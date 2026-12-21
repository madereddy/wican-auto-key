import Foundation

#if canImport(AppIntents)
import AppIntents
import UIKit

/// Refuses to run while the iPhone is locked (passcode-protected data unavailable).
/// Defense in depth for iOS 16, where `authenticationPolicy` does not exist.
@available(iOS 16.0, *)
private func requireUnlockedDevice(_ action: String) async throws {
  let unlocked = await MainActor.run { UIApplication.shared.isProtectedDataAvailable }
  guard unlocked else {
    throw NSError(domain: "WicanAutoKey", code: 20, userInfo: [
      NSLocalizedDescriptionKey: "Unlock your iPhone to \(action)."
    ])
  }
}

@available(iOS 16.0, *)
private func executeNativeScriptIntent(scriptName: String, label: String) async throws -> String {
  try await withCheckedThrowingContinuation { continuation in
    WicanIosProximityBridge.shared.runScriptOneShot(
      scriptName: scriptName,
      checkVoltage: false
    ) { result in
      switch result {
      case .success(let (status, body)):
        // HTTP 200 also when the car-side interlock declined: say so, never "sent".
        let run = WicanScriptRun.classify(status: status, body: Data(body.utf8))
        switch run.kind {
        case .done:
          continuation.resume(returning: "\(label) sent to car.")
        default:
          continuation.resume(returning: run.summary(label) + ".")
        }
      case .failure(let err):
        continuation.resume(throwing: err)
      }
    }
  }
}

@available(iOS 16.0, *)
struct UnlockCarSafelyIntent: AppIntent {
  static var title: LocalizedStringResource = "Unlock Car Safely"
  static var description = IntentDescription(
    "Turns on exterior welcome lights and unlocks your car via WiCAN PRO BLE (veh_unlock_safe)."
  )
  static var openAppWhenRun: Bool = false

  /// Unlocking the car must never be possible from a locked iPhone (Siri,
  /// Lock Screen, Control Center, Action Button). Lock / lights / panic stay
  /// available while locked on purpose.
  @available(iOS 17.0, *)
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    try await requireUnlockedDevice("unlock your car")
    let msg = try await executeNativeScriptIntent(scriptName: "veh_unlock_safe", label: "Safe Unlock")
    return .result(dialog: IntentDialog(stringLiteral: msg))
  }
}

@available(iOS 16.0, *)
struct LockCarIntent: AppIntent {
  static var title: LocalizedStringResource = "Lock Car"
  static var description = IntentDescription("Locks all doors via WiCAN PRO BLE (veh_lock).")
  static var openAppWhenRun: Bool = false

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let msg = try await executeNativeScriptIntent(scriptName: "veh_lock", label: "Lock")
    return .result(dialog: IntentDialog(stringLiteral: msg))
  }
}

@available(iOS 16.0, *)
struct WelcomeLightsIntent: AppIntent {
  static var title: LocalizedStringResource = "Car Welcome Lights"
  static var description = IntentDescription("Flashes exterior headlights to light up a dark lot (veh_lights).")
  static var openAppWhenRun: Bool = false

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let msg = try await executeNativeScriptIntent(scriptName: "veh_lights", label: "Welcome Lights")
    return .result(dialog: IntentDialog(stringLiteral: msg))
  }
}

@available(iOS 16.0, *)
struct EmergencyPanicIntent: AppIntent {
  static var title: LocalizedStringResource = "Car Emergency Panic"
  static var description = IntentDescription("Triggers horn and headlight panic alarm (veh_panic).")
  static var openAppWhenRun: Bool = false

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let msg = try await executeNativeScriptIntent(scriptName: "veh_panic", label: "Emergency Panic")
    return .result(dialog: IntentDialog(stringLiteral: msg))
  }
}

/// Exposes one-tap Shortcuts for iPhone Action Button, Lock Screen, Control Center, and Siri.
@available(iOS 16.0, *)
struct WicanAppShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: UnlockCarSafelyIntent(),
      phrases: [
        "Unlock my car with \(.applicationName)",
        "Safe unlock with \(.applicationName)",
      ],
      shortTitle: "Unlock Car",
      systemImageName: "lock.open.fill"
    )
    AppShortcut(
      intent: LockCarIntent(),
      phrases: ["Lock my car with \(.applicationName)"],
      shortTitle: "Lock Car",
      systemImageName: "lock.fill"
    )
    AppShortcut(
      intent: WelcomeLightsIntent(),
      phrases: ["Turn on car lights with \(.applicationName)"],
      shortTitle: "Welcome Lights",
      systemImageName: "sun.max.fill"
    )
    AppShortcut(
      intent: EmergencyPanicIntent(),
      phrases: ["Car panic alarm with \(.applicationName)"],
      shortTitle: "Car Panic",
      systemImageName: "exclamationmark.triangle.fill"
    )
  }
}
#endif
