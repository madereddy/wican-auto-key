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

fileprivate func wicanError(_ code: Int, _ message: String) -> NSError {
  NSError(domain: "WicanAutoKey", code: code, userInfo: [NSLocalizedDescriptionKey: message])
}

/// Native iOS CoreBluetooth walk-up guard with State Preservation & Restoration,
/// watching EVERY paired car that has proximity enabled.
///
/// Why native Swift instead of pure-Dart scanning on iPhone: iOS suspends Dart
/// isolates when locked, coalesces duplicate adverts in background scans, and
/// does not run timers while the app is suspended. The only reliable background
/// wake source is a CoreBluetooth event, so this bridge is built around one
/// rule: **while proximity is enabled for a car there is ALWAYS either a live
/// link or a pending `connect(_:)` to that car's paired WiCAN PRO.** (Pending
/// connects never time out on iOS and survive app termination via State
/// Restoration; CoreBluetooth restores every outstanding peripheral.)
///
/// Structure: this class owns the single `CBCentralManager`, persistence, the
/// shared UIKit background-task window (ref-counted) and notifications. All
/// per-car state (link, HTTP queue, away proof, approach, relock watch) lives
/// in one `WicanVehicleLink` per vehicle id, so cars never share an away clock,
/// armed flag, RSSI window or relock watch. Everything runs on `queue`.
///
/// Safety model per car (mirrors `ProximityEngine` in Dart):
/// - **Away proof:** A pending connect completes as soon as the WiCAN is in
///   range. So if a connect completes `awayCooldownSeconds` or more after the
///   last disconnect, the phone was genuinely out of BLE range for that long.
///   Only that arms the guard. Disconnects we cause ourselves are followed by an
///   immediate re-connect, so they can never fake an "away" period. Enabling
///   proximity, changing the paired WiCAN, a fresh (non-restoration) app launch
///   and a Bluetooth power cycle all restart the away clock (per car).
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
///   "Lock Me In" action (no device auth needed: locking is always safe). The
///   notification's `userInfo["vehicleId"]` names the car the action targets.
///
/// Which car does an action without an explicit vehicle id target (App
/// Intents / Action Button / Siri)? `resolveTargetLink`: the car with the
/// freshest, strongest RSSI reading; else the only car with a live link; else
/// (several live links) the selected car if live, else the most recently
/// connected; else the selected car.
final class WicanIosProximityBridge: NSObject {
  static let shared = WicanIosProximityBridge()

  static let restoreIdentifier = "com.local.wican.central.restore.v1"
  /// Legacy single-vehicle keys (migrated once into the v2 keys below).
  static let defaultsConfigKey = "wican_native_active_vehicle_v1"
  static let defaultsArmedKey = "wican_native_armed_v1"
  static let defaultsLastDisconnectKey = "wican_native_last_disconnect_v1"
  /// Multi-vehicle keys: JSON array of configs, selected id, and per-vehicle
  /// away-proof state keyed by vehicle id.
  static let defaultsVehiclesKey = "wican_native_vehicles_v2"
  static let defaultsSelectedKey = "wican_native_selected_vehicle_v2"
  static let defaultsArmedMapKey = "wican_native_armed_v2"
  static let defaultsLastDisconnectMapKey = "wican_native_last_disconnect_v2"
  static let notifCategoryId = "WICAN_AUTO_KEY_ACTIONS"
  static let notifActionUnlock = "WICAN_ACTION_UNLOCK"
  static let notifActionPanic = "WICAN_ACTION_PANIC"
  static let notifCategoryLockMeIn = "WICAN_LOCK_ME_IN"
  static let notifActionLockMeIn = "WICAN_ACTION_LOCK_ME_IN"
  static let lockMeInNotificationPrefix = "wican_lock_me_in_"
  static let relockSessionSeconds: TimeInterval = 20

  // Tunables
  static let rssiSampleInterval: TimeInterval = 0.5
  static let approachSessionSeconds: TimeInterval = 20 // margin inside iOS's ~30 s background window
  static let maxApproachSessions = 6
  static let connectTimeoutSeconds: TimeInterval = 12
  static let httpTimeoutSeconds: TimeInterval = 15
  static let idleReleaseDelay: TimeInterval = 0.25
  static let maxConsecutiveConnectFailures = 5
  /// An RSSI reading older than this no longer counts as "strongest in range".
  static let freshRssiSeconds: TimeInterval = 20

  var onEvent: (([String: Any]) -> Void)?

  var central: CBCentralManager!
  let queue = DispatchQueue(label: "com.local.wican.ble.queue")
  let defaults = UserDefaults.standard

  /// One link per paired vehicle id (queue only).
  var links: [String: WicanVehicleLink] = [:]
  var selectedVehicleId: String?
  private var scanningForTargets = false

  // Launch / radio bookkeeping for the away clocks
  private var restoredThisLaunch = false
  private var sawFirstPowerOn = false
  private var radioWasInterrupted = false

  // Shared UIKit background window, ref-counted across cars (queue only).
  private var windowHolders = Set<String>()
  private var backgroundTask: UIBackgroundTaskIdentifier = .invalid // main thread only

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

  func isArmed(_ vehicleId: String) -> Bool {
    let map = defaults.dictionary(forKey: Self.defaultsArmedMapKey) as? [String: Bool]
    return map?[vehicleId] ?? false
  }

  func setArmed(_ vehicleId: String, _ value: Bool) {
    var map = (defaults.dictionary(forKey: Self.defaultsArmedMapKey) as? [String: Bool]) ?? [:]
    map[vehicleId] = value
    defaults.set(map, forKey: Self.defaultsArmedMapKey)
  }

  func lastDisconnect(_ vehicleId: String) -> Date? {
    let map = defaults.dictionary(forKey: Self.defaultsLastDisconnectMapKey) as? [String: Double]
    if let t = map?[vehicleId], t > 0 {
      return Date(timeIntervalSince1970: t)
    }
    return nil
  }

  func setLastDisconnect(_ vehicleId: String, _ date: Date?) {
    var map = (defaults.dictionary(forKey: Self.defaultsLastDisconnectMapKey) as? [String: Double]) ?? [:]
    if let d = date {
      map[vehicleId] = d.timeIntervalSince1970
    } else {
      map.removeValue(forKey: vehicleId)
    }
    defaults.set(map, forKey: Self.defaultsLastDisconnectMapKey)
  }

