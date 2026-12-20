import CoreBluetooth
import Foundation
import UserNotifications

struct WicanNativeVehicleConfig: Codable {
  let id: String
  let name: String
  let bleDeviceId: String?
  let proximity: WicanNativeProximityConfig
}

struct WicanNativeProximityConfig: Codable {
  let enabled: Bool
  let unlockRssiDbm: Int
  let stage1WelcomeLights: Bool
  let welcomeLightsRssiDbm: Int
  let awayRssiDbm: Int
  let awayCooldownSeconds: Int
  let requiredConfirmSamples: Int
  let enableVoltageInterlock: Bool
  let runningVoltageCutoff: Double
  let requireTapConfirmation: Bool
  let unlockScriptName: String
  let welcomeLightsScriptName: String
}

/// Native iOS CoreBluetooth central manager with State Preservation & Restoration.
///
/// Why native Swift instead of pure-Dart scanning on iPhone:
/// - iOS suspends Dart isolates when locked and ignores `AllowDuplicatesKey` in background scans.
/// - `CBCentralManagerOptionRestoreIdentifierKey` + a pending `connect(_:)` lets iOS wake
///   this Swift singleton when the paired WiCAN PRO comes back into range, sample `readRSSI()`
///   within Apple's ~10s background budget, check the 12V voltage interlock, and fire
///   `veh_unlock_safe` (or post a Tap-to-Confirm notification) with mandatory CREDIT flow control.
final class WicanIosProximityBridge: NSObject {
  static let shared = WicanIosProximityBridge()

  static let restoreIdentifier = "com.local.wican.central.restore.v1"
  static let defaultsConfigKey = "wican_native_active_vehicle_v1"
  static let notifCategoryId = "WICAN_AUTO_KEY_ACTIONS"
  static let notifActionUnlock = "WICAN_ACTION_UNLOCK"
  static let notifActionPanic = "WICAN_ACTION_PANIC"

  var onEvent: (([String: Any]) -> Void)?

  private var central: CBCentralManager!
  private let queue = DispatchQueue(label: "com.local.wican.ble.queue")
  private let codec = WicanBleFrameCodec()

  private var activeConfig: WicanNativeVehicleConfig?
  private var targetPeripheral: CBPeripheral?
  private var httpOutChar: CBCharacteristic?
  private var httpInChar: CBCharacteristic?

  // Safety state machine
  private var isArmedAway: Bool = false
  private var awaySince: Date?
  private var rssiSamples: [Int] = []
  private var pendingScriptOverride: String?
  private var pendingVoltageCheck: Bool = true
  private var pendingCompletion: ((Result<(Int, String), Error>) -> Void)?

  // Active HTTP-over-BLE transaction state
  private var nextSeq: UInt16 = 1
  private var activeSeq: UInt16?
  private var rspStatus: Int = 0
  private var rspBody = Data()
  private var expectedCounter: UInt8 = 0
  private var creditedBytes: UInt32 = 0
  private var activeHttpHandler: ((Result<(Int, Data), Error>) -> Void)?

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

  // MARK: - Public API (Called by AppDelegate MethodChannel & App Intents)

  func configure(vehicleJson: String) -> Bool {
    guard let data = vehicleJson.data(using: .utf8),
          let cfg = try? JSONDecoder().decode(WicanNativeVehicleConfig.self, from: data) else {
      return false
    }
    queue.async {
      self.activeConfig = cfg
      UserDefaults.standard.set(vehicleJson, forKey: Self.defaultsConfigKey)
      // Safety invariant: enabling proximity starts in away-cooldown (never fires immediately).
      self.isArmedAway = false
      self.awaySince = nil
      self.rssiSamples.removeAll()

      if cfg.proximity.enabled, cfg.bleDeviceId != nil {
        self.armPendingReconnectIfPossible()
        self.emitStatus(state: "cooldownWaitingAway", message: "iOS CoreBluetooth guard active", rssi: nil)
      } else {
        self.cancelActiveConnection()
        self.emitStatus(state: "disarmed", message: "Proximity auto-unlock disabled", rssi: nil)
      }
    }
    return true
  }

