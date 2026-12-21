import Foundation

/// WiCAN PRO v6 BLE GATT UUIDs
enum WicanBleUUID {
  static let service = "0000FFF0-0000-1000-8000-00805F9B34FB"
  static let httpOut = "0000FFF3-0000-1000-8000-00805F9B34FB" // notify / indicate
  static let httpIn  = "0000FFF4-0000-1000-8000-00805F9B34FB" // write
}

/// WiCAN PRO HTTP-over-BLE Protocol v2 frame types
enum WicanFrameType: UInt8 {
  case req     = 1 // app -> device (JSON head)
  case reqBody = 2 // app -> device
  case rsp     = 3 // device -> app (JSON head)
  case rspBody = 4 // device -> app
  case abort   = 5 // app -> device
  case credit  = 6 // bidirectional (uint32 LE cumulative bytes)
}

struct WicanBleFrame: Equatable {
  let type: UInt8
  let flags: UInt8
  let seq: UInt16
  let payload: Data

  var isLast: Bool { (flags & 0x01) != 0 }
  var counter: UInt8 { (flags >> 4) & 0x0F }
}

/// Pure-Swift binary codec for WiCAN PRO v6 HTTP-over-BLE (Protocol v2).
/// Mirrors `lib/protocol/wican_ble_http.dart` byte-for-byte.
final class WicanBleFrameCodec {
  static let magic: UInt8 = 0x57 // 'W'
  static let version: UInt8 = 0x02
  static let headerLen: Int = 8
  static let maxFramePayload: Int = 4096

  private var buffer = Data()

  func reset() {
    buffer.removeAll(keepingCapacity: false)
  }

  static func encodeFrame(
    type: WicanFrameType,
    flags: UInt8,
    seq: UInt16,
    payload: Data
  ) -> Data {
    var out = Data(capacity: headerLen + payload.count)
    out.append(magic)
    out.append(version)
    out.append(type.rawValue)
    out.append(flags)

    var seqLE = seq.littleEndian
    withUnsafeBytes(of: &seqLE) { out.append(contentsOf: $0) }

    var lenLE = UInt16(payload.count).littleEndian
    withUnsafeBytes(of: &lenLE) { out.append(contentsOf: $0) }

    out.append(payload)
    return out
  }

  /// Required on iOS because CoreBluetooth uses notifications on FFF3.
  static func encodeCreditPayload(totalAcceptedBytes: UInt32) -> Data {
    var valLE = totalAcceptedBytes.littleEndian
    return withUnsafeBytes(of: &valLE) { Data($0) }
  }

  /// Stateful stream reassembler (handles split headers, split payloads, coalesced frames, and garbage prefixes).
  func addChunk(_ chunk: Data) -> [WicanBleFrame] {
    guard !chunk.isEmpty else { return [] }
    buffer.append(chunk)
    var frames: [WicanBleFrame] = []

    while buffer.count >= Self.headerLen {
      if buffer[buffer.startIndex] != Self.magic ||
         buffer[buffer.startIndex + 1] != Self.version {
        skipToNextMagic()
        continue
      }

      let base = buffer.startIndex
      let type = buffer[base + 2]
      let flags = buffer[base + 3]
      let seq = UInt16(buffer[base + 4]) | (UInt16(buffer[base + 5]) << 8)
      let len = Int(UInt16(buffer[base + 6]) | (UInt16(buffer[base + 7]) << 8))

      // The spec caps a frame payload at 4096 bytes. A bigger len is a false
      // sync on a stray "W 0x02" (or a hostile peer): waiting for up to 64 KB
      // would stall every later frame until the request times out. Resync.
      if len > Self.maxFramePayload {
        buffer.removeFirst()
        skipToNextMagic()
        continue
      }

      if buffer.count < Self.headerLen + len {
        break // wait for remaining BLE PDUs
      }

      let payloadStart = base + Self.headerLen
      let payloadEnd = payloadStart + len
      let payload = Data(buffer[payloadStart..<payloadEnd])
      buffer.removeFirst(Self.headerLen + len)

      frames.append(WicanBleFrame(type: type, flags: flags, seq: seq, payload: payload))
    }

    return frames
  }

  /// Drops bytes up to the next possible frame start, in one removal.
  private func skipToNextMagic() {
    guard !buffer.isEmpty else { return }
    let from = buffer.index(after: buffer.startIndex)
    if let next = buffer[from...].firstIndex(of: Self.magic) {
      buffer.removeFirst(next - buffer.startIndex)
    } else {
      buffer.removeAll(keepingCapacity: false)
    }
  }

