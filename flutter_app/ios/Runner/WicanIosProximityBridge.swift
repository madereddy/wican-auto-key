import CoreBluetooth
import Foundation
import UIKit
import UserNotifications

struct WicanNativeVehicleConfig: Codable {
  var id: String
  var name: String
  var bleDeviceId: String?
  var proximity: WicanNativeProximityConfig
}

struct WicanNativeProximityConfig: Codable {
  var enabled: Bool
  var unlockRssiDbm: Int
  var stage1WelcomeLights: Bool
  var welcomeLightsRssiDbm: Int
  var awayRssiDbm: Int
  var awayCooldownSeconds: Int
  var requiredConfirmSamples: Int
  var enableVoltageInterlock: Bool
  var runningVoltageCutoff: Double
  var requireTapConfirmation: Bool
  var unlockScriptName: String
  var welcomeLightsScriptName: String
  // Optional: configs persisted by older builds lack these keys.
  var walkAwayRelock: Bool?
  var walkAwayLockRssiDbm: Int?
  var walkAwayRelockWindowSeconds: Int?
  var lockMeInPrompt: Bool?

  var relockEnabled: Bool { walkAwayRelock ?? true }
  var lockMeInEnabled: Bool { lockMeInPrompt ?? true }
  var relockWindow: TimeInterval { TimeInterval(walkAwayRelockWindowSeconds ?? 180) }
  /// Fade threshold, kept at least 8 dB below the doorstep threshold
  /// (mirrors `WalkAwayRelockGuard.fadeThresholdDbm` in Dart).
  var relockFadeDbm: Int { min(walkAwayLockRssiDbm ?? -78, unlockRssiDbm - 8) }
}

/// Native iOS CoreBluetooth walk-up guard with State Preservation & Restoration.
///
/// Why native Swift instead of pure-Dart scanning on iPhone: iOS suspends Dart
/// isolates when locked, coalesces duplicate adverts in background scans, and
/// does not run timers while the app is suspended. The only reliable background
/// wake source is a CoreBluetooth event, so this bridge is built around one
/// rule: **while proximity is enabled there is ALWAYS either a live link or a
/// pending `connect(_:)` to the paired WiCAN PRO.** (Pending connects never time
/// out on iOS and survive app termination via State Restoration.)
///
/// Safety model (mirrors `ProximityEngine` in Dart):
/// - **Away proof:** A pending connect completes as soon as the WiCAN is in
///   range. So if a connect completes `awayCooldownSeconds` or more after the
///   last disconnect, the phone was genuinely out of BLE range for that long.
///   Only that arms the guard. Disconnects we cause ourselves are followed by an
///   immediate re-connect, so they can never fake an "away" period. Enabling
///   proximity, changing the paired WiCAN, a fresh (non-restoration) app launch
///   and a Bluetooth power cycle all restart the away clock.
/// - **Near the car while not armed:** the link is held idle (no traffic) so the
///   phone notices when the user walks out of range (supervision timeout).
/// - **Armed approach:** the link stays up and `readRSSI()` is sampled every
///   0.5 s inside a UIKit background-task window. A 3-sample moving average must
///   reach `unlockRssiDbm` on `requiredConfirmSamples` consecutive reads before
///   `veh_unlock_safe` fires (or a Tap-to-Confirm notification is posted).
///   Stage 1 welcome lights fire once per approach without ending it.
/// - **Long approaches:** a background window lasts ~30 s, so each session is
///   capped at `approachSessionSeconds`; then the link is cycled and the
///   immediate re-connect wakes the app with a fresh window. After
///   `maxApproachSessions` sessions without reaching the doorstep (user is
///   lingering nearby, e.g. the car is parked by the house) the guard disarms
///   until the user leaves BLE range again.
/// - **Walk-away relock:** after an unlock succeeds the link is already held
///   (cooldown), so `readRSSI()` is sampled for `walkAwayRelockWindowSeconds`
///   in ~20 s background sessions. If the 3-sample average fades below the
///   relock threshold on `requiredConfirmSamples` consecutive reads (she turned
///   back), `veh_lock` is sent while the WiCAN is still in range. A lock from
///   any source ends the watch. If the link drops first, a notification warns
///   that the car may still be unlocked.
/// - **Lock me in:** after an unlock a notification offers a one-tap
///   "Lock Me In" action (no device auth needed: locking is always safe).
final class WicanIosProximityBridge: NSObject {
  static let shared = WicanIosProximityBridge()

  static let restoreIdentifier = "com.local.wican.central.restore.v1"
  static let defaultsConfigKey = "wican_native_active_vehicle_v1"
  static let defaultsArmedKey = "wican_native_armed_v1"
  static let defaultsLastDisconnectKey = "wican_native_last_disconnect_v1"
  static let notifCategoryId = "WICAN_AUTO_KEY_ACTIONS"
  static let notifActionUnlock = "WICAN_ACTION_UNLOCK"
  static let notifActionPanic = "WICAN_ACTION_PANIC"
  static let notifCategoryLockMeIn = "WICAN_LOCK_ME_IN"
  static let notifActionLockMeIn = "WICAN_ACTION_LOCK_ME_IN"
  static let lockMeInNotificationId = "wican_lock_me_in"
  static let relockSessionSeconds: TimeInterval = 20

  // Tunables
  static let rssiSampleInterval: TimeInterval = 0.5
  static let approachSessionSeconds: TimeInterval = 20 // margin inside iOS's ~30 s background window
  static let maxApproachSessions = 6
  static let connectTimeoutSeconds: TimeInterval = 12
  static let httpTimeoutSeconds: TimeInterval = 15
  static let idleReleaseDelay: TimeInterval = 0.25
  static let maxConsecutiveConnectFailures = 5

  var onEvent: (([String: Any]) -> Void)?

  private var central: CBCentralManager!
  private let queue = DispatchQueue(label: "com.local.wican.ble.queue")
  private let codec = WicanBleFrameCodec()
  private let defaults = UserDefaults.standard