  func stop() {
    queue.async {
      self.isArmedAway = false
      self.cancelActiveConnection()
      self.emitStatus(state: "disarmed", message: "Stopped iOS proximity guard", rssi: nil)
    }
  }

  func forceArmForTesting() {
    queue.async {
      self.isArmedAway = true
      self.rssiSamples.removeAll()
      self.armPendingReconnectIfPossible()
      self.emitStatus(state: "armedAway", message: "Armed manually for driveway test", rssi: nil)
    }
  }

  func currentStatus() -> [String: Any] {
    var result: [String: Any] = [
      "platform": "ios",
      "armedAway": isArmedAway,
      "bluetoothState": central?.state.rawValue ?? 0,
    ]
    if let cfg = activeConfig {
      result["vehicleName"] = cfg.name
      result["enabled"] = cfg.proximity.enabled
      result["bleDeviceId"] = cfg.bleDeviceId ?? ""
    }
    return result
  }

  /// One-shot native Berry script execution (used by iOS App Intents, Lock Screen, and Notification actions).
  func runScriptOneShot(
    scriptName: String,
    checkVoltage: Bool = false,
    completion: @escaping (Result<(Int, String), Error>) -> Void
  ) {
    queue.async {
      guard let cfg = self.activeConfig, let idStr = cfg.bleDeviceId, let uuid = UUID(uuidString: idStr) else {
        completion(.failure(NSError(domain: "WicanAutoKey", code: 1, userInfo: [
          NSLocalizedDescriptionKey: "No paired WiCAN PRO found. Open WiCAN Auto-Key to pair your car first."
        ])))
        return
      }
      self.pendingScriptOverride = scriptName
      self.pendingVoltageCheck = checkVoltage
      self.pendingCompletion = completion

      let peripherals = self.central.retrievePeripherals(withIdentifiers: [uuid])
      if let p = peripherals.first {
        self.targetPeripheral = p
        p.delegate = self
        self.central.connect(p, options: nil)
      } else {
        completion(.failure(NSError(domain: "WicanAutoKey", code: 2, userInfo: [
          NSLocalizedDescriptionKey: "Paired WiCAN PRO peripheral unavailable to CoreBluetooth."
        ])))
      }
    }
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
    UNUserNotificationCenter.current().setNotificationCategories([category])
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

  func handleNotificationAction(actionIdentifier: String) {
    guard let cfg = activeConfig else { return }
    if actionIdentifier == Self.notifActionUnlock {
      runScriptOneShot(scriptName: cfg.proximity.unlockScriptName, checkVoltage: false) { _ in }
    } else if actionIdentifier == Self.notifActionPanic {
      runScriptOneShot(scriptName: "veh_panic", checkVoltage: false) { _ in }
    }
  }

  // MARK: - Internal Connection & Protocol v2 Helpers

  private func loadPersistedConfig() {
    guard let raw = UserDefaults.standard.string(forKey: Self.defaultsConfigKey),
          let data = raw.data(using: .utf8),
          let cfg = try? JSONDecoder().decode(WicanNativeVehicleConfig.self, from: data) else {
      return
    }
    activeConfig = cfg
  }

  private func armPendingReconnectIfPossible() {
    guard central.state == .poweredOn,
          let cfg = activeConfig,
          cfg.proximity.enabled,
          let idStr = cfg.bleDeviceId,
          let uuid = UUID(uuidString: idStr) else {
      return
    }
    let retrieved = central.retrievePeripherals(withIdentifiers: [uuid])
    if let p = retrieved.first {
      targetPeripheral = p
      p.delegate = self
      // Pending connect wakes the app automatically when the car returns to BLE range
      central.connect(p, options: nil)
    } else {
      central.scanForPeripherals(
        withServices: [CBUUID(string: WicanBleUUID.service)],
        options: nil
      )
    }
  }

  private func cancelActiveConnection() {
    central?.stopScan()
    if let p = targetPeripheral {
      central?.cancelPeripheralConnection(p)
    }
    httpOutChar = nil
    httpInChar = nil
    codec.reset()
  }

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

  private func sendHttpRequest(
    method: String,
    path: String,
    jsonBody: [String: Any]? = nil,
    completion: @escaping (Result<(Int, Data), Error>) -> Void
  ) {
    guard let p = targetPeripheral, let inChar = httpInChar else {
      completion(.failure(NSError(domain: "WicanAutoKey", code: 3, userInfo: [
        NSLocalizedDescriptionKey: "GATT FFF4 not ready"
      ])))
      return
    }

    let seq = nextSeq
    nextSeq = nextSeq == UInt16.max ? 1 : nextSeq + 1
    activeSeq = seq
    rspStatus = 0
    rspBody.removeAll()
    expectedCounter = 0
    creditedBytes = 0
    activeHttpHandler = completion

    var bodyData = Data()
    if let jsonBody = jsonBody, let encoded = try? JSONSerialization.data(withJSONObject: jsonBody) {
      bodyData = encoded
    }

    var headObj: [String: Any] = ["m": method, "p": path]
    if !bodyData.isEmpty {
      headObj["ct"] = "application/json"
      headObj["len"] = bodyData.count
    }
    guard let headData = try? JSONSerialization.data(withJSONObject: headObj) else { return }

    writeFrame(peripheral: p, char: inChar, type: .req, flags: 0, seq: seq, payload: headData)
    if !bodyData.isEmpty {
      writeFrame(peripheral: p, char: inChar, type: .reqBody, flags: 0x01, seq: seq, payload: bodyData)
    }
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
      let chunk = Data(frame[offset..<end])
      peripheral.writeValue(chunk, for: char, type: .withResponse)
      offset = end
    }
  }

