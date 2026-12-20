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
        buffer.removeFirst()
        continue
      }

      let base = buffer.startIndex
      let type = buffer[base + 2]
      let flags = buffer[base + 3]
      let seq = UInt16(buffer[base + 4]) | (UInt16(buffer[base + 5]) << 8)
      let len = Int(UInt16(buffer[base + 6]) | (UInt16(buffer[base + 7]) << 8))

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