  private var activeConfig: WicanNativeVehicleConfig?
  private var targetPeripheral: CBPeripheral?
  private var httpOutChar: CBCharacteristic?
  private var httpInChar: CBCharacteristic?
  private var linkReady = false
  private var scanningForTarget = false
  private var consecutiveConnectFailures = 0

  // Launch / radio bookkeeping for the away clock
  private var restoredThisLaunch = false
  private var sawFirstPowerOn = false
  private var radioWasInterrupted = false

  // Walk-up approach state
  private var approachActive = false
  private var approachGeneration = 0
  private var approachSessionsWithoutUnlock = 0
  private var rssiWindow: [Int] = []
  private var doorstepHits = 0
  private var welcomeFiredThisApproach = false
  private var backgroundTask: UIBackgroundTaskIdentifier = .invalid // main thread only

  // Walk-away relock watch (after an unlock)
  private var relockDeadline: Date?
  private var relockSessionActive = false
  private var relockGeneration = 0
  private var relockWindowRssi: [Int] = []
  private var relockFadeHits = 0
  private var relockCyclingLink = false

  // One-shot commands (App Intents, notification actions, Flutter runScriptNative)
  private struct PendingOneShot {
    let scriptName: String
    let checkVoltage: Bool
    let completion: (Result<(Int, String), Error>) -> Void
  }
  private var pendingOneShots: [PendingOneShot] = []
  private var oneShotTimeout: DispatchWorkItem?

  // HTTP-over-BLE (serialized: one request in flight)
  private struct HttpJob {
    let method: String
    let path: String
    let jsonBody: [String: Any]?
    let completion: (Result<(Int, Data), Error>) -> Void
  }
  private var httpQueue: [HttpJob] = []
  private var httpBusy = false
  private var nextSeq: UInt16 = 1
  private var activeSeq: UInt16?
  private var rspStatus: Int = 0
  private var rspBody = Data()
  private var expectedCounter: UInt8 = 0
  private var creditedBytes: UInt32 = 0
  private var activeHttpHandler: ((Result<(Int, Data), Error>) -> Void)?
  private var httpTimeout: DispatchWorkItem?

  private override init() {
    super.init()
    loadPersistedConfig()
    registerNotificationCategories()
    central = CBCentralManager(
      delegate: self,
      queue: queue,
      options: [
        CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier,
        CBCentralManagerOptionShowPowerAlertKey: true,
      ]
    )
  }

  // MARK: - Persisted state

  private var armed: Bool {
    get { defaults.bool(forKey: Self.defaultsArmedKey) }
    set { defaults.set(newValue, forKey: Self.defaultsArmedKey) }
  }

  private var lastDisconnectAt: Date? {
    get {
      let t = defaults.double(forKey: Self.defaultsLastDisconnectKey)
      return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }
    set {
      if let d = newValue {
        defaults.set(d.timeIntervalSince1970, forKey: Self.defaultsLastDisconnectKey)
      } else {
        defaults.removeObject(forKey: Self.defaultsLastDisconnectKey)
      }
    }
  }

  private var proximityEnabled: Bool {
    activeConfig?.proximity.enabled == true && activeConfig?.bleDeviceId != nil
  }

  private func loadPersistedConfig() {
    guard let raw = defaults.string(forKey: Self.defaultsConfigKey),
          let data = raw.data(using: .utf8),
          let cfg = try? JSONDecoder().decode(WicanNativeVehicleConfig.self, from: data) else {
      return
    }
    activeConfig = cfg
  }

  private func persistConfig() {
    guard let cfg = activeConfig,
          let data = try? JSONEncoder().encode(cfg),
          let raw = String(data: data, encoding: .utf8) else {
      return
    }
    defaults.set(raw, forKey: Self.defaultsConfigKey)
  }

  /// Restart the away clock: the user must now be out of BLE range for a full
  /// `awayCooldownSeconds` before the guard can arm.
  private func restartAwayClock() {
    armed = false
    lastDisconnectAt = Date()
    approachSessionsWithoutUnlock = 0
  }

  // MARK: - Public API (AppDelegate MethodChannel, App Intents, notifications)

  func configure(vehicleJson: String) -> Bool {
    guard let data = vehicleJson.data(using: .utf8),
          let cfg = try? JSONDecoder().decode(WicanNativeVehicleConfig.self, from: data) else {
      return false
    }
    queue.async {
      let previous = self.activeConfig
      let deviceChanged =
        previous?.bleDeviceId?.lowercased() != cfg.bleDeviceId?.lowercased()
      let wasEnabled = previous?.proximity.enabled == true && previous?.bleDeviceId != nil

      self.activeConfig = cfg
      self.persistConfig()

      if deviceChanged {
        self.endApproach()
        self.dropLink()
        self.targetPeripheral = nil
      }

      if self.proximityEnabled {
        // Tap-to-Confirm, "Unlock Now" and "Emergency Panic" are delivered as
        // local notifications. Ask natively: permission_handler's iOS
        // notification permission is compiled out unless the Podfile defines
        // PERMISSION_NOTIFICATIONS=1, so its request never shows a prompt.
        self.requestNotificationAuthorizationIfNeeded()
        if !wasEnabled || deviceChanged {
          // Safety invariant: enabling while standing next to the car starts in
          // away-cooldown and never fires immediately.
          self.endApproach()
          self.restartAwayClock()
          self.emitStatus(
            state: "cooldownWaitingAway",
            message: "iOS guard active — walk out of Bluetooth range for \(cfg.proximity.awayCooldownSeconds)s to arm",
            rssi: nil
          )
        }
        self.connectTarget()
      } else {
        self.disarmAndRelease(message: "Proximity auto-unlock disabled")
      }
    }
    return true
  }

  /// Disables walk-up proximity and persists that, so it stays off across
  /// relaunches and CoreBluetooth state restoration.
  func stop() {
    queue.async {
      if var cfg = self.activeConfig {
        cfg.proximity.enabled = false
        self.activeConfig = cfg
        self.persistConfig()
      }
      self.disarmAndRelease(message: "Stopped iOS proximity guard")
    }
  }