  private func executeWithOptionalVoltageGate(scriptName: String, checkVoltage: Bool) {
    let runAction = {
      self.sendHttpRequest(
        method: "POST",
        path: "/api/scripts/run",
        jsonBody: ["name": scriptName]
      ) { result in
        switch result {
        case .success(let (status, data)):
          let ok = (200..<300).contains(status)
          let text = String(data: data, encoding: .utf8) ?? ""
          self.emitScriptResult(
            script: scriptName,
            ok: ok,
            summary: ok ? "iOS ran \(scriptName) (HTTP \(status))" : "\(scriptName) HTTP \(status)"
          )
          self.pendingCompletion?(.success((status, text)))
        case .failure(let err):
          self.emitStatus(state: "cooldownWaitingAway", message: "Script error: \(err.localizedDescription)", rssi: nil)
          self.pendingCompletion?(.failure(err))
        }
        self.pendingCompletion = nil
        self.pendingScriptOverride = nil
        self.isArmedAway = false
        self.awaySince = nil

        // Always release BLE quickly (~250ms) so WiCAN returns to Wi-Fi / advertising
        self.queue.asyncAfter(deadline: .now() + 0.25) {
          self.cancelActiveConnection()
        }
      }
    }

    guard checkVoltage, let cfg = activeConfig, cfg.proximity.enableVoltageInterlock else {
      runAction()
      return
    }

    sendHttpRequest(method: "GET", path: "/api/status") { res in
      if case .success(let (status, data)) = res, (200..<300).contains(status),
         let vbat = WicanBleFrameCodec.extractVoltage(from: data),
         vbat >= cfg.proximity.runningVoltageCutoff {
        self.emitStatus(
          state: "cooldownWaitingAway",
          message: "Blocked \(scriptName): engine running (\(String(format: "%.1f", vbat)) V)",
          rssi: nil
        )
        self.cancelActiveConnection()
        return
      }
      runAction()
    }
  }
}

// MARK: - CBCentralManagerDelegate

extension WicanIosProximityBridge: CBCentralManagerDelegate {
  func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
    loadPersistedConfig()
    if let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
       let p = peripherals.first {
      targetPeripheral = p
      p.delegate = self
    }
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    if central.state == .poweredOn, activeConfig?.proximity.enabled == true {
      armPendingReconnectIfPossible()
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
    targetPeripheral = peripheral
    peripheral.delegate = self
    central.connect(peripheral, options: nil)
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    codec.reset()
    rssiSamples.removeAll()
    peripheral.discoverServices([CBUUID(string: WicanBleUUID.service)])
  }

