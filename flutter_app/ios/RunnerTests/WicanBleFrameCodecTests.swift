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

  // MARK: Script run outcome (mirrors test/script_run_result_test.dart)

  private func classifyRun(_ status: Int, _ output: String, ok: Bool = true) -> WicanScriptRun {
    let body = try! JSONSerialization.data(withJSONObject: ["ok": ok, "name": "x", "output": output])
    return WicanScriptRun.classify(status: status, body: body)
  }

  func testOversizedLenIsAFalseSyncNotAStall() {
    // A stray "W 0x02" whose len field says > 4096 (the spec's maximum) must
    // not make the decoder wait for 64 KB: it resyncs to the real frame.
    let codec = WicanBleFrameCodec()
    var data = Data([0x57, 0x02, 0x04, 0x00, 0x01, 0x00, 0xFF, 0xFF])
    data.append(WicanBleFrameCodec.encodeFrame(
      type: .rspBody, flags: 0x01, seq: 1, payload: Data("{\"ok\":true}".utf8)
    ))
    let decoded = codec.addChunk(data)
    XCTAssertEqual(decoded.count, 1)
    XCTAssertEqual(decoded[0].type, WicanFrameType.rspBody.rawValue)
    XCTAssertEqual(decoded[0].payload, Data("{\"ok\":true}".utf8))
  }

  func testBlockedRunIsNotSentEvenWithHttp200() {
    let r = classifyRun(200, "OBD RPM: 750\nBLOCKED: engine running (RPM=750)")
    XCTAssertEqual(r.kind, .blocked)
    XCTAssertEqual(r.reason, "engine running (RPM=750)")
    XCTAssertNil(WicanScriptRun.lockStateAfter(isLock: false, isUnlock: true, kind: r.kind))
  }

  func testDoneRefusedAndFailedRuns() {
    XCTAssertEqual(classifyRun(200, "veh_lock: sent").kind, .done)
    XCTAssertEqual(WicanScriptRun.lockStateAfter(isLock: true, isUnlock: false, kind: .done), true)
    let refused = classifyRun(200, "0x758 [unlock_1] NEGATIVE: 58 03 7F 30 22")
    XCTAssertEqual(refused.kind, .refused)
    XCTAssertEqual(WicanScriptRun.lockStateAfter(isLock: false, isUnlock: true, kind: .refused), false)
    XCTAssertNil(WicanScriptRun.lockStateAfter(isLock: true, isUnlock: false, kind: .refused))
    XCTAssertEqual(classifyRun(200, "veh_lock: placeholder — configure verified frames").kind, .failed)
    XCTAssertEqual(classifyRun(409, "").kind, .failed)
    XCTAssertEqual(classifyRun(404, "").kind, .failed)
    XCTAssertEqual(classifyRun(200, "", ok: false).kind, .failed)
    XCTAssertEqual(WicanScriptRun.classify(status: 200, body: Data("plain text".utf8)).kind, .done)
  }

  func testAnswerLostUnlockCountsAsUnlockButLockDoesNot() {
    let err = NSError(domain: "WicanAutoKey", code: WicanScriptRun.answerLostErrorCode,
                      userInfo: [NSLocalizedDescriptionKey: "timed out"])
    XCTAssertTrue(WicanScriptRun.isAnswerLost(err))
    XCTAssertFalse(WicanScriptRun.isAnswerLost(NSError(domain: "WicanAutoKey", code: 12)))
    let run = WicanScriptRun.answerLost(err)
    XCTAssertEqual(run.kind, .unconfirmed)
    XCTAssertEqual(WicanScriptRun.lockStateAfter(isLock: false, isUnlock: true, kind: run.kind), false)
    XCTAssertNil(WicanScriptRun.lockStateAfter(isLock: true, isUnlock: false, kind: run.kind))
    XCTAssertFalse(run.summary("Unlock").hasPrefix("Unlock sent"))
  }

  func testUnreadableSuccessIsUnconfirmedNeverDone() {
    for body in ["", "{\"ok\":true}", "{\"ok\":true,\"out"] {
      let run = WicanScriptRun.classify(status: 200, body: Data(body.utf8))
      XCTAssertEqual(run.kind, .unconfirmed, body)
      XCTAssertNil(WicanScriptRun.lockStateAfter(isLock: true, isUnlock: false, kind: run.kind))
      XCTAssertEqual(WicanScriptRun.lockStateAfter(isLock: false, isUnlock: true, kind: run.kind), false)
    }
    let empty = WicanScriptRun.classify(status: 200, body: Data("{\"ok\":true,\"output\":\"\"}".utf8))
    XCTAssertEqual(empty.kind, .done)
  }
}