  private func clearVehicleState(_ vehicleId: String) {
    var armedMap = (defaults.dictionary(forKey: Self.defaultsArmedMapKey) as? [String: Bool]) ?? [:]
    armedMap.removeValue(forKey: vehicleId)
    defaults.set(armedMap, forKey: Self.defaultsArmedMapKey)
    setLastDisconnect(vehicleId, nil)
  }

  private func loadPersistedConfig() {
    var configs: [WicanNativeVehicleConfig] = []
    var migrated = false
    let decoder = JSONDecoder()

    if let raw = defaults.string(forKey: Self.defaultsVehiclesKey),
       let data = raw.data(using: .utf8),
       let list = try? decoder.decode([WicanNativeVehicleConfig].self, from: data) {
      configs = list
    } else if let raw = defaults.string(forKey: Self.defaultsConfigKey),
              let data = raw.data(using: .utf8),
              let cfg = try? decoder.decode(WicanNativeVehicleConfig.self, from: data) {
      // One-time migration of the single-vehicle build: carry the away-proof
      // state across so an armed car stays armed and the clock is not lost.
      configs = [cfg]
      setArmed(cfg.id, defaults.bool(forKey: Self.defaultsArmedKey))
      let legacyDisconnect = defaults.double(forKey: Self.defaultsLastDisconnectKey)
      if legacyDisconnect > 0 {
        setLastDisconnect(cfg.id, Date(timeIntervalSince1970: legacyDisconnect))
      }
      migrated = true
    }

    selectedVehicleId = defaults.string(forKey: Self.defaultsSelectedKey) ?? configs.first?.id
    for cfg in configs {
      links[cfg.id] = WicanVehicleLink(owner: self, config: cfg)
    }

    if migrated {
      persistConfig()
      defaults.removeObject(forKey: Self.defaultsConfigKey)
      defaults.removeObject(forKey: Self.defaultsArmedKey)
      defaults.removeObject(forKey: Self.defaultsLastDisconnectKey)
    }
  }

  /// Persists every paired car's config (including `enabled: false`, so a
  /// disable survives relaunch and state restoration) plus the selected id.
  func persistConfig() {
    // Stable order: keeps persisted JSON deterministic.
    let configs = links.values.map { $0.config }.sorted { $0.id < $1.id }
    if let data = try? JSONEncoder().encode(configs),
       let raw = String(data: data, encoding: .utf8) {
      defaults.set(raw, forKey: Self.defaultsVehiclesKey)
    }
    if let sel = selectedVehicleId {
      defaults.set(sel, forKey: Self.defaultsSelectedKey)
    } else {
      defaults.removeObject(forKey: Self.defaultsSelectedKey)
    }
  }

  // MARK: - Public API (AppDelegate MethodChannel, App Intents, notifications)

  /// Configures every paired car. `vehiclesJson` is a JSON array; the legacy
  /// single `vehicleJson` object is still accepted (it replaces the whole set).
  func configure(vehiclesJson: String?, vehicleJson: String?, selectedVehicleId: String?) -> Bool {
    let decoder = JSONDecoder()
    let configs: [WicanNativeVehicleConfig]
    if let raw = vehiclesJson,
       let data = raw.data(using: .utf8),
       let list = try? decoder.decode([WicanNativeVehicleConfig].self, from: data) {
      configs = list
    } else if let raw = vehicleJson,
              let data = raw.data(using: .utf8),
              let cfg = try? decoder.decode(WicanNativeVehicleConfig.self, from: data) {
      configs = [cfg]
    } else {
      return false
    }
    queue.async {
      self.applyConfigs(configs, selected: selectedVehicleId)
    }
    return true
  }

  private func applyConfigs(_ configs: [WicanNativeVehicleConfig], selected: String?) {
    let incomingIds = Set(configs.map { $0.id })

    // Cars that are no longer paired / listed.
    for id in Array(links.keys) where !incomingIds.contains(id) {
      removeLink(id)
    }

    if let sel = selected, incomingIds.contains(sel) {
      selectedVehicleId = sel
    } else if let current = selectedVehicleId, incomingIds.contains(current) {
      // keep
    } else {
      selectedVehicleId = configs.first?.id
    }

    for cfg in configs {
      if let link = links[cfg.id] {
        link.apply(cfg, isNew: false)
      } else {
        let link = WicanVehicleLink(owner: self, config: cfg)
        links[cfg.id] = link
        link.apply(cfg, isNew: true)
      }
    }
    persistConfig()
    refreshDiscoveryScan()
  }

  private func removeLink(_ vehicleId: String) {
    guard let link = links[vehicleId] else { return }
    link.teardown()
    links.removeValue(forKey: vehicleId)
    clearVehicleState(vehicleId)
    UNUserNotificationCenter.current().removeDeliveredNotifications(
      withIdentifiers: [Self.lockMeInNotificationPrefix + vehicleId]
    )
  }

  /// Disables walk-up proximity for every car and persists that, so it stays
  /// off across relaunches and CoreBluetooth state restoration.
  func stop() {
    queue.async {
      for link in Array(self.links.values) {
        link.disableAndRelease()
      }
      self.persistConfig()
      self.refreshDiscoveryScan()
    }
  }

  /// Arms one car for driveway testing (default: the selected car).
  func forceArmForTesting(vehicleId: String? = nil) {
    queue.async {
      let id = vehicleId ?? self.selectedVehicleId
      guard let id = id, let link = self.links[id] else { return }
      link.forceArm()
    }
  }

  func currentStatus() -> [String: Any] {
    return queue.sync {
      var vehicles: [[String: Any]] = []
      for link in links.values.sorted(by: { $0.vehicleId < $1.vehicleId }) {
        vehicles.append([
          "vehicleId": link.vehicleId,
          "vehicleName": link.config.name,
          "enabled": link.config.proximity.enabled,
          "bleDeviceId": link.config.bleDeviceId ?? "",
          "armedAway": link.isArmedNow,
          "approaching": link.approachActive,
          "linkReady": link.linkReady,
        ])
      }
      var result: [String: Any] = [
        "platform": "ios",
        "armedAway": links.values.contains { $0.isArmedNow },
        "approaching": links.values.contains { $0.approachActive },
        "linkReady": links.values.contains { $0.linkReady },
        "bluetoothState": central?.state.rawValue ?? 0,
        "vehicles": vehicles,
      ]
      if let sel = selectedVehicleId {
        result["selectedVehicleId"] = sel
        if let cfg = links[sel]?.config {
          result["vehicleName"] = cfg.name
          result["enabled"] = cfg.proximity.enabled
          result["bleDeviceId"] = cfg.bleDeviceId ?? ""
        }
      }
      return result
    }
  }

