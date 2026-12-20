import XCTest
@testable import Runner

final class WicanBleFrameCodecTests: XCTestCase {
  func testEncodeFrameLittleEndianHeader() {
    let payload = Data("{\"m\":\"GET\",\"p\":\"/api/info\"}".utf8)
    let encoded = WicanBleFrameCodec.encodeFrame(
      type: .req,
      flags: 0x01,
      seq: 0x0102,
      payload: payload
    )

    XCTAssertEqual(encoded[0], 0x57) // 'W'
    XCTAssertEqual(encoded[1], 0x02) // Protocol v2
    XCTAssertEqual(encoded[2], WicanFrameType.req.rawValue)
    XCTAssertEqual(encoded[3], 0x01)
    XCTAssertEqual(encoded[4], 0x02) // seq LSB
    XCTAssertEqual(encoded[5], 0x01) // seq MSB
    XCTAssertEqual(encoded[6], UInt8(payload.count & 0xFF))
    XCTAssertEqual(encoded[7], UInt8((payload.count >> 8) & 0xFF))
  }

  func testEncodeCreditPayloadUint32LittleEndian() {
    let credit = WicanBleFrameCodec.encodeCreditPayload(totalAcceptedBytes: 4096)
    XCTAssertEqual(Array(credit), [0x00, 0x10, 0x00, 0x00])
  }

  func testReassembleSplitChunksWithGarbagePrefix() {
    let codec = WicanBleFrameCodec()
    let f1 = WicanBleFrameCodec.encodeFrame(
      type: .rsp,
      flags: 0x00,
      seq: 9,
      payload: Data("{\"s\":200}".utf8)
    )
    let f2 = WicanBleFrameCodec.encodeFrame(
      type: .rspBody,
      flags: 0x21, // counter=2, LAST=1
      seq: 9,
      payload: Data("{\"vbatt\":12.7}".utf8)
    )

    var combined = Data([0xAA, 0x57, 0x99]) // leading noise
    combined.append(f1)
    combined.append(f2)

    var decoded: [WicanBleFrame] = []
    var idx = 0
    while idx < combined.count {
      let end = min(idx + 5, combined.count)
      decoded.append(contentsOf: codec.addChunk(Data(combined[idx..<end])))
      idx = end
    }

    XCTAssertEqual(decoded.count, 2)
    XCTAssertEqual(decoded[0].type, WicanFrameType.rsp.rawValue)
    XCTAssertEqual(decoded[1].type, WicanFrameType.rspBody.rawValue)
    XCTAssertEqual(decoded[1].counter, 2)
    XCTAssertTrue(decoded[1].isLast)
    XCTAssertEqual(WicanBleFrameCodec.extractVoltage(from: decoded[1].payload), 12.7)
  }
}
