import XCTest
@testable import OpenBot

final class TiltTrackerTests: XCTestCase {
    private let g: Float = 9.81

    func testNoGravityYetUsesDefault() {
        XCTAssertEqual(PhoneMotion().tiltDeg(frontCamera: false), PhoneMotion.defaultTiltDeg, accuracy: 1e-9)
    }

    func testUprightPhoneLooksLevel() {
        let t = PhoneMotion()
        t.onGravity(0, g, 0)
        XCTAssertEqual(t.tiltDeg(frontCamera: false), 0, accuracy: 1e-6)
    }

    func testPhoneFlatOnItsBackLooksStraightDown() {
        let t = PhoneMotion()
        t.onGravity(0, 0, g)
        XCTAssertEqual(t.tiltDeg(frontCamera: false), 90, accuracy: 1e-6)
    }

    func testLeaningForwardGivesThatAngle() {
        let t = PhoneMotion()
        let a = 30 / 180.0 * Double.pi
        t.onGravity(0, Float(Double(g) * cos(a)), Float(Double(g) * sin(a)))
        XCTAssertEqual(t.tiltDeg(frontCamera: false), 30, accuracy: 1e-4)
    }

    func testLandscapePhoneGivesTheSameAngle() {
        let t = PhoneMotion()
        let a = 30 / 180.0 * Double.pi
        t.onGravity(Float(Double(g) * cos(a)), 0, Float(Double(g) * sin(a)))
        XCTAssertEqual(t.tiltDeg(frontCamera: false), 30, accuracy: 1e-4)
    }

    func testFrontCameraLooksTheOtherWay() {
        let t = PhoneMotion()
        t.onGravity(0, 0, g)
        XCTAssertEqual(t.tiltDeg(frontCamera: true), 0, accuracy: 1e-6)
    }

    func testTiltedUpIsLevel() {
        let t = PhoneMotion()
        t.onGravity(0, 0, -g)
        XCTAssertEqual(t.tiltDeg(frontCamera: false), 0, accuracy: 1e-6)
    }

    func testBumpsMoveTheAngleOnlySlowly() {
        let t = PhoneMotion()
        t.onGravity(0, g, 0)
        t.onGravity(0, 0, g)
        XCTAssertTrue(t.tiltDeg(frontCamera: false) < 20)
    }
}