  func forceArmForTesting() {
    queue.async {
      guard self.proximityEnabled else { return }
      self.armed = true
      self.approachSessionsWithoutUnlock = 0
      self.welcomeFiredThisApproach = false
      self.emitStatus(state: "armedAway", message: "Armed manually for driveway test", rssi: nil)
      if self.linkReady, let p = self.targetPeripheral {
        if !self.approachActive { self.startApproach(p) }
      } else {
        self.connectTarget()
      }
    }
  }

  func currentStatus() -> [String: Any] {
    return queue.sync {
      var result: [String: Any] = [
        "platform": "ios",
        "armedAway": armed,
        "approaching": approachActive,
        "linkReady": linkReady,
        "bluetoothState": central?.state.rawValue ?? 0,
      ]
      if let cfg = activeConfig {
        result["vehicleName"] = cfg.name
        result["enabled"] = cfg.proximity.enabled
        result["bleDeviceId"] = cfg.bleDeviceId ?? ""
      }
      return result
    }
  }

  /// One-shot native Berry script execution (App Intents, Lock Screen,
  /// notification actions). Always completes: success, HTTP error, interlock
  /// block, or a connect / request timeout.
  func runScriptOneShot(
    scriptName: String,
    checkVoltage: Bool = false,
    completion: @escaping (Result<(Int, String), Error>) -> Void
  ) {
    queue.async {
      guard self.activeConfig?.bleDeviceId != nil else {
        completion(.failure(Self.error(1, "No paired WiCAN PRO found. Open WiCAN Auto-Key to pair your car first.")))
        return
      }
      switch self.central.state {
      case .poweredOff:
        completion(.failure(Self.error(5, "Bluetooth is off.")))
        return
      case .unauthorized:
        completion(.failure(Self.error(6, "Bluetooth permission denied for WiCAN Auto-Key.")))
        return
      case .unsupported:
        completion(.failure(Self.error(7, "Bluetooth LE is not supported on this device.")))
        return
      default:
        break
      }

      self.pendingOneShots.append(
        PendingOneShot(scriptName: scriptName, checkVoltage: checkVoltage, completion: completion)
      )
      if self.linkReady {
        self.flushOneShots()
      } else {
        self.scheduleOneShotTimeout()
        // When .unknown/.resetting at cold launch, didUpdateState(.poweredOn) connects.
        if self.central.state == .poweredOn {
          self.connectTarget()
        }
      }
    }
  }

  func handleNotificationAction(actionIdentifier: String) {
    queue.async {
      guard let cfg = self.activeConfig else { return }
      if actionIdentifier == Self.notifActionUnlock {
        self.runScriptOneShot(scriptName: cfg.proximity.unlockScriptName, checkVoltage: false) { _ in }
      } else if actionIdentifier == Self.notifActionPanic {
        self.runScriptOneShot(scriptName: "veh_panic", checkVoltage: false) { _ in }
      } else if actionIdentifier == Self.notifActionLockMeIn {
        self.runScriptOneShot(scriptName: "veh_lock", checkVoltage: false) { _ in }
      }
    }
  }

  /// The Flutter UI sent a lock / unlock over its own BLE client and it
  /// succeeded: keep walk-away relock and the Lock Me In prompt in step.
  func noteLockCommand(locked: Bool) {
    queue.async {
      self.handleLockStateCommanded(locked: locked)
    }
  }

  // MARK: - Lock Me In & walk-away relock

  private func isUnlockScript(_ name: String) -> Bool {
    name == "veh_unlock" || name == "veh_unlock_safe" || name == activeConfig?.proximity.unlockScriptName
  }

