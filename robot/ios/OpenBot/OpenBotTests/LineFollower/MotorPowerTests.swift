import XCTest
@testable import OpenBot

final class MotorPowerTests: XCTestCase {
    private let slow = 128
    private let fast = 255

    // Real motor power after the multiplier, 0-1.
    private func power(_ command: Float, _ multiplier: Int) -> Double {
        Double(abs(command)) * Double(multiplier) / 255.0
    }

    func testSmallCommandStillMovesInEveryMode() {
        for m in [slow, 192, fast] {
            let c = MotorPower.compensate(Control(left: 0.15, right: -0.15), multiplier: m, boost: 0, spin: false)
            XCTAssertTrue(power(c.getLeft(), m) >= MotorPower.minPower - 1e-6)
            XCTAssertTrue(c.getRight() < 0)
        }
    }

    func testFullCommandStaysFull() {
        let c = MotorPower.compensate(Control(left: 1, right: -1), multiplier: slow, boost: 0, spin: false)
        XCTAssertEqual(c.getLeft(), 1, accuracy: 1e-6)
        XCTAssertEqual(c.getRight(), -1, accuracy: 1e-6)
    }

    func testTinyCommandKeepsWheelStill() {
        let c = MotorPower.compensate(Control(left: 0.05, right: 0), multiplier: fast, boost: 0, spin: false)
        XCTAssertEqual(c.getLeft(), 0, accuracy: 0)
        XCTAssertEqual(c.getRight(), 0, accuracy: 0)
    }

    func testFasterWheelStaysFaster() {
        let c = MotorPower.compensate(Control(left: 0.8, right: 0.4), multiplier: fast, boost: 0, spin: false)
        XCTAssertTrue(c.getLeft() > c.getRight())
    }

    func testSlowModeBelowMinPowerUsesFullCommand() {
        XCTAssertEqual(MotorPower.lift(0.5, 1), 1, accuracy: 1e-9)
    }

    func testSpinUsesSamePowerInEveryMode() {
        for m in [slow, 192, fast] {
            let c = MotorPower.compensate(Control(left: 0.3, right: -0.3), multiplier: m, boost: 0, spin: true)
            let expected = min(MotorPower.spinPower, Double(m) / 255.0)
            XCTAssertEqual(power(c.getLeft(), m), expected, accuracy: 1e-6)
            XCTAssertEqual(power(c.getRight(), m), expected, accuracy: 1e-6)
            XCTAssertTrue(c.getRight() < 0)
        }
    }

    func testBoostRaisesTheFloor() {
        let plain = MotorPower.compensate(Control(left: 0.15, right: 0.15), multiplier: fast, boost: 0, spin: false)
        let boosted = MotorPower.compensate(Control(left: 0.15, right: 0.15), multiplier: fast, boost: 0.2, spin: false)
        XCTAssertTrue(boosted.getLeft() > plain.getLeft())
        XCTAssertTrue(power(boosted.getLeft(), fast) >= MotorPower.minPower + 0.2 - 1e-6)
    }

    func testForRobotPicksTheTtProfileOnlyForTtTypes() {
        XCTAssertEqual(MotorPower.forRobot("RTR_TT"), MotorPower.tt)
        XCTAssertEqual(MotorPower.forRobot("RTR_TT2"), MotorPower.tt)
        XCTAssertEqual(MotorPower.forRobot("RTR_520"), MotorPower.defaultProfile)
        XCTAssertEqual(MotorPower.forRobot(""), MotorPower.defaultProfile)
        XCTAssertEqual(MotorPower.forRobot(nil), MotorPower.defaultProfile)
    }

    func testRobotTypeIsReadFromTheBoardReply() {
        XCTAssertEqual(MotorPower.robotType(fromInfo: "fRTR_TT:0:1:0:0:0:0:0:0\n"), "RTR_TT")
        XCTAssertEqual(MotorPower.robotType(fromInfo: "fDIY:1:1:0:0:0:0:0:0"), "DIY")
        XCTAssertNil(MotorPower.robotType(fromInfo: ""))
        XCTAssertNil(MotorPower.robotType(fromInfo: "v1023"))
        XCTAssertNil(MotorPower.robotType(fromInfo: "f:1"))
    }

    func testTtProfileIsGentlerThanDefault() {
        let tt = MotorPower.compensate(Control(left: 0.15, right: 0.15), multiplier: 192, boost: 0, spin: false, profile: MotorPower.tt)
        let std = MotorPower.compensate(Control(left: 0.15, right: 0.15), multiplier: 192, boost: 0, spin: false)
        XCTAssertTrue(tt.getLeft() < std.getLeft())
        let ttSpin = MotorPower.compensate(Control(left: 0.3, right: -0.3), multiplier: 192, boost: 0, spin: true, profile: MotorPower.tt)
        let stdSpin = MotorPower.compensate(Control(left: 0.3, right: -0.3), multiplier: 192, boost: 0, spin: true)
        XCTAssertTrue(ttSpin.getLeft() < stdSpin.getLeft())
    }

    func testTtSpinRampStopsAtItsOwnLimit() {
        XCTAssertEqual(MotorPower.spinRamp(10000, profile: MotorPower.tt), 0.4 - 0.3, accuracy: 1e-9)
    }

    func testLimitLeavesCommandsAloneWhenUnderTheCap() {
        let c = MotorPower.limit(Control(left: 0.8, right: -0.4), multiplier: 192, profile: MotorPower.defaultProfile)
        XCTAssertEqual(c.getLeft(), 0.8, accuracy: 1e-6)
        XCTAssertEqual(c.getRight(), -0.4, accuracy: 1e-6)
    }

    func testLimitScalesBothWheelsTogetherKeepingTheirRatio() {
        let half = MotorPower.Profile(minPower: 0.5, spinPower: 0.65, spinMaxPower: 0.85, maxPower: 0.5)
        let c = MotorPower.limit(Control(left: 1, right: 0.5), multiplier: 255, profile: half)
        XCTAssertEqual(c.getLeft(), 0.5, accuracy: 1e-6)
        XCTAssertEqual(c.getRight(), 0.25, accuracy: 1e-6)
    }

    func testSpinRampGrowsToFullPower() {
        XCTAssertEqual(MotorPower.spinRamp(0), 0, accuracy: 1e-9)
        XCTAssertEqual(MotorPower.spinRamp(500), MotorPower.spinRampPerS / 2, accuracy: 1e-9)
        XCTAssertEqual(MotorPower.spinRamp(10000), MotorPower.spinMaxPower - MotorPower.spinPower, accuracy: 1e-9)
    }
}
