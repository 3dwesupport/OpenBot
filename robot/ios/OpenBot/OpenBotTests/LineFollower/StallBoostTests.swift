import XCTest
@testable import OpenBot

final class StallBoostTests: XCTestCase {
    private var boost = StallBoost()

    override func setUp() {
        boost = StallBoost()
    }

    func testMovingNoBoost() {
        for t in stride(from: Int64(0), to: 1000, by: 50) { boost.update(driving: true, motion: 5, nowMs: t) }
        XCTAssertEqual(boost.boost, 0, accuracy: 1e-9)
    }

    func testStuckRaisesPowerAfterStallTime() {
        boost.update(driving: true, motion: 0.5, nowMs: 0)
        XCTAssertEqual(boost.update(driving: true, motion: 0.5, nowMs: StallBoost.stallMs - 1), 0, accuracy: 1e-9)
        XCTAssertEqual(boost.update(driving: true, motion: 0.5, nowMs: StallBoost.stallMs), StallBoost.step, accuracy: 1e-9)
        for t in stride(from: StallBoost.stallMs, to: 10000, by: 50) {
            boost.update(driving: true, motion: 0.5, nowMs: t)
        }
        XCTAssertEqual(boost.boost, StallBoost.maxBoost, accuracy: 1e-9)
    }

    func testMovingAgainLowersPowerSlowly() {
        for t in stride(from: Int64(0), to: 1000, by: 50) { boost.update(driving: true, motion: 0.5, nowMs: t) }
        let stuck = boost.boost
        let after = boost.update(driving: true, motion: 5, nowMs: 1000)
        XCTAssertEqual(after, stuck - StallBoost.decay, accuracy: 1e-9)
    }

    func testNotDrivingNeverCountsAsStuck() {
        for t in stride(from: Int64(0), to: 1000, by: 50) { boost.update(driving: false, motion: 0, nowMs: t) }
        XCTAssertEqual(boost.boost, 0, accuracy: 1e-9)
    }

    func testResetClearsBoost() {
        for t in stride(from: Int64(0), to: 1000, by: 50) { boost.update(driving: true, motion: 0, nowMs: t) }
        XCTAssertTrue(boost.boost > 0)
        boost.reset()
        XCTAssertEqual(boost.boost, 0, accuracy: 1e-9)
    }
}