  /// Runs on `queue` after any lock / unlock reached the car.
  private func handleLockStateCommanded(locked: Bool) {
    if locked {
      cancelRelockWatch()
      UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.lockMeInNotificationId])
      return
    }
    guard let cfg = activeConfig else { return }
    if cfg.proximity.lockMeInEnabled {
      postLockMeInNotification(vehicleName: cfg.name, relockOn: proximityEnabled && cfg.proximity.relockEnabled)
    }
    // A manual unlock next to the car must not leave the guard armed for an
    // instant auto-unlock; it re-arms only after a real away period.
    if proximityEnabled && armed {
      endApproach()
      armed = false
      lastDisconnectAt = Date()
    }
    startRelockWatch()
  }

  private func startRelockWatch() {
    guard proximityEnabled, let cfg = activeConfig, cfg.proximity.relockEnabled else { return }
    relockDeadline = Date().addingTimeInterval(cfg.proximity.relockWindow)
    relockFadeHits = 0
    relockWindowRssi.removeAll()
    if linkReady, let p = targetPeripheral, !approachActive {
      startRelockSession(p)
    }
    // Otherwise didUpdateNotificationState starts it once the link is ready.
  }

  private var relockWatchPending: Bool {
    guard let d = relockDeadline else { return false }
    return Date() < d
  }

  private func startRelockSession(_ peripheral: CBPeripheral) {
    guard relockWatchPending, !relockSessionActive else { return }
    relockSessionActive = true
    relockGeneration &+= 1
    let generation = relockGeneration
    beginBackgroundWindow()
    peripheral.readRSSI()
    queue.asyncAfter(deadline: .now() + Self.relockSessionSeconds) { [weak self] in
      guard let self = self, self.relockSessionActive, self.relockGeneration == generation else { return }
      self.relockSessionTimedOut()
    }
  }

  private func endRelockSession() {
    guard relockSessionActive else { return }
    relockSessionActive = false
    relockGeneration &+= 1
    if !approachActive { endBackgroundWindow() }
  }

  private func cancelRelockWatch() {
    relockDeadline = nil
    relockFadeHits = 0
    relockWindowRssi.removeAll()
    endRelockSession()
  }

  private func relockSessionTimedOut() {
    endRelockSession()
    guard relockWatchPending else {
      // Stayed near the car for the whole window (got in / drove off).
      cancelRelockWatch()
      return
    }
    // Same trick as approach sessions: cycling the link makes the immediate
    // re-connect wake us with a fresh background window. Flag it so the
    // self-initiated disconnect is not reported as "out of range".
    relockCyclingLink = true
    if let p = targetPeripheral {
      central.cancelPeripheralConnection(p)
    }
  }

  private func scheduleNextRelockRead(_ peripheral: CBPeripheral) {
    let generation = relockGeneration
    queue.asyncAfter(deadline: .now() + Self.rssiSampleInterval) { [weak self] in
      guard let self = self, self.relockSessionActive, self.relockGeneration == generation,
            peripheral.state == .connected else { return }
      peripheral.readRSSI()
    }
  }

  private func handleRelockRssi(_ peripheral: CBPeripheral, value: Int?) {
    guard let cfg = activeConfig else { return }
    guard relockWatchPending else {
      cancelRelockWatch()
      return
    }
    guard let val = value else {
      scheduleNextRelockRead(peripheral)
      return
    }
    relockWindowRssi.append(val)
    if relockWindowRssi.count > 3 { relockWindowRssi.removeFirst() }
    let avg = relockWindowRssi.reduce(0, +) / relockWindowRssi.count

    if avg <= cfg.proximity.relockFadeDbm {
      relockFadeHits += 1
    } else {
      relockFadeHits = 0
    }

    if relockFadeHits >= max(1, cfg.proximity.requiredConfirmSamples) {
      cancelRelockWatch()
      emitStatus(state: "cooldownWaitingAway", message: "Walked away from unlocked car (\(avg) dBm) — locking", rssi: val)
      executeScript(scriptName: "veh_lock", checkVoltage: false) { [weak self] res in
        guard let self = self else { return }
        switch res {
        case .success(let (status, _)) where (200..<300).contains(status):
          self.postSimpleNotification(
            id: "wican_walk_away_locked",
            title: "\(cfg.name) locked",
            body: "You walked away, so the doors were locked again."
          )
        default:
          self.postMayBeUnlockedNotification(vehicleName: cfg.name)
        }
      }
      return
    }
    scheduleNextRelockRead(peripheral)
  }

  // MARK: - Notifications (Tap-to-Confirm & Emergency Panic)

  private func registerNotificationCategories() {
    let unlockAction = UNNotificationAction(
      identifier: Self.notifActionUnlock,
      title: "Unlock Now",
      options: [.authenticationRequired]
    )
    let panicAction = UNNotificationAction(
      identifier: Self.notifActionPanic,
      title: "Emergency Panic",
      options: [.destructive]
    )
    let category = UNNotificationCategory(
      identifier: Self.notifCategoryId,
      actions: [unlockAction, panicAction],
      intentIdentifiers: [],
      options: []
    )
    let lockAction = UNNotificationAction(
      identifier: Self.notifActionLockMeIn,
      title: "Lock Me In",
      options: []
    )
    let lockCategory = UNNotificationCategory(
      identifier: Self.notifCategoryLockMeIn,
      actions: [lockAction, panicAction],
      intentIdentifiers: [],
      options: []
    )
    UNUserNotificationCenter.current().setNotificationCategories([category, lockCategory])
  }

  private func postLockMeInNotification(vehicleName: String, relockOn: Bool) {
    let content = UNMutableNotificationContent()
    content.title = "\(vehicleName) unlocked"
    content.body = relockOn
      ? "Get in, then tap Lock Me In. If you walk away instead, it relocks."
      : "Get in, then tap Lock Me In."
    content.categoryIdentifier = Self.notifCategoryLockMeIn
    // Fixed id: a newer unlock replaces the old prompt; a lock removes it.
    let req = UNNotificationRequest(identifier: Self.lockMeInNotificationId, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(req)
  }

  private func postMayBeUnlockedNotification(vehicleName: String) {
    let content = UNMutableNotificationContent()
    content.title = "\(vehicleName) may still be UNLOCKED"
    content.body = "Walk-away lock could not reach the car. Lock it when you are back in range."
    content.sound = .default
    content.categoryIdentifier = Self.notifCategoryLockMeIn
    let req = UNNotificationRequest(identifier: Self.lockMeInNotificationId, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(req)
  }

  private func postSimpleNotification(id: String, title: String, body: String) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.lockMeInNotificationId])
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
  }

  private func requestNotificationAuthorizationIfNeeded() {
    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { settings in
      guard settings.authorizationStatus == .notDetermined else { return }
      center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
        if !granted {
          self.emitStatus(
            state: "cooldownWaitingAway",
            message: "Notifications are off — Tap-to-Confirm alerts will not appear",
            rssi: nil
          )
        }
      }
    }
  }

  private func postTapToConfirmNotification(vehicleName: String, rssi: Int) {
    let content = UNMutableNotificationContent()
    content.title = "At \(vehicleName) — Tap to Unlock"
    content.body = "Doorstep signal confirmed (\(rssi) dBm). Tap Unlock Now or Panic."
    content.sound = .default
    content.categoryIdentifier = Self.notifCategoryId

    let req = UNNotificationRequest(
      identifier: "wican_tap_confirm_\(UUID().uuidString)",
      content: content,
      trigger: nil
    )
    UNUserNotificationCenter.current().add(req)
  }

  // MARK: - Connection management

  private func resolvePeripheral() -> CBPeripheral? {
    if let p = targetPeripheral { return p }
    guard central.state == .poweredOn,
          let idStr = activeConfig?.bleDeviceId,
          let uuid = UUID(uuidString: idStr) else {
      return nil
    }
    if let p = central.retrievePeripherals(withIdentifiers: [uuid]).first {
      p.delegate = self
      targetPeripheral = p
      return p
    }
    return nil
  }

  /// Ensures a live link or a pending connect exists (idempotent).
  private func connectTarget() {
    guard central.state == .poweredOn else { return }
    guard let p = resolvePeripheral() else {
      // Not yet known to this CoreBluetooth stack: find it by service UUID.
      if !scanningForTarget {
        scanningForTarget = true
        central.scanForPeripherals(withServices: [CBUUID(string: WicanBleUUID.service)], options: nil)
      }
      return
    }
    p.delegate = self
    switch p.state {
    case .connected:
      if !linkReady && httpInChar == nil {
        p.discoverServices([CBUUID(string: WicanBleUUID.service)])
      }
    case .disconnected:
      central.connect(p, options: nil)
    default:
      break // .connecting (pending connect already outstanding) or .disconnecting
    }
  }

  /// Tears down our link AND any pending connect.
  private func dropLink() {
    if scanningForTarget {
      central.stopScan()
      scanningForTarget = false
    }
    if let p = targetPeripheral {
      central.cancelPeripheralConnection(p)
    }
    resetLinkState(error: Self.error(8, "BLE link released"))
  }

  private func resetLinkState(error: Error) {
    linkReady = false
    httpOutChar = nil
    httpInChar = nil
    codec.reset()
    failAllHttp(error)
  }

  private func disarmAndRelease(message: String) {
    armed = false
    endApproach()
    cancelRelockWatch()
    if pendingOneShots.isEmpty && !httpBusy && httpQueue.isEmpty {
      dropLink()
    }
    emitStatus(state: "disarmed", message: message, rssi: nil)
  }

  /// When walk-up proximity is OFF, release the link ~250 ms after the last
  /// command so WiCAN's shared 2.4 GHz radio returns to Wi-Fi/advertising.
  /// (When proximity is ON the idle link IS the away detector; see class docs.)
  private func releaseIfIdleSoon() {
    queue.asyncAfter(deadline: .now() + Self.idleReleaseDelay) {
      guard !self.proximityEnabled,
            self.pendingOneShots.isEmpty,
            !self.httpBusy,
            self.httpQueue.isEmpty else {
        return
      }
      self.dropLink()
    }
  }

  // MARK: - One-shot commands

  private func scheduleOneShotTimeout() {
    oneShotTimeout?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self = self, !self.linkReady, !self.pendingOneShots.isEmpty else { return }
      self.failOneShots(Self.error(9, "Car not reachable over Bluetooth. Move closer and try again."))
      if !self.proximityEnabled {
        self.dropLink() // cancel the pending connect we created
      }
    }
    oneShotTimeout = work
    queue.asyncAfter(deadline: .now() + Self.connectTimeoutSeconds, execute: work)
  }

  private func failOneShots(_ error: Error) {
    let pending = pendingOneShots
    pendingOneShots.removeAll()
    pending.forEach { $0.completion(.failure(error)) }
  }

  private func flushOneShots() {
    oneShotTimeout?.cancel()
    oneShotTimeout = nil
    let pending = pendingOneShots
    pendingOneShots.removeAll()
    for job in pending {
      executeScript(scriptName: job.scriptName, checkVoltage: job.checkVoltage, completion: job.completion)
    }
  }

  // MARK: - Walk-up approach sessions

  private func startApproach(_ peripheral: CBPeripheral) {
    approachActive = true
    approachGeneration &+= 1
    let generation = approachGeneration
    rssiWindow.removeAll()
    doorstepHits = 0
    beginBackgroundWindow()
    emitStatus(state: "approaching", message: "Car in range — measuring distance", rssi: nil)
    peripheral.readRSSI()

    queue.asyncAfter(deadline: .now() + Self.approachSessionSeconds) { [weak self] in
      guard let self = self, self.approachActive, self.approachGeneration == generation else { return }
      self.approachSessionTimedOut()
    }
  }

  private func endApproach() {
    guard approachActive else { return }
    approachActive = false
    approachGeneration &+= 1
    rssiWindow.removeAll()
    doorstepHits = 0
    endBackgroundWindow()
  }

  private func approachSessionTimedOut() {
    endApproach()
    approachSessionsWithoutUnlock += 1
    if approachSessionsWithoutUnlock >= Self.maxApproachSessions {
      armed = false
      approachSessionsWithoutUnlock = 0
      emitStatus(
        state: "cooldownWaitingAway",
        message: "Stayed nearby without reaching the door — disarmed until you leave Bluetooth range",
        rssi: nil
      )
      return // keep the idle link as the away detector
    }
    emitStatus(state: "armedAway", message: "Still approaching — refreshing Bluetooth session", rssi: nil)
    // Cycle the link: didDisconnect re-issues the pending connect, which
    // completes immediately (still in range) and wakes us with a fresh window.
    // `armed` is unchanged and the short gap can never arm on its own.
    if let p = targetPeripheral {
      central.cancelPeripheralConnection(p)
    }
  }

  private func scheduleNextRssiRead(_ peripheral: CBPeripheral) {
    let generation = approachGeneration
    queue.asyncAfter(deadline: .now() + Self.rssiSampleInterval) { [weak self] in
      guard let self = self, self.approachActive, self.approachGeneration == generation,
            peripheral.state == .connected else { return }
      peripheral.readRSSI()
    }
  }

  private func fireDoorstep(avg: Int) {
    guard let cfg = activeConfig else { return }
    endApproach()
    armed = false // must leave range for a full cooldown before the next auto-unlock
    approachSessionsWithoutUnlock = 0

    if cfg.proximity.requireTapConfirmation {
      postTapToConfirmNotification(vehicleName: cfg.name, rssi: avg)
      emitStatus(state: "cooldownWaitingAway", message: "Doorstep confirmed (\(avg) dBm) — tap to unlock", rssi: avg)
    } else {
      emitStatus(state: "cooldownWaitingAway", message: "Doorstep confirmed (\(avg) dBm) — unlocking", rssi: avg)
      executeScript(
        scriptName: cfg.proximity.unlockScriptName,
        checkVoltage: cfg.proximity.enableVoltageInterlock,
        completion: nil
      )
    }
  }

  // UIApplication background tasks are touched only on the main thread.
  private func beginBackgroundWindow() {
    DispatchQueue.main.async {
      guard self.backgroundTask == .invalid else { return }
      self.backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "WiCANWalkUp") { [weak self] in
        guard let self = self, self.backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(self.backgroundTask)
        self.backgroundTask = .invalid
      }
    }
  }

  private func endBackgroundWindow() {
    DispatchQueue.main.async {
      guard self.backgroundTask != .invalid else { return }
      UIApplication.shared.endBackgroundTask(self.backgroundTask)
      self.backgroundTask = .invalid
    }
  }

  // MARK: - Status events to Flutter

  private func emitStatus(state: String, message: String, rssi: Int?) {
    var payload: [String: Any] = [
      "type": "proximity_status",
      "state": state,
      "message": message,
    ]
    if let r = rssi { payload["rssi"] = r }
    DispatchQueue.main.async { self.onEvent?(payload) }
  }

  private func emitScriptResult(script: String, ok: Bool, summary: String) {
    let payload: [String: Any] = [
      "type": "script_triggered",
      "script": script,
      "ok": ok,
      "summary": summary,
    ]
    DispatchQueue.main.async { self.onEvent?(payload) }
  }

  private static func error(_ code: Int, _ message: String) -> NSError {
    NSError(domain: "WicanAutoKey", code: code, userInfo: [NSLocalizedDescriptionKey: message])
  }

  // MARK: - Berry script execution

  private func executeScript(
    scriptName: String,
    checkVoltage: Bool,
    completion: ((Result<(Int, String), Error>) -> Void)?
  ) {
    let runAction = {
      // Synchronous on WiCAN PRO v6: answers when the script ends; 409 if busy.
      self.enqueueHttp(method: "POST", path: "/api/scripts/run", jsonBody: ["name": scriptName]) { result in
        switch result {
        case .success(let (status, data)):
          let ok = (200..<300).contains(status)
          let text = String(data: data, encoding: .utf8) ?? ""
          if ok && scriptName == "veh_lock" {
            self.handleLockStateCommanded(locked: true)
          } else if ok && self.isUnlockScript(scriptName) {
            self.handleLockStateCommanded(locked: false)
          }
          self.emitScriptResult(
            script: scriptName,
            ok: ok,
            summary: ok ? "iOS ran \(scriptName) (HTTP \(status))" : "\(scriptName) HTTP \(status)"
          )
          completion?(.success((status, text)))
        case .failure(let err):
          self.emitScriptResult(script: scriptName, ok: false, summary: "\(scriptName) failed: \(err.localizedDescription)")
          completion?(.failure(err))
        }
        self.releaseIfIdleSoon()
      }
    }

    guard checkVoltage, let cfg = activeConfig, cfg.proximity.enableVoltageInterlock else {
      runAction()
      return
    }

    // 12V battery lives at GET /api/battery ({"voltage": 13.5}); /api/status has none.
    enqueueHttp(method: "GET", path: "/api/battery", jsonBody: nil) { res in
      if case .success(let (status, data)) = res, (200..<300).contains(status),
         let vbat = WicanBleFrameCodec.extractVoltage(from: data),
         vbat >= cfg.proximity.runningVoltageCutoff {
        let msg = "Blocked \(scriptName): engine running (\(String(format: "%.1f", vbat)) V)"
        self.emitScriptResult(script: scriptName, ok: false, summary: msg)
        completion?(.failure(Self.error(10, msg)))
        self.releaseIfIdleSoon()
        return
      }
      runAction()
    }
  }

  // MARK: - HTTP-over-BLE (Protocol v2)

  private func enqueueHttp(
    method: String,
    path: String,
    jsonBody: [String: Any]?,
    completion: @escaping (Result<(Int, Data), Error>) -> Void
  ) {
    httpQueue.append(HttpJob(method: method, path: path, jsonBody: jsonBody, completion: completion))
    pumpHttp()
  }

  private func pumpHttp() {
    guard !httpBusy, !httpQueue.isEmpty else { return }
    guard linkReady, let p = targetPeripheral, let inChar = httpInChar else {
      failAllHttp(Self.error(3, "GATT FFF4 not ready"))
      return
    }
    let job = httpQueue.removeFirst()
    httpBusy = true

    let seq = nextSeq
    nextSeq = nextSeq == UInt16.max ? 1 : nextSeq + 1
    activeSeq = seq
    rspStatus = 0
    rspBody.removeAll()
    expectedCounter = 0
    creditedBytes = 0
    codec.reset()
    activeHttpHandler = job.completion

    var bodyData = Data()
    if let jsonBody = job.jsonBody, let encoded = try? JSONSerialization.data(withJSONObject: jsonBody) {
      bodyData = encoded
    }
    var headObj: [String: Any] = ["m": job.method, "p": job.path]
    if !bodyData.isEmpty {
      headObj["ct"] = "application/json"
      headObj["len"] = bodyData.count
    }
    guard let headData = try? JSONSerialization.data(withJSONObject: headObj) else {
      finishHttp(.failure(Self.error(11, "Could not encode request")))
      return
    }

    let timeout = DispatchWorkItem { [weak self] in
      guard let self = self, self.activeSeq == seq else { return }
      if let p = self.targetPeripheral, let inChar = self.httpInChar {
        self.writeFrame(peripheral: p, char: inChar, type: .abort, flags: 0, seq: seq, payload: Data())
      }
      self.finishHttp(.failure(Self.error(12, "WiCAN BLE request timed out: \(job.method) \(job.path)")))
    }
    httpTimeout = timeout
    queue.asyncAfter(deadline: .now() + Self.httpTimeoutSeconds, execute: timeout)

    writeFrame(peripheral: p, char: inChar, type: .req, flags: 0, seq: seq, payload: headData)
    if !bodyData.isEmpty {
      var offset = 0
      var counter: UInt8 = 0
      while offset < bodyData.count {
        let end = min(offset + WicanBleFrameCodec.maxFramePayload, bodyData.count)
        let isLast = end == bodyData.count
        let flags: UInt8 = ((counter & 0x0F) << 4) | (isLast ? 0x01 : 0x00)
        writeFrame(
          peripheral: p, char: inChar, type: .reqBody, flags: flags, seq: seq,
          payload: bodyData.subdata(in: offset..<end)
        )
        offset = end
        counter = (counter + 1) & 0x0F
      }
    }
  }

  private func finishHttp(_ result: Result<(Int, Data), Error>) {
    httpTimeout?.cancel()
    httpTimeout = nil
    activeSeq = nil
    let handler = activeHttpHandler
    activeHttpHandler = nil
    httpBusy = false
    handler?(result)
    pumpHttp()
  }

  private func failAllHttp(_ error: Error) {
    if activeHttpHandler != nil {
      httpTimeout?.cancel()
      httpTimeout = nil
      activeSeq = nil
      let handler = activeHttpHandler
      activeHttpHandler = nil
      httpBusy = false
      handler?(.failure(error))
    }
    let queued = httpQueue
    httpQueue.removeAll()
    queued.forEach { $0.completion(.failure(error)) }
  }

  private func writeFrame(
    peripheral: CBPeripheral,
    char: CBCharacteristic,
    type: WicanFrameType,
    flags: UInt8,
    seq: UInt16,
    payload: Data
  ) {
    let frame = WicanBleFrameCodec.encodeFrame(type: type, flags: flags, seq: seq, payload: payload)
    let maxWrite = max(20, min(490, peripheral.maximumWriteValueLength(for: .withResponse)))
    var offset = 0
    while offset < frame.count {
      let end = min(offset + maxWrite, frame.count)
      peripheral.writeValue(frame.subdata(in: offset..<end), for: char, type: .withResponse)
      offset = end
    }
  }
}