  /// Picks the car an action without an explicit vehicle id should target.
  /// See the class docs for the order. Runs on `queue`.
  func resolveTargetLink() -> WicanVehicleLink? {
    let candidates = links.values.filter { $0.config.bleDeviceId != nil }
    let now = Date()

    // 1. Freshest strongest RSSI (an approach / relock read in the last 20 s).
    var best: WicanVehicleLink?
    var bestRssi = Int.min
    for l in candidates where l.linkReady {
      if let t = l.lastRssiAt, let r = l.lastRssi,
         now.timeIntervalSince(t) < Self.freshRssiSeconds, r > bestRssi {
        best = l
        bestRssi = r
      }
    }
    if let b = best { return b }

    // 2. Live links only.
    let ready = candidates.filter { $0.linkReady }
    if ready.count == 1 { return ready[0] }
    if ready.count > 1 {
      if let sel = selectedVehicleId, let l = ready.first(where: { $0.vehicleId == sel }) {
        return l
      }
      return ready.max { a, b in
        (a.lastConnectedAt ?? Date.distantPast) < (b.lastConnectedAt ?? Date.distantPast)
      }
    }

    // 3. Selected car, else any paired car.
    if let sel = selectedVehicleId, let l = links[sel], l.config.bleDeviceId != nil { return l }
    return candidates.first
  }

  /// One-shot native Berry script execution (App Intents, Lock Screen,
  /// notification actions). `vehicleId` nil = best guess (`resolveTargetLink`).
  /// Always completes: success, HTTP error, interlock block, or a connect /
  /// request timeout.
  func runScriptOneShot(
    scriptName: String,
    checkVoltage: Bool = false,
    vehicleId: String? = nil,
    completion: @escaping (Result<(Int, String), Error>) -> Void
  ) {
    queue.async {
      let target: WicanVehicleLink?
      if let id = vehicleId {
        // An explicit car that is no longer paired must never fall back to another car.
        target = self.links[id]
      } else {
        target = self.resolveTargetLink()
      }
      guard let link = target, link.config.bleDeviceId != nil else {
        completion(.failure(wicanError(1, "No paired WiCAN PRO found. Open WiCAN Auto-Key to pair your car first.")))
        return
      }
      switch self.central.state {
      case .poweredOff:
        completion(.failure(wicanError(5, "Bluetooth is off.")))
        return
      case .unauthorized:
        completion(.failure(wicanError(6, "Bluetooth permission denied for WiCAN Auto-Key.")))
        return
      case .unsupported:
        completion(.failure(wicanError(7, "Bluetooth LE is not supported on this device.")))
        return
      default:
        break
      }
      link.enqueueOneShot(scriptName: scriptName, checkVoltage: checkVoltage, completion: completion)
    }
  }

  /// `userInfo["vehicleId"]` (set on every notification we post) names the car.
  func handleNotificationAction(actionIdentifier: String, userInfo: [AnyHashable: Any] = [:]) {
    let explicitId = userInfo["vehicleId"] as? String
    queue.async {
      let target: WicanVehicleLink?
      if let id = explicitId {
        target = self.links[id]
      } else {
        target = self.resolveTargetLink()
      }
      guard let link = target else { return }
      let id = link.vehicleId
      if actionIdentifier == Self.notifActionUnlock {
        self.runScriptOneShot(
          scriptName: link.config.proximity.unlockScriptName,
          checkVoltage: false,
          vehicleId: id
        ) { _ in }
      } else if actionIdentifier == Self.notifActionPanic {
        self.runScriptOneShot(scriptName: "veh_panic", checkVoltage: false, vehicleId: id) { _ in }
      } else if actionIdentifier == Self.notifActionLockMeIn {
        self.runScriptOneShot(scriptName: "veh_lock", checkVoltage: false, vehicleId: id) { _ in }
      }
    }
  }

  /// The Flutter UI sent a lock / unlock over its own BLE client and it
  /// succeeded: keep walk-away relock and the Lock Me In prompt in step.
  func noteLockCommand(locked: Bool, vehicleId: String?) {
    queue.async {
      let target: WicanVehicleLink?
      if let id = vehicleId {
        target = self.links[id]
      } else {
        target = self.resolveTargetLink()
      }
      target?.handleLockStateCommanded(locked: locked)
    }
  }

  // MARK: - Routing helpers

  func vehicleLink(for peripheral: CBPeripheral) -> WicanVehicleLink? {
    let uuid = peripheral.identifier.uuidString
    return links.values.first(where: { (l: WicanVehicleLink) -> Bool in
      guard let id = l.config.bleDeviceId else { return false }
      return id.caseInsensitiveCompare(uuid) == .orderedSame
    })
  }

  /// One discovery scan (FFF0 filter) covers every car whose peripheral is not
  /// yet known to this CoreBluetooth stack.
  func refreshDiscoveryScan() {
    guard let central = central, central.state == .poweredOn else { return }
    let need = links.values.contains { $0.needsDiscovery() }
    if need && !scanningForTargets {
      scanningForTargets = true
      central.scanForPeripherals(withServices: [CBUUID(string: WicanBleUUID.service)], options: nil)
    } else if !need && scanningForTargets {
      central.stopScan()
      scanningForTargets = false
    }
  }

  // MARK: - Shared background window (ref-counted)

