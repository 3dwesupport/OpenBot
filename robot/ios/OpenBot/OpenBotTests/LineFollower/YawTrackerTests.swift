import XCTest
@testable import OpenBot

final class YawTrackerTests: XCTestCase {
    private let stepNs: Int64 = 10_000_000

    // Feeds one second of a constant gyro rate in 10 ms steps, after the start time.
    @discardableResult
    private func turn(_ yaw: PhoneMotion, _ x: Float, _ y: Float, _ z: Float, _ startNs: Int64) -> Int64 {
        var t = startNs
        for _ in 0..<100 {
            t += stepNs
            yaw.onGyro(x, y, z, timestampNs: t)
        }
        return t
    }

    func testNoGravityHeadingUnknown() {
        let yaw = PhoneMotion()
        yaw.onGyro(0, 0, 1, timestampNs: stepNs)
        XCTAssertTrue(yaw.headingDeg.isNaN)
    }

    func testTurnAroundUpAxisIsCounted() {
        let yaw = PhoneMotion()
        yaw.onGravity(0, 0, 9.8)
        yaw.onGyro(0, 0, 0, timestampNs: 0)
        turn(yaw, 0, 0, Float.pi / 2, 0)
        XCTAssertEqual(yaw.headingDeg, 90, accuracy: 1e-3)
    }

    func testTiltedPhoneOnlyUpAxisCounts() {
        let yaw = PhoneMotion()
        // Phone upright: up is the device y axis; turning around x (tilting) is ignored.
        yaw.onGravity(0, 9.8, 0)
        yaw.onGyro(0, 0, 0, timestampNs: 0)
        let t = turn(yaw, 1, 0, 0, 0)
        XCTAssertEqual(yaw.headingDeg, 0, accuracy: 1e-9)
        turn(yaw, 0, Float.pi, 0, t)
        XCTAssertEqual(yaw.headingDeg, 180, accuracy: 1e-3)
    }

    func testLongGapIsSkipped() {
        let yaw = PhoneMotion()
        yaw.onGravity(0, 0, 9.8)
        yaw.onGyro(0, 0, 0, timestampNs: 0)
        yaw.onGyro(0, 0, 1, timestampNs: 2_000_000_000)
        XCTAssertEqual(yaw.headingDeg, 0, accuracy: 1e-9)
    }
}