// MARK: - CBCentralManagerDelegate

extension WicanIosProximityBridge: CBCentralManagerDelegate {
  func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
    restoredThisLaunch = true
    loadPersistedConfig()
    if let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
       let p = peripherals.first {
      targetPeripheral = p
      p.delegate = self
    }
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    switch central.state {
    case .poweredOn:
      consecutiveConnectFailures = 0
      if !sawFirstPowerOn {
        sawFirstPowerOn = true
        // A normal launch (not a CoreBluetooth restoration wake) tells us nothing
        // about where the user has been: restart the away clock.
        if !restoredThisLaunch && proximityEnabled && !armed {
          lastDisconnectAt = Date()
        }
      } else if radioWasInterrupted && proximityEnabled && !armed {
        // Bluetooth was off: we could not observe range, so restart the clock.
        lastDisconnectAt = Date()
      }
      radioWasInterrupted = false
      if proximityEnabled || !pendingOneShots.isEmpty {
        connectTarget()
      }

    case .poweredOff, .resetting:
      radioWasInterrupted = true
      scanningForTarget = false
      endApproach()
      if relockDeadline != nil, let cfg = activeConfig {
        postMayBeUnlockedNotification(vehicleName: cfg.name)
      }
      cancelRelockWatch()
      resetLinkState(error: Self.error(5, "Bluetooth is off."))
      failOneShots(Self.error(5, "Bluetooth is off."))
      if proximityEnabled {
        emitStatus(state: armed ? "armedAway" : "cooldownWaitingAway", message: "Bluetooth is OFF", rssi: nil)
      }

    case .unauthorized, .unsupported:
      failOneShots(Self.error(6, "Bluetooth unavailable for WiCAN Auto-Key."))

    default:
      break
    }
  }

  func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi RSSI: NSNumber
  ) {
    guard let targetId = activeConfig?.bleDeviceId,
          peripheral.identifier.uuidString.caseInsensitiveCompare(targetId) == .orderedSame else {
      return
    }
    central.stopScan()
    scanningForTarget = false
    targetPeripheral = peripheral
    peripheral.delegate = self
    central.connect(peripheral, options: nil)
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    consecutiveConnectFailures = 0
    targetPeripheral = peripheral
    peripheral.delegate = self

    // Away proof: a pending connect completes as soon as the WiCAN is back in
    // range, so a long gap since the last disconnect means the phone really
    // was out of range for that long.
    if proximityEnabled, !armed, let cfg = activeConfig, let last = lastDisconnectAt {
      let gap = Date().timeIntervalSince(last)
      if gap >= TimeInterval(cfg.proximity.awayCooldownSeconds) {
        armed = true
        approachSessionsWithoutUnlock = 0
        welcomeFiredThisApproach = false
        emitStatus(
          state: "armedAway",
          message: "Back in range after \(Int(gap))s away — armed for walk-up",
          rssi: nil
        )
      }
    }

    linkReady = false
    httpOutChar = nil
    httpInChar = nil
    codec.reset()
    peripheral.discoverServices([CBUUID(string: WicanBleUUID.service)])
  }

  func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
    if let cbErr = error as? CBError, cbErr.code == .peerRemovedPairingInformation {
      failOneShots(Self.error(13, "WiCAN pairing changed. Forget the device in iOS Bluetooth Settings and re-pair."))
      emitStatus(
        state: "disarmed",
        message: "WiCAN pairing changed — Forget This Device in iOS Settings, then re-pair",
        rssi: nil
      )
      return
    }
    consecutiveConnectFailures += 1
    if consecutiveConnectFailures >= Self.maxConsecutiveConnectFailures {
      failOneShots(Self.error(15, "Could not connect to WiCAN PRO: \(error?.localizedDescription ?? "unknown error")"))
      emitStatus(
        state: "disarmed",
        message: "Repeated WiCAN connect failures — reopen the app or re-pair to retry",
        rssi: nil
      )
      return
    }
    if proximityEnabled || !pendingOneShots.isEmpty {
      central.connect(peripheral, options: nil)
    }
  }

  func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
    endApproach()
    endRelockSession()
    if relockCyclingLink {
      relockCyclingLink = false // our own session refresh; re-connect follows
    } else if relockWatchPending, let cfg = activeConfig {
      // Range was lost before the fade was confirmed (ran / drove the phone
      // away fast): we can no longer lock, so say so.
      cancelRelockWatch()
      postMayBeUnlockedNotification(vehicleName: cfg.name)
    }
    resetLinkState(error: Self.error(14, "BLE link lost"))
    lastDisconnectAt = Date()

    if proximityEnabled {
      if let cfg = activeConfig {
        emitStatus(
          state: armed ? "armedAway" : "cooldownWaitingAway",
          message: armed
            ? "Armed — waiting for car signal"
            : "Out of range — arms after \(cfg.proximity.awayCooldownSeconds)s away",
          rssi: nil
        )
      }
      // Always keep a pending connect outstanding: it is our only wake source.
      central.connect(peripheral, options: nil)
    } else if !pendingOneShots.isEmpty {
      central.connect(peripheral, options: nil)
    }
  }
}