  func holdBackgroundWindow(_ key: String) {
    windowHolders.insert(key)
    DispatchQueue.main.async {
      guard self.backgroundTask == .invalid else { return }
      self.backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "WiCANWalkUp") { [weak self] in
        guard let self = self, self.backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(self.backgroundTask)
        self.backgroundTask = .invalid
      }
    }
  }

  func releaseBackgroundWindow(_ key: String) {
    guard windowHolders.remove(key) != nil, windowHolders.isEmpty else { return }
    DispatchQueue.main.async {
      guard self.backgroundTask != .invalid else { return }
      UIApplication.shared.endBackgroundTask(self.backgroundTask)
      self.backgroundTask = .invalid
    }
  }

  // MARK: - Notifications (Tap-to-Confirm, Lock Me In & Emergency Panic)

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

  func postLockMeInNotification(vehicleId: String, vehicleName: String, relockOn: Bool) {
    let content = UNMutableNotificationContent()
    content.title = "\(vehicleName) unlocked"
    content.body = relockOn
      ? "Get in, then tap Lock Me In. If you walk away instead, it relocks."
      : "Get in, then tap Lock Me In."
    content.categoryIdentifier = Self.notifCategoryLockMeIn
    content.userInfo = ["vehicleId": vehicleId]
    // Fixed id per car: a newer unlock replaces the old prompt; a lock removes it.
    let req = UNNotificationRequest(
      identifier: Self.lockMeInNotificationPrefix + vehicleId,
      content: content,
      trigger: nil
    )
    UNUserNotificationCenter.current().add(req)
  }

  func postMayBeUnlockedNotification(vehicleId: String, vehicleName: String) {
    let content = UNMutableNotificationContent()
    content.title = "\(vehicleName) may still be UNLOCKED"
    content.body = "Walk-away lock could not reach the car. Lock it when you are back in range."
    content.sound = .default
    content.categoryIdentifier = Self.notifCategoryLockMeIn
    content.userInfo = ["vehicleId": vehicleId]
    let req = UNNotificationRequest(
      identifier: Self.lockMeInNotificationPrefix + vehicleId,
      content: content,
      trigger: nil
    )
    UNUserNotificationCenter.current().add(req)
  }

  func postSimpleNotification(vehicleId: String, id: String, title: String, body: String) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.userInfo = ["vehicleId": vehicleId]
    UNUserNotificationCenter.current().removeDeliveredNotifications(
      withIdentifiers: [Self.lockMeInNotificationPrefix + vehicleId]
    )
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
  }

  func removeLockMeInNotification(vehicleId: String) {
    UNUserNotificationCenter.current().removeDeliveredNotifications(
      withIdentifiers: [Self.lockMeInNotificationPrefix + vehicleId]
    )
  }

  func requestNotificationAuthorizationIfNeeded() {
    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { settings in
      guard settings.authorizationStatus == .notDetermined else { return }
      center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
        if !granted {
          self.emitStatus(
            vehicleId: nil,
            state: "cooldownWaitingAway",
            message: "Notifications are off — Tap-to-Confirm alerts will not appear",
            rssi: nil
          )
        }
      }
    }
  }

  func postTapToConfirmNotification(vehicleId: String, vehicleName: String, rssi: Int) {
    let content = UNMutableNotificationContent()
    content.title = "At \(vehicleName) — Tap to Unlock"
    content.body = "Doorstep signal confirmed (\(rssi) dBm). Tap Unlock Now or Panic."
    content.sound = .default
    content.categoryIdentifier = Self.notifCategoryId
    content.userInfo = ["vehicleId": vehicleId]

    let req = UNNotificationRequest(
      identifier: "wican_tap_confirm_\(UUID().uuidString)",
      content: content,
      trigger: nil
    )
    UNUserNotificationCenter.current().add(req)
  }

  // MARK: - Status events to Flutter (every event carries `vehicleId`)

  func emitStatus(vehicleId: String?, state: String, message: String, rssi: Int?) {
    var payload: [String: Any] = [
      "type": "proximity_status",
      "state": state,
      "message": message,
    ]
    if let id = vehicleId { payload["vehicleId"] = id }
    if let r = rssi { payload["rssi"] = r }
    DispatchQueue.main.async { self.onEvent?(payload) }
  }

  func emitScriptResult(vehicleId: String, script: String, ok: Bool, summary: String, lockState: Bool? = nil) {
    var payload: [String: Any] = [
      "type": "script_triggered",
      "vehicleId": vehicleId,
      "script": script,
      "ok": ok,
      "summary": summary,
    ]
    // What was recorded natively; the dashboard mirrors it, never re-derives it.
    if let locked = lockState { payload["lockState"] = locked ? "locked" : "unlocked" }
    DispatchQueue.main.async { self.onEvent?(payload) }
  }
}

// MARK: - CBCentralManagerDelegate

extension WicanIosProximityBridge: CBCentralManagerDelegate {
  func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
    restoredThisLaunch = true
    // Configs were already loaded in init(); re-attach every restored peripheral
    // to the car it belongs to.
    if let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] {
      for p in peripherals {
        if let link = vehicleLink(for: p) {
          link.cbPeripheral = p
          p.delegate = link
        }
      }
    }
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    switch central.state {
    case .poweredOn:
      let firstPowerOn = !sawFirstPowerOn
      sawFirstPowerOn = true
      let interrupted = radioWasInterrupted
      radioWasInterrupted = false
      for link in links.values {
        link.consecutiveConnectFailures = 0
        if firstPowerOn {
          // A normal launch (not a CoreBluetooth restoration wake) tells us nothing
          // about where the user has been: restart every car's away clock.
          if !restoredThisLaunch && link.proximityEnabled && !link.isArmedNow {
            link.markDisconnectedNow()
          }
        } else if interrupted && link.proximityEnabled && !link.isArmedNow {
          // Bluetooth was off: we could not observe range, so restart the clock.
          link.markDisconnectedNow()
        }
        if link.wantsConnection {
          link.connectTarget()
        }
      }
      refreshDiscoveryScan()

    case .poweredOff, .resetting:
      radioWasInterrupted = true
      scanningForTargets = false
      for link in links.values {
        link.handleRadioOff()
      }

    case .unauthorized, .unsupported:
      for link in links.values {
        link.failOneShots(wicanError(6, "Bluetooth unavailable for WiCAN Auto-Key."))
      }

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
    guard let link = vehicleLink(for: peripheral) else { return }
    link.cbPeripheral = peripheral
    peripheral.delegate = link
    central.connect(peripheral, options: nil)
    // Stops the scan once no car is still waiting to be discovered.
    refreshDiscoveryScan()
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    guard let link = vehicleLink(for: peripheral) else {
      // Not (or no longer) one of our cars: do not hold the link.
      central.cancelPeripheralConnection(peripheral)
      return
    }
    link.handleDidConnect(peripheral)
  }

  func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
    vehicleLink(for: peripheral)?.handleDidFailToConnect(peripheral, error: error)
  }

  func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
    vehicleLink(for: peripheral)?.handleDidDisconnect(peripheral)
  }
}

