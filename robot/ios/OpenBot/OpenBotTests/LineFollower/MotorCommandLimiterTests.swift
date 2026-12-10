import XCTest
@testable import OpenBot

final class MotorCommandLimiterTests: XCTestCase {

    func testFirstCommandIsSent() {
        XCTAssertTrue(MotorCommandLimiter().shouldSend(left: 0.5, right: 0.5, nowMs: 0))
    }

    func testDriveCommandsAreRateLimited() {
        let l = MotorCommandLimiter()
        l.setIntervalMs(60)
        XCTAssertTrue(l.shouldSend(left: 0.5, right: 0.5, nowMs: 0))
        XCTAssertFalse(l.shouldSend(left: 0.6, right: 0.4, nowMs: 30))
        XCTAssertTrue(l.shouldSend(left: 0.6, right: 0.4, nowMs: 60))
    }

    func testStopIsSentAtOnce() {
        let l = MotorCommandLimiter()
        l.setIntervalMs(60)
        _ = l.shouldSend(left: 0.5, right: 0.5, nowMs: 0)
        XCTAssertTrue(l.shouldSend(left: 0, right: 0, nowMs: 5))
    }

    func testSameCommandIsRepeatedOnlyAfterRepeatTime() {
        let l = MotorCommandLimiter()
        _ = l.shouldSend(left: 0.5, right: 0.5, nowMs: 0)
        XCTAssertFalse(l.shouldSend(left: 0.5, right: 0.5, nowMs: 100))
        XCTAssertTrue(l.shouldSend(left: 0.5, right: 0.5, nowMs: MotorCommandLimiter.repeatMs))
    }

    func testResetSendsNextCommandAtOnce() {
        let l = MotorCommandLimiter()
        l.setIntervalMs(60)
        _ = l.shouldSend(left: 0.5, right: 0.5, nowMs: 0)
        l.reset()
        XCTAssertTrue(l.shouldSend(left: 0.5, right: 0.5, nowMs: 10))
    }

    func testSpeedLimiterFullSpeedWhenFastAndQuick() {
        XCTAssertEqual(SpeedLimiter.scale(fps: 25, latencyMs: 50), 1, accuracy: 1e-9)
        XCTAssertEqual(SpeedLimiter.scale(fps: 20, latencyMs: 0), 1, accuracy: 1e-9)
    }

    func testSpeedLimiterSlowsOnLowFps() {
        XCTAssertEqual(SpeedLimiter.scale(fps: 8, latencyMs: 0), SpeedLimiter.minScale, accuracy: 1e-9)
        XCTAssertEqual(SpeedLimiter.scale(fps: 14, latencyMs: 0), 0.7, accuracy: 1e-9)
    }

    func testSpeedLimiterSlowsOnHighLatency() {
        XCTAssertEqual(SpeedLimiter.scale(fps: 30, latencyMs: 400), SpeedLimiter.minScale, accuracy: 1e-9)
        XCTAssertTrue(SpeedLimiter.scale(fps: 30, latencyMs: 150) < 1)
    }

    func testSpeedLimiterStopsBelowStopFps() {
        XCTAssertEqual(SpeedLimiter.scale(fps: 4.9, latencyMs: 0), 0, accuracy: 0)
    }
}