// MARK: - CBPeripheralDelegate

extension WicanIosProximityBridge: CBPeripheralDelegate {
  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    guard let services = peripheral.services else { return }
    for svc in services where svc.uuid == CBUUID(string: WicanBleUUID.service) {
      peripheral.discoverCharacteristics(
        [CBUUID(string: WicanBleUUID.httpOut), CBUUID(string: WicanBleUUID.httpIn)],
        for: svc
      )
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
    guard let chars = service.characteristics else { return }
    for c in chars {
      if c.uuid == CBUUID(string: WicanBleUUID.httpOut) { httpOutChar = c }
      if c.uuid == CBUUID(string: WicanBleUUID.httpIn) { httpInChar = c }
    }
    guard let outChar = httpOutChar, httpInChar != nil else { return }
    // CoreBluetooth selects notifications on FFF3 (CREDIT flow control required).
    // First encrypted access triggers the iOS passkey prompt automatically.
    peripheral.setNotifyValue(true, for: outChar)
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
    if let error = error {
      emitStatus(
        state: armed ? "armedAway" : "cooldownWaitingAway",
        message: "WiCAN notify failed (pairing?): \(error.localizedDescription)",
        rssi: nil
      )
      failOneShots(error)
      return
    }
    guard characteristic.isNotifying else { return }
    linkReady = true

    // 1. Manual / App Intent / notification commands
    if !pendingOneShots.isEmpty {
      flushOneShots()
    }

    // 2. Walk-up guard
    if proximityEnabled {
      if relockWatchPending && !armed {
        startRelockSession(peripheral)
      } else if armed {
        if !approachActive { startApproach(peripheral) }
      } else if let cfg = activeConfig {
        emitStatus(
          state: "cooldownWaitingAway",
          message: "Near car — walk out of Bluetooth range for \(cfg.proximity.awayCooldownSeconds)s to arm",
          rssi: nil
        )
      }
    } else {
      releaseIfIdleSoon()
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
    if relockSessionActive && !approachActive {
      let v = RSSI.intValue
      handleRelockRssi(peripheral, value: (error == nil && v < 0) ? v : nil)
      return
    }
    guard approachActive, let cfg = activeConfig else { return }
    let val = RSSI.intValue
    guard error == nil, val < 0 else { // 127 = RSSI unavailable
      scheduleNextRssiRead(peripheral)
      return
    }

    rssiWindow.append(val)
    if rssiWindow.count > 3 { rssiWindow.removeFirst() }
    let avg = rssiWindow.reduce(0, +) / rssiWindow.count

    if avg >= cfg.proximity.unlockRssiDbm {
      doorstepHits += 1
    } else {
      doorstepHits = 0
    }

    if doorstepHits >= max(1, cfg.proximity.requiredConfirmSamples) {
      fireDoorstep(avg: avg)
      return
    }

    let message = doorstepHits > 0
      ? "Confirming doorstep (\(doorstepHits)/\(cfg.proximity.requiredConfirmSamples), \(avg) dBm)"
      : "Car detected (\(avg) dBm, unlock at \(cfg.proximity.unlockRssiDbm) dBm)"
    emitStatus(state: "approaching", message: message, rssi: val)

    if cfg.proximity.stage1WelcomeLights,
       !welcomeFiredThisApproach,
       avg >= cfg.proximity.welcomeLightsRssiDbm {
      welcomeFiredThisApproach = true
      // The HTTP request completes when the script ends; RSSI sampling keeps
      // running meanwhile, and a doorstep unlock queues behind it.
      executeScript(
        scriptName: cfg.proximity.welcomeLightsScriptName,
        checkVoltage: cfg.proximity.enableVoltageInterlock,
        completion: nil
      )
    }

    scheduleNextRssiRead(peripheral)
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
    guard error == nil, let data = characteristic.value else { return }
    for frame in codec.addChunk(data) {
      guard let seq = activeSeq, frame.seq == seq else { continue }

      if frame.type == WicanFrameType.rsp.rawValue {
        if let head = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any],
           let status = head["s"] as? Int {
          rspStatus = status
        }
        // A body-less response may set LAST on the RSP head itself.
        if frame.isLast {
          finishHttp(.success((rspStatus, Data())))
        }
      } else if frame.type == WicanFrameType.rspBody.rawValue {
        guard frame.counter == expectedCounter else {
          finishHttp(.failure(Self.error(4, "BLE frame counter mismatch")))
          return
        }
        expectedCounter = (expectedCounter + 1) & 0x0F
        rspBody.append(frame.payload)

        if !frame.isLast {
          // Mandatory iOS CREDIT frame every 4096 bytes while using notifications on FFF3
          let total = UInt32(rspBody.count)
          if total >= creditedBytes + 4096, let inChar = httpInChar {
            creditedBytes = total
            let creditPayload = WicanBleFrameCodec.encodeCreditPayload(totalAcceptedBytes: total)
            writeFrame(peripheral: peripheral, char: inChar, type: .credit, flags: 0, seq: frame.seq, payload: creditPayload)
          }
        } else {
          finishHttp(.success((rspStatus, rspBody)))
        }
      }
    }
  }
}
