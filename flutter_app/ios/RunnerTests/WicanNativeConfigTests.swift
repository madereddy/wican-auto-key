import XCTest
@testable import Runner

/// The native bridge persists the vehicle config in UserDefaults. Configs
/// saved by builds that predate walk-away relock must still decode, and the
/// relock threshold must always stay below the doorstep threshold.
final class WicanNativeConfigTests: XCTestCase {
  private let legacyJson = """
  {"id":"corolla","name":"Corolla","bleDeviceId":"12345678-1234-1234-1234-1234567890AB",
   "proximity":{"enabled":true,"unlockRssiDbm":-62,"stage1WelcomeLights":false,
   "welcomeLightsRssiDbm":-74,"awayRssiDbm":-86,"awayCooldownSeconds":90,
   "requiredConfirmSamples":3,"enableVoltageInterlock":true,"runningVoltageCutoff":13.4,
   "requireTapConfirmation":false,"unlockScriptName":"veh_unlock_safe",
   "welcomeLightsScriptName":"veh_lights"}}
  """

  func testLegacyConfigDecodesWithSafeDefaults() throws {
    let cfg = try JSONDecoder().decode(WicanNativeVehicleConfig.self, from: Data(legacyJson.utf8))
    XCTAssertTrue(cfg.proximity.relockEnabled)
    XCTAssertTrue(cfg.proximity.lockMeInEnabled)
    XCTAssertEqual(cfg.proximity.relockWindow, 180)
    XCTAssertEqual(cfg.proximity.relockFadeDbm, -78)
  }

  func testRelockThresholdClampedBelowDoorstep() throws {
    var cfg = try JSONDecoder().decode(WicanNativeVehicleConfig.self, from: Data(legacyJson.utf8))
    cfg.proximity.walkAwayLockRssiDbm = -60
    XCTAssertEqual(cfg.proximity.relockFadeDbm, -70)
    cfg.proximity.walkAwayRelock = false
    XCTAssertFalse(cfg.proximity.relockEnabled)
  }
}