  func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
    httpOutChar = nil
    httpInChar = nil
    awaySince = Date()
    // Re-arm away state once disconnected & away for configured cooldown
    if let cfg = activeConfig, cfg.proximity.enabled {
      let cooldown = TimeInterval(cfg.proximity.awayCooldownSeconds)
      queue.asyncAfter(deadline: .now() + cooldown) {
        if self.httpInChar == nil && self.activeConfig?.proximity.enabled == true {
          self.isArmedAway = true
          self.emitStatus(state: "armedAway", message: "Away cooldown complete — iOS armed", rssi: nil)
          self.armPendingReconnectIfPossible()
        }
      }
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
    // CoreBluetooth automatically selects notifications on FFF3
    peripheral.setNotifyValue(true, for: outChar)
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
    guard error == nil, characteristic.isNotifying else { return }

    // 1. One-shot manual / App Intent / Notification trigger
    if let overrideScript = pendingScriptOverride {
      executeWithOptionalVoltageGate(scriptName: overrideScript, checkVoltage: pendingVoltageCheck)
      return
    }

    // 2. Background walk-up trigger: measure close-range RSSI before unlocking
    guard let cfg = activeConfig, cfg.proximity.enabled, isArmedAway else {
      cancelActiveConnection()
      return
    }
    peripheral.readRSSI()
  }

  func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
    guard error == nil, let cfg = activeConfig else {
      cancelActiveConnection()
      return
    }
    let val = RSSI.intValue
    rssiSamples.append(val)
    let avg = rssiSamples.reduce(0, +) / rssiSamples.count
    emitStatus(state: "approaching", message: "iOS doorstep check (\(avg) dBm)", rssi: val)

    if rssiSamples.count < min(cfg.proximity.requiredConfirmSamples, 3) {
      queue.asyncAfter(deadline: .now() + 0.6) {
        peripheral.readRSSI()
      }
      return
    }

    if avg >= cfg.proximity.unlockRssiDbm {
      if cfg.proximity.requireTapConfirmation {
        postTapToConfirmNotification(vehicleName: cfg.name, rssi: avg)
        isArmedAway = false
        cancelActiveConnection()
      } else {
        executeWithOptionalVoltageGate(
          scriptName: cfg.proximity.unlockScriptName,
          checkVoltage: cfg.proximity.enableVoltageInterlock
        )
      }
    } else if cfg.proximity.stage1WelcomeLights && avg >= cfg.proximity.welcomeLightsRssiDbm {
      executeWithOptionalVoltageGate(
        scriptName: cfg.proximity.welcomeLightsScriptName,
        checkVoltage: cfg.proximity.enableVoltageInterlock
      )
    } else {
      // Not close enough yet — drop connection cleanly so we don't hold WiCAN radio
      cancelActiveConnection()
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
    guard error == nil, let data = characteristic.value else { return }
    for frame in codec.addChunk(data) {
      guard frame.seq == activeSeq else { continue }

      if frame.type == WicanFrameType.rsp.rawValue {
        if let head = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any],
           let status = head["s"] as? Int {
          rspStatus = status
        }
      } else if frame.type == WicanFrameType.rspBody.rawValue {
        guard frame.counter == expectedCounter else {
          activeHttpHandler?(.failure(NSError(domain: "WicanAutoKey", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "BLE frame counter mismatch"
          ])))
          activeHttpHandler = nil
          return
        }
        expectedCounter = (expectedCounter + 1) & 0x0F
        rspBody.append(frame.payload)

        // Mandatory iOS CREDIT frame every 4096 bytes while using notifications on FFF3
        if !frame.isLast {
          let total = UInt32(rspBody.count)
          if total >= creditedBytes + 4096, let inChar = httpInChar {
            creditedBytes = total
            let creditPayload = WicanBleFrameCodec.encodeCreditPayload(totalAcceptedBytes: total)
            writeFrame(peripheral: peripheral, char: inChar, type: .credit, flags: 0, seq: frame.seq, payload: creditPayload)
          }
        } else {
          let handler = activeHttpHandler
          activeHttpHandler = nil
          handler?(.success((rspStatus, rspBody)))
        }
      }
    }
  }
}