// MARK: - Per-vehicle link, guard and HTTP-over-BLE state

/// Everything that belongs to ONE paired car: its peripheral and GATT link,
/// away-proof state (persisted per vehicle id by the owner), approach session,
/// walk-away relock watch, one-shot commands and the HTTP-over-BLE queue.
/// All methods run on `owner.queue`.
final class WicanVehicleLink: NSObject {
  unowned let owner: WicanIosProximityBridge
  var config: WicanNativeVehicleConfig
  private let codec = WicanBleFrameCodec()

  var cbPeripheral: CBPeripheral?
  private var httpOutChar: CBCharacteristic?
  private var httpInChar: CBCharacteristic?
  private(set) var linkReady = false
  var consecutiveConnectFailures = 0

  // Last RSSI reading + connect time (used to pick a target for intents).
  private(set) var lastRssi: Int?
  private(set) var lastRssiAt: Date?
  private(set) var lastConnectedAt: Date?

  // Walk-up approach state
  private(set) var approachActive = false
  private var approachGeneration = 0
  private var approachSessionsWithoutUnlock = 0
  private var rssiWindow: [Int] = []
  private var doorstepHits = 0
  private var welcomeFiredThisApproach = false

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
  /// The active request's frames were all written: from then on the WiCAN may
  /// have acted, so a failure is "answer lost", not "not sent".
  private var activeSent = false
  private var activeLabel = ""
  private var nextSeq: UInt16 = 1
  private var activeSeq: UInt16?
  private var rspStatus: Int = 0
  private var rspHeadSeen = false
  private var rspAdvertisedLen = -1
  private var rspBody = Data()
  /// The app only reads small JSON answers (a script run is at most 4 KB).
  private static let maxResponseBytes = 1024 * 1024
  private var expectedCounter: UInt8 = 0
  private var creditedBytes: UInt32 = 0
  private var activeHttpHandler: ((Result<(Int, Data), Error>) -> Void)?
  private var httpTimeout: DispatchWorkItem?

  init(owner: WicanIosProximityBridge, config: WicanNativeVehicleConfig) {
    self.owner = owner
    self.config = config
    super.init()
  }

  private var queue: DispatchQueue { owner.queue }
  private var central: CBCentralManager { owner.central }
  var vehicleId: String { config.id }

  var proximityEnabled: Bool {
    config.proximity.enabled && config.bleDeviceId != nil
  }

  /// Guard wants a link / pending connect: proximity on, or a command waiting.
  var wantsConnection: Bool {
    proximityEnabled || !pendingOneShots.isEmpty
  }

  // Persisted per vehicle id (see owner).
  private var armed: Bool {
    get { owner.isArmed(vehicleId) }
    set { owner.setArmed(vehicleId, newValue) }
  }

  private var lastDisconnectAt: Date? {
    get { owner.lastDisconnect(vehicleId) }
    set { owner.setLastDisconnect(vehicleId, newValue) }
  }

  var isArmedNow: Bool { armed }

  /// Restart the away clock without touching anything else.
  func markDisconnectedNow() {
    lastDisconnectAt = Date()
  }

  /// Restart the away clock: the user must now be out of BLE range for a full
  /// `awayCooldownSeconds` before this car's guard can arm.
  private func restartAwayClock() {
    armed = false
    lastDisconnectAt = Date()
    approachSessionsWithoutUnlock = 0
  }

  private var relockWindowKey: String { "\(vehicleId).relock" }
  private var approachWindowKey: String { "\(vehicleId).approach" }

  private func emitStatus(state: String, message: String, rssi: Int?) {
    owner.emitStatus(vehicleId: vehicleId, state: state, message: message, rssi: rssi)
  }

  private func emitScriptResult(script: String, ok: Bool, summary: String, lockState: Bool? = nil) {
    owner.emitScriptResult(vehicleId: vehicleId, script: script, ok: ok, summary: summary, lockState: lockState)
  }

  // MARK: Configuration

  func apply(_ cfg: WicanNativeVehicleConfig, isNew: Bool) {
    let previous: WicanNativeVehicleConfig? = isNew ? nil : config
    let deviceChanged =
      previous?.bleDeviceId?.lowercased() != cfg.bleDeviceId?.lowercased()
    let wasEnabled = previous?.proximity.enabled == true && previous?.bleDeviceId != nil

    config = cfg

    if deviceChanged {
      endApproach()
      cancelRelockWatch()
      dropLink()
      cbPeripheral = nil
    }

    if proximityEnabled {
      // Tap-to-Confirm, "Unlock Now" and "Emergency Panic" are delivered as
      // local notifications. Ask natively: permission_handler's iOS
      // notification permission is compiled out unless the Podfile defines
      // PERMISSION_NOTIFICATIONS=1, so its request never shows a prompt.
      owner.requestNotificationAuthorizationIfNeeded()
      if !wasEnabled || deviceChanged {
        // Safety invariant: enabling while standing next to the car starts in
        // away-cooldown and never fires immediately.
        endApproach()
        restartAwayClock()
        emitStatus(
          state: "cooldownWaitingAway",
          message: "iOS guard active — walk out of Bluetooth range for \(cfg.proximity.awayCooldownSeconds)s to arm",
          rssi: nil
        )
      }
      connectTarget()
    } else {
      disarmAndRelease(message: "Proximity auto-unlock disabled")
    }
  }

  /// Persisted-config disable (stop): keeps the config so intents still work.
  func disableAndRelease() {
    config.proximity.enabled = false
    disarmAndRelease(message: "Stopped iOS proximity guard")
  }

  /// This car is no longer paired / listed: release everything.
  func teardown() {
    endApproach()
    cancelRelockWatch()
    failOneShots(wicanError(8, "BLE link released"))
    dropLink()
    cbPeripheral = nil
  }

  func forceArm() {
    guard proximityEnabled else { return }
    armed = true
    approachSessionsWithoutUnlock = 0
    welcomeFiredThisApproach = false
    emitStatus(state: "armedAway", message: "Armed manually for driveway test", rssi: nil)
    if linkReady, let p = cbPeripheral {
      if !approachActive { startApproach(p) }
    } else {
      connectTarget()
    }
  }

