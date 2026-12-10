import XCTest
@testable import OpenBot

final class LineFollowerSettingsTests: XCTestCase {

    func testDefaultsAreBlackColour() {
        let s = LineFollowerSettings()
        XCTAssertEqual(ColorPreset.black.range, s.activeRange())
    }

    func testCustomColourIsUsedOnlyWhenCustomIsPicked() {
        let s = LineFollowerSettings()
        s.setCustomRgb(0, 0, 300)
        XCTAssertEqual(s.blue, 255)
        XCTAssertEqual(ColorPreset.black.range, s.activeRange())
        s.preset = .custom
        XCTAssertEqual(HsvRange.fromRgb(0, 0, 255, sensitivity: s.sensitivity), s.activeRange())
        XCTAssertEqual(s.customRgb, s.copy().customRgb)
    }

    func testCopyIsIndependent() {
        let s = LineFollowerSettings()
        let c = s.copy()
        XCTAssertNotIdentical(s, c)
        c.sensitivity = 90
        XCTAssertEqual(LineFollowerSettings.defaultSensitivity, s.sensitivity)
    }
}