  /// Extracts 12V battery voltage from WiCAN `GET /api/battery` ({"voltage": 13.5}),
  /// tolerating a few legacy key names.
  static func extractVoltage(from jsonData: Data) -> Double? {
    guard let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
      return nil
    }
    let keys = ["voltage", "batt_voltage", "vbatt", "battery_voltage", "vbat"]
    for key in keys {
      if let num = obj[key] as? NSNumber {
        return num.doubleValue
      }
      if let str = obj[key] as? String {
        let filtered = str.filter { "0123456789.".contains($0) }
        if let parsed = Double(filtered) {
          return parsed
        }
      }
    }
    return nil
  }
}

// MARK: - Script run outcome

/// What a `POST /api/scripts/run` answer means. Mirrors
/// lib/services/script_run_result.dart (keep the two in step). WiCAN answers
/// HTTP 200 whenever the script ran to its end, INCLUDING when the script
/// declined to actuate: the shared OBD interlock logs `BLOCKED: <reason>`
/// (engine running, moving, unreadable reply) and returns. Only `log()` lines
/// reach the run output, so the output decides, never the status code alone.
enum WicanScriptRunKind: String {
  /// unconfirmed: the request reached the WiCAN but its answer was lost
  /// (timeout, link loss, broken answer). The script may have run.
  case done, blocked, refused, unconfirmed, failed
}

struct WicanScriptRun: Equatable {
  let kind: WicanScriptRunKind
  let reason: String

  /// NSError code (domain "WicanAutoKey") of a request that was fully sent
  /// and then got no usable answer. Mirrors WicanAnswerLostException in Dart.
  static let answerLostErrorCode = 13

  static func isAnswerLost(_ error: Error) -> Bool {
    let e = error as NSError
    return e.domain == "WicanAutoKey" && e.code == answerLostErrorCode
  }

  static func answerLost(_ error: Error) -> WicanScriptRun {
    WicanScriptRun(kind: .unconfirmed, reason: error.localizedDescription)
  }

  static func classify(status: Int, body: Data) -> WicanScriptRun {
    var output = String(data: body, encoding: .utf8) ?? ""
    var okFlag = true
    var error: String?
    // A real run answer is a JSON object with an `output` string. Without one
    // the app cannot tell whether the script ran: never call that "done".
    var readable = false
    if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
      if let o = obj["output"] as? String { output = o; readable = true }
      if let ok = obj["ok"] as? Bool, !ok { okFlag = false }
      if let e = obj["error"] as? String { error = e }
    }
    if status == 404 { return WicanScriptRun(kind: .failed, reason: "script not installed on this WiCAN") }
    if status == 409 { return WicanScriptRun(kind: .failed, reason: "WiCAN is busy running another script") }
    if !(200..<300).contains(status) { return WicanScriptRun(kind: .failed, reason: "HTTP \(status)") }
    if !okFlag { return WicanScriptRun(kind: .failed, reason: error ?? "the script stopped with an error") }
    let lines = output.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
    for line in lines where line.hasPrefix("BLOCKED") {
      var why = String(line.dropFirst("BLOCKED".count))
      if why.hasPrefix(":") { why.removeFirst() }
      why = why.trimmingCharacters(in: .whitespaces)
      return WicanScriptRun(kind: .blocked, reason: why.isEmpty ? "blocked by the car-side safety check" : why)
    }
    // Inactive scripts must say so (verify_berry_scripts.py rule 7): an old
    // placeholder still on the WiCAN answers 200 but did nothing.
    let inert = try! NSRegularExpression(pattern: "^veh_\\w+: (placeholder|unsupported)\\b")
    if lines.contains(where: { inert.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }) {
      return WicanScriptRun(kind: .failed, reason: "the script on this WiCAN is a placeholder and sent nothing")
    }
    if lines.contains(where: { $0.contains("NEGATIVE") }) {
      return WicanScriptRun(kind: .refused, reason: "the car answered a command with an error")
    }
    if !readable {
      return WicanScriptRun(kind: .unconfirmed, reason: "the WiCAN answer could not be read")
    }
    return WicanScriptRun(kind: .done, reason: "")
  }

  func summary(_ label: String) -> String {
    switch kind {
    case .done: return "\(label) sent"
    case .blocked: return "\(label) blocked: \(reason)"
    case .refused: return "\(label): \(reason). Check the car."
    case .unconfirmed: return "\(label): no readable answer after it was sent. The car may have acted: check it."
    case .failed: return "\(label) failed: \(reason)"
    }
  }

  /// Lock state to record ("last command sent"), or nil to leave it. A lock
  /// counts only when done; an unlock when done or refused (frames went out,
  /// the car may be open: offer Lock Me In, arm relock). A BLOCKED unlock sent
  /// nothing. An unconfirmed unlock (sent, answer lost) counts as an unlock;
  /// an unconfirmed lock does not count as locked.
  static func lockStateAfter(isLock: Bool, isUnlock: Bool, kind: WicanScriptRunKind) -> Bool? {
    if isLock { return kind == .done ? true : nil }
    if isUnlock { return (kind == .done || kind == .refused || kind == .unconfirmed) ? false : nil }
    return nil
  }
}
