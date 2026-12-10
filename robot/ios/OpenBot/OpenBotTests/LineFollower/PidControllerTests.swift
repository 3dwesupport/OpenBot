import XCTest
@testable import OpenBot

final class PidControllerTests: XCTestCase {

    func testPOnlyIsProportional() {
        let pid = PidController(kp: 0.5, ki: 0, kd: 0)
        XCTAssertEqual(pid.update(0.5, timeMs: 0), 0.25, accuracy: 1e-9)
        XCTAssertEqual(pid.update(-0.2, timeMs: 50), -0.1, accuracy: 1e-9)
    }

    func testOutputIsClampedToLimit() {
        let pid = PidController(kp: 5, ki: 0, kd: 0)
        pid.setOutputLimit(0.6)
        XCTAssertEqual(pid.update(1, timeMs: 0), 0.6, accuracy: 1e-9)
        XCTAssertEqual(pid.update(-1, timeMs: 50), -0.6, accuracy: 1e-9)
    }

    func testIntegralUsesRealTimeStep() {
        let pid = PidController(kp: 0, ki: 1, kd: 0)
        _ = pid.update(0.5, timeMs: 0)
        XCTAssertEqual(pid.update(0.5, timeMs: 100), 0.05, accuracy: 1e-9)
        XCTAssertEqual(pid.update(0.5, timeMs: 300), 0.15, accuracy: 1e-9)
    }

    func testLongGapIsClampedToMaxDt() {
        let pid = PidController(kp: 0, ki: 1, kd: 0)
        _ = pid.update(1, timeMs: 0)
        XCTAssertEqual(pid.update(1, timeMs: 5000), PidController.maxDtS, accuracy: 1e-9)
    }

    func testAntiWindupStopsIntegralWhileSaturated() {
        let pid = PidController(kp: 1, ki: 1, kd: 0)
        pid.setOutputLimit(0.5)
        _ = pid.update(1, timeMs: 0)
        for t in stride(from: Int64(100), through: 2000, by: 100) { _ = pid.update(1, timeMs: t) }
        // Error flips: output follows at once instead of unwinding a big integral.
        XCTAssertTrue(pid.update(-1, timeMs: 2100) < 0)
    }

    func testDerivativeReactsToChangeAndIsSmoothed() {
        let pid = PidController(kp: 0, ki: 0, kd: 0.1)
        _ = pid.update(0, timeMs: 0)
        // Raw derivative 10/s, smoothed to 5/s, times kd 0.1.
        XCTAssertEqual(pid.update(1, timeMs: 100), 0.5, accuracy: 1e-9)
    }

    func testSameTimestampRepeatsLastOutput() {
        let pid = PidController(kp: 1, ki: 0, kd: 0)
        _ = pid.update(0.3, timeMs: 0)
        XCTAssertEqual(pid.update(0.9, timeMs: 0), 0.3, accuracy: 1e-9)
    }

    func testResetClearsState() {
        let pid = PidController(kp: 0, ki: 1, kd: 0)
        _ = pid.update(1, timeMs: 0)
        _ = pid.update(1, timeMs: 100)
        pid.reset()
        XCTAssertEqual(pid.update(1, timeMs: 200), 0, accuracy: 1e-9)
    }

    func testNegativeGainsAreTreatedAsZero() {
        let pid = PidController(kp: -1, ki: -1, kd: -1)
        XCTAssertEqual(pid.update(1, timeMs: 0), 0, accuracy: 0)
    }
}