  // MARK: Lock Me In & walk-away relock

  private func isUnlockScript(_ name: String) -> Bool {
    name == "veh_unlock" || name == "veh_unlock_safe" || name == "veh_probe_driver_door"
      || name == config.proximity.unlockScriptName
  }

  /// Runs on `queue` after any lock / unlock reached the car.
  func handleLockStateCommanded(locked: Bool) {
    if locked {
      cancelRelockWatch()
      owner.removeLockMeInNotification(vehicleId: vehicleId)
      return
    }
    let cfg = config
    if cfg.proximity.lockMeInEnabled {
      owner.postLockMeInNotification(
        vehicleId: vehicleId,
        vehicleName: cfg.name,
        relockOn: proximityEnabled && cfg.proximity.relockEnabled
      )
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
    guard proximityEnabled, config.proximity.relockEnabled else { return }
    relockDeadline = Date().addingTimeInterval(config.proximity.relockWindow)
    relockFadeHits = 0
    relockWindowRssi.removeAll()
    if linkReady, let p = cbPeripheral, !approachActive {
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
    owner.holdBackgroundWindow(relockWindowKey)
    peripheral.readRSSI()
    queue.asyncAfter(deadline: .now() + WicanIosProximityBridge.relockSessionSeconds) { [weak self] in
      guard let self = self, self.relockSessionActive, self.relockGeneration == generation else { return }
      self.relockSessionTimedOut()
    }
  }

  private func endRelockSession() {
    guard relockSessionActive else { return }
    relockSessionActive = false
    relockGeneration &+= 1
    owner.releaseBackgroundWindow(relockWindowKey)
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
    if let p = cbPeripheral {
      central.cancelPeripheralConnection(p)
    }
  }

  private func scheduleNextRelockRead(_ peripheral: CBPeripheral) {
    let generation = relockGeneration
    queue.asyncAfter(deadline: .now() + WicanIosProximityBridge.rssiSampleInterval) { [weak self] in
      guard let self = self, self.relockSessionActive, self.relockGeneration == generation,
            peripheral.state == .connected else { return }
      peripheral.readRSSI()
    }
  }

  private func handleRelockRssi(_ peripheral: CBPeripheral, value: Int?) {
    guard relockWatchPending else {
      cancelRelockWatch()
      return
    }
    guard let val = value else {
      scheduleNextRelockRead(peripheral)
      return
    }
    let cfg = config
    relockWindowRssi.append(val)
    if relockWindowRssi.count > 3 { relockWindowRssi.removeFirst() }
    let avg = relockWindowRssi.reduce(0, +) / relockWindowRssi.count

    if avg <= cfg.proximity.relockFadeDbm {
      relockFadeHits += 1
    } else {
      relockFadeHits = 0
    }

    if relockFadeHits >= max(1, cfg.proximity.requiredConfirmSamples) {
      cancelRelockWatch() // one shot per unlock
      emitStatus(state: "cooldownWaitingAway", message: "Walked away from unlocked car (\(avg) dBm) — locking", rssi: val)
      let vid = vehicleId
      executeScript(scriptName: "veh_lock", checkVoltage: false) { [weak self] res in
        guard let self = self else { return }
        switch res {
        case .success(let (status, body))
          where WicanScriptRun.classify(status: status, body: Data(body.utf8)).kind == .done:
          self.owner.postSimpleNotification(
            vehicleId: vid,
            id: "wican_walk_away_locked_\(vid)",
            title: "\(cfg.name) locked",
            body: "You walked away, so the doors were locked again."
          )
        default:
          self.owner.postMayBeUnlockedNotification(vehicleId: vid, vehicleName: cfg.name)
        }
      }
      return
    }
    scheduleNextRelockRead(peripheral)
  }

  // MARK: Connection management

  func resolvePeripheral() -> CBPeripheral? {
    if let p = cbPeripheral { return p }
    guard central.state == .poweredOn,
          let idStr = config.bleDeviceId,
          let uuid = UUID(uuidString: idStr) else {
      return nil
    }
    if let p = central.retrievePeripherals(withIdentifiers: [uuid]).first {
      p.delegate = self
      cbPeripheral = p
      return p
    }
    return nil
  }

  /// True when this car wants a link but its peripheral is not yet known to
  /// CoreBluetooth (a discovery scan is needed).
  func needsDiscovery() -> Bool {
    guard wantsConnection, let idStr = config.bleDeviceId, UUID(uuidString: idStr) != nil else {
      return false
    }
    return resolvePeripheral() == nil
  }

  /// Ensures a live link or a pending connect exists (idempotent).
  func connectTarget() {
    guard central.state == .poweredOn else { return }
    guard let p = resolvePeripheral() else {
      // Not yet known to this CoreBluetooth stack: find it by service UUID.
      owner.refreshDiscoveryScan()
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
    if let p = cbPeripheral {
      central.cancelPeripheralConnection(p)
    }
    resetLinkState(error: wicanError(8, "BLE link released"))
    owner.refreshDiscoveryScan()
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
    queue.asyncAfter(deadline: .now() + WicanIosProximityBridge.idleReleaseDelay) { [weak self] in
      guard let self = self else { return }
      guard !self.proximityEnabled,
            self.pendingOneShots.isEmpty,
            !self.httpBusy,
            self.httpQueue.isEmpty else {
        return
      }
      self.dropLink()
    }
  }

  // MARK: Central callbacks routed here by the owner

  func handleRadioOff() {
    endApproach()
    if relockDeadline != nil {
      owner.postMayBeUnlockedNotification(vehicleId: vehicleId, vehicleName: config.name)
    }
    cancelRelockWatch()
    resetLinkState(error: wicanError(5, "Bluetooth is off."))
    failOneShots(wicanError(5, "Bluetooth is off."))
    if proximityEnabled {
      emitStatus(state: armed ? "armedAway" : "cooldownWaitingAway", message: "Bluetooth is OFF", rssi: nil)
    }
  }

  func handleDidConnect(_ connected: CBPeripheral) {
    consecutiveConnectFailures = 0
    cbPeripheral = connected
    connected.delegate = self

    // Away proof: a pending connect completes as soon as the WiCAN is back in
    // range, so a long gap since the last disconnect means the phone really
    // was out of range for that long.
    if proximityEnabled, !armed, let last = lastDisconnectAt {
      let gap = Date().timeIntervalSince(last)
      if gap >= TimeInterval(config.proximity.awayCooldownSeconds) {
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
    connected.discoverServices([CBUUID(string: WicanBleUUID.service)])
  }

  func handleDidFailToConnect(_ failed: CBPeripheral, error: Error?) {
    if let cbErr = error as? CBError, cbErr.code == .peerRemovedPairingInformation {
      failOneShots(wicanError(13, "WiCAN pairing changed. Forget the device in iOS Bluetooth Settings and re-pair."))
      emitStatus(
        state: "disarmed",
        message: "WiCAN pairing changed — Forget This Device in iOS Settings, then re-pair",
        rssi: nil
      )
      return
    }
    consecutiveConnectFailures += 1
    if consecutiveConnectFailures >= WicanIosProximityBridge.maxConsecutiveConnectFailures {
      failOneShots(wicanError(15, "Could not connect to WiCAN PRO: \(error?.localizedDescription ?? "unknown error")"))
      emitStatus(
        state: "disarmed",
        message: "Repeated WiCAN connect failures — reopen the app or re-pair to retry",
        rssi: nil
      )
      return
    }
    if wantsConnection {
      central.connect(failed, options: nil)
    }
  }

  func handleDidDisconnect(_ gone: CBPeripheral) {
    endApproach()
    endRelockSession()
    if relockCyclingLink {
      relockCyclingLink = false // our own session refresh; re-connect follows
    } else if relockWatchPending {
      // Range was lost before the fade was confirmed (ran / drove the phone
      // away fast): we can no longer lock, so say so.
      cancelRelockWatch()
      owner.postMayBeUnlockedNotification(vehicleId: vehicleId, vehicleName: config.name)
    }
    resetLinkState(error: wicanError(14, "BLE link lost"))
    lastDisconnectAt = Date()

    if proximityEnabled {
      emitStatus(
        state: armed ? "armedAway" : "cooldownWaitingAway",
        message: armed
          ? "Armed — waiting for car signal"
          : "Out of range — arms after \(config.proximity.awayCooldownSeconds)s away",
        rssi: nil
      )
      // Always keep a pending connect outstanding: it is our only wake source.
      central.connect(gone, options: nil)
    } else if !pendingOneShots.isEmpty {
      central.connect(gone, options: nil)
    }
  }

  // MARK: One-shot commands

  func enqueueOneShot(
    scriptName: String,
    checkVoltage: Bool,
    completion: @escaping (Result<(Int, String), Error>) -> Void
  ) {
    pendingOneShots.append(
      PendingOneShot(scriptName: scriptName, checkVoltage: checkVoltage, completion: completion)
    )
    if linkReady {
      flushOneShots()
    } else {
      scheduleOneShotTimeout()
      // When .unknown/.resetting at cold launch, didUpdateState(.poweredOn) connects.
      if central.state == .poweredOn {
        connectTarget()
      }
    }
  }

  private func scheduleOneShotTimeout() {
    oneShotTimeout?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self = self, !self.linkReady, !self.pendingOneShots.isEmpty else { return }
      self.failOneShots(wicanError(9, "Car not reachable over Bluetooth. Move closer and try again."))
      if !self.proximityEnabled {
        self.dropLink() // cancel the pending connect we created
      }
    }
    oneShotTimeout = work
    queue.asyncAfter(deadline: .now() + WicanIosProximityBridge.connectTimeoutSeconds, execute: work)
  }

  func failOneShots(_ error: Error) {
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

  // MARK: Walk-up approach sessions

  private func startApproach(_ peripheral: CBPeripheral) {
    approachActive = true
    approachGeneration &+= 1
    let generation = approachGeneration
    rssiWindow.removeAll()
    doorstepHits = 0
    owner.holdBackgroundWindow(approachWindowKey)
    emitStatus(state: "approaching", message: "Car in range — measuring distance", rssi: nil)
    peripheral.readRSSI()

    queue.asyncAfter(deadline: .now() + WicanIosProximityBridge.approachSessionSeconds) { [weak self] in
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
    owner.releaseBackgroundWindow(approachWindowKey)
  }

  private func approachSessionTimedOut() {
    endApproach()
    approachSessionsWithoutUnlock += 1
    if approachSessionsWithoutUnlock >= WicanIosProximityBridge.maxApproachSessions {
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
    if let p = cbPeripheral {
      central.cancelPeripheralConnection(p)
    }
  }

  private func scheduleNextRssiRead(_ peripheral: CBPeripheral) {
    let generation = approachGeneration
    queue.asyncAfter(deadline: .now() + WicanIosProximityBridge.rssiSampleInterval) { [weak self] in
      guard let self = self, self.approachActive, self.approachGeneration == generation,
            peripheral.state == .connected else { return }
      peripheral.readRSSI()
    }
  }

  private func fireDoorstep(avg: Int) {
    let cfg = config
    endApproach()
    armed = false // must leave range for a full cooldown before the next auto-unlock
    approachSessionsWithoutUnlock = 0

    if cfg.proximity.requireTapConfirmation {
      owner.postTapToConfirmNotification(vehicleId: vehicleId, vehicleName: cfg.name, rssi: avg)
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

  // MARK: Berry script execution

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
          // HTTP 200 also when the script declined (BLOCKED): read its log.
          let run = WicanScriptRun.classify(status: status, body: data)
          let ok = run.kind == .done
          let text = String(data: data, encoding: .utf8) ?? ""
          let locked = WicanScriptRun.lockStateAfter(
            isLock: scriptName == "veh_lock",
            isUnlock: self.isUnlockScript(scriptName),
            kind: run.kind
          )
          if let locked = locked {
            self.handleLockStateCommanded(locked: locked)
          }
          self.emitScriptResult(
            script: scriptName,
            ok: ok,
            summary: ok ? "iOS ran \(scriptName) (HTTP \(status))" : run.summary(scriptName),
            lockState: locked
          )
          completion?(.success((status, text)))
        case .failure(let err) where WicanScriptRun.isAnswerLost(err):
          // Sent, answer lost: an unlock may have opened the car, so it is
          // recorded as one (Lock Me In + walk-away relock); a lock is not.
          let run = WicanScriptRun.answerLost(err)
          let locked = WicanScriptRun.lockStateAfter(
            isLock: scriptName == "veh_lock",
            isUnlock: self.isUnlockScript(scriptName),
            kind: run.kind
          )
          if let locked = locked {
            self.handleLockStateCommanded(locked: locked)
          }
          self.emitScriptResult(script: scriptName, ok: false, summary: run.summary(scriptName), lockState: locked)
          completion?(.failure(err))
        case .failure(let err):
          self.emitScriptResult(script: scriptName, ok: false, summary: "\(scriptName) failed: \(err.localizedDescription)")
          completion?(.failure(err))
        }
        self.releaseIfIdleSoon()
      }
    }

    let cfg = config
    guard checkVoltage, cfg.proximity.enableVoltageInterlock else {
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
        completion?(.failure(wicanError(10, msg)))
        self.releaseIfIdleSoon()
        return
      }
      runAction()
    }
  }

  // MARK: HTTP-over-BLE (Protocol v2)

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
    guard linkReady, let p = cbPeripheral, let inChar = httpInChar else {
      failAllHttp(wicanError(3, "GATT FFF4 not ready"))
      return
    }
    let job = httpQueue.removeFirst()
    httpBusy = true

    let seq = nextSeq
    nextSeq = nextSeq == UInt16.max ? 1 : nextSeq + 1
    activeSeq = seq
    rspStatus = 0
    rspHeadSeen = false
    rspAdvertisedLen = -1
    rspBody.removeAll()
    expectedCounter = 0
    creditedBytes = 0
    codec.reset()
    activeHttpHandler = job.completion
    activeSent = false
    activeLabel = "\(job.method) \(job.path)"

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
      finishHttp(.failure(wicanError(11, "Could not encode request")))
      return
    }

    let timeout = DispatchWorkItem { [weak self] in
      guard let self = self, self.activeSeq == seq else { return }
      if let p = self.cbPeripheral, let inChar = self.httpInChar {
        self.writeFrame(peripheral: p, char: inChar, type: .abort, flags: 0, seq: seq, payload: Data())
      }
      self.finishHttp(.failure(wicanError(12, "WiCAN BLE request timed out: \(job.method) \(job.path)")))
    }
    httpTimeout = timeout
    queue.asyncAfter(deadline: .now() + WicanIosProximityBridge.httpTimeoutSeconds, execute: timeout)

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
    activeSent = true
  }

  /// A failure of a request that was fully sent becomes "answer lost".
  private func activeFailure(_ error: Error) -> Error {
    guard activeSent, !WicanScriptRun.isAnswerLost(error) else { return error }
    return wicanError(
      WicanScriptRun.answerLostErrorCode,
      "No answer from the WiCAN after \(activeLabel) was sent (\(error.localizedDescription)). The car may have acted: check it."
    )
  }

  private func finishHttp(_ result: Result<(Int, Data), Error>) {
    httpTimeout?.cancel()
    httpTimeout = nil
    activeSeq = nil
    let handler = activeHttpHandler
    activeHttpHandler = nil
    httpBusy = false
    var outcome = result
    if case .failure(let err) = result { outcome = .failure(activeFailure(err)) }
    activeSent = false
    handler?(outcome)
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
      let activeError = activeFailure(error)
      activeSent = false
      handler?(.failure(activeError))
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

// MARK: - CBPeripheralDelegate (one delegate per car)

extension WicanVehicleLink: CBPeripheralDelegate {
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
    lastConnectedAt = Date()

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
      } else {
        emitStatus(
          state: "cooldownWaitingAway",
          message: "Near car — walk out of Bluetooth range for \(config.proximity.awayCooldownSeconds)s to arm",
          rssi: nil
        )
      }
    } else {
      releaseIfIdleSoon()
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
    let val = RSSI.intValue
    let valid = (error == nil && val < 0) // 127 = RSSI unavailable
    if valid {
      lastRssi = val
      lastRssiAt = Date()
    }

    if relockSessionActive && !approachActive {
      handleRelockRssi(peripheral, value: valid ? val : nil)
      return
    }
    guard approachActive else { return }
    let cfg = config
    guard valid else {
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
        guard !rspHeadSeen else {
          // One head per exchange: a second could swap the status of a body.
          finishHttp(.failure(wicanError(4, "Duplicate RSP head")))
          return
        }
        rspHeadSeen = true
        if let head = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any] {
          if let status = head["s"] as? Int { rspStatus = status }
          if let len = head["len"] as? Int { rspAdvertisedLen = len }
        }
        // A body-less response may set LAST on the RSP head itself.
        if frame.isLast {
          finishHttp(.success((rspStatus, Data())))
        }
      } else if frame.type == WicanFrameType.rspBody.rawValue {
        guard rspHeadSeen else {
          finishHttp(.failure(wicanError(4, "RSP_BODY before RSP head")))
          return
        }
        guard frame.counter == expectedCounter else {
          finishHttp(.failure(wicanError(4, "BLE frame counter mismatch")))
          return
        }
        expectedCounter = (expectedCounter + 1) & 0x0F
        guard rspBody.count + frame.payload.count <= Self.maxResponseBytes else {
          finishHttp(.failure(wicanError(4, "Response body too large")))
          return
        }
        rspBody.append(frame.payload)

        if !frame.isLast {
          // Mandatory iOS CREDIT frame every 4096 bytes while using notifications on FFF3
          let total = UInt32(rspBody.count)
          if total >= creditedBytes + 4096, let inChar = httpInChar {
            creditedBytes = total
            let creditPayload = WicanBleFrameCodec.encodeCreditPayload(totalAcceptedBytes: total)
            writeFrame(peripheral: peripheral, char: inChar, type: .credit, flags: 0, seq: frame.seq, payload: creditPayload)
          }
        } else if rspAdvertisedLen > 0 && rspBody.count < rspAdvertisedLen {
          // WiCAN ends a stalled download with LAST and fewer bytes than len.
          finishHttp(.failure(wicanError(4, "Truncated response: \(rspBody.count) of \(rspAdvertisedLen) bytes")))
        } else {
          finishHttp(.success((rspStatus, rspBody)))
        }
      }
    }
  }
}
