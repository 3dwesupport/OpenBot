import XCTest
@testable import OpenBot

final class LineSteeringTests: XCTestCase {
    private var steering = LineSteering()
    private var s = LineFollowerSettings()

    override func setUp() {
        s = LineFollowerSettings()
        steering = LineSteering()
        steering.apply(s)
    }

    private func compute(_ r: LineTrackingResult, _ speedScale: Double, _ timeMs: Int64) -> Control {
        steering.compute(r, speedScale: speedScale, timeMs: timeMs)
    }

    private func line(_ positionPct: Double, _ angleDeg: Double, _ curveDeg: Double = 0) -> LineTrackingResult {
        LineTrackingResult(detected: true, roiFound: [true, true, true],
                           centroidX: [Float](repeating: 0, count: 3), centroidY: [Float](repeating: 0, count: 3),
                           positionPct: positionPct, angleDeg: angleDeg, curveDeg: curveDeg,
                           confidence: 1, timestampMs: 0)
    }

    func testCentredLineDrivesStraightAtBaseSpeed() {
        let c = compute(line(0, 0), 1, 0)
        XCTAssertEqual(c.getLeft(), 0.5, accuracy: 1e-6)
        XCTAssertEqual(c.getRight(), 0.5, accuracy: 1e-6)
    }

    func testLineOnTheRightTurnsRight() {
        let c = compute(line(40, 0), 1, 0)
        XCTAssertTrue(c.getLeft() > c.getRight())
        // 0.3 * 0.4 = 0.12 turn.
        XCTAssertEqual(c.getLeft(), 0.62, accuracy: 1e-6)
        XCTAssertEqual(c.getRight(), 0.38, accuracy: 1e-6)
    }

    func testAngleTermWeighsMoreThanPosition() {
        let fromAngle = LineSteering.combinedError(line(0, 30), kAngle: s.kAngle, kPos: s.kPos)
        let fromPosition = LineSteering.combinedError(line(30, 0), kAngle: s.kAngle, kPos: s.kPos)
        XCTAssertTrue(fromAngle > fromPosition)
    }

    func testLineToTheLeftTurnsLeft() {
        let c = compute(line(-20, -20), 1, 0)
        XCTAssertTrue(c.getRight() > c.getLeft())
    }

    func testBigAngleSlowsDown() {
        let straight = compute(line(0, 0), 1, 0)
        steering.reset()
        let curve = compute(line(0, 60), 1, 0)
        let straightAvg = Double(straight.getLeft() + straight.getRight()) / 2.0
        let curveAvg = Double(curve.getLeft() + curve.getRight()) / 2.0
        XCTAssertTrue(curveAvg < straightAvg)
    }

    func testBendAheadSlowsDownAndSteersEarly() {
        let c = compute(line(0, 0, 60), 1, 0)
        // Full bend: base 0.5 * (1 - 0.6) = 0.2; look-ahead 0.8 * 0.5 * 50 / 90 turns right.
        XCTAssertEqual(0.5 * (1 - LineSteering.curveSlowdown), Double(c.getLeft() + c.getRight()) / 2.0, accuracy: 1e-6)
        XCTAssertEqual(0.8 * 0.5 * 50 / 90, Double(c.getLeft() - c.getRight()) / 2.0, accuracy: 1e-6)
    }

    func testLookAheadGrowsWithSpeed() {
        let bend = line(0, 0, 40)
        XCTAssertEqual(0.8 * 0.5 * 30 / 90, steering.lookAhead(bend, speedScale: 1), accuracy: 1e-9)
        XCTAssertEqual(0.8 * 0.2 * 30 / 90, steering.lookAhead(bend, speedScale: 0.4), accuracy: 1e-9)
        XCTAssertTrue(steering.lookAhead(line(0, 0, -40), speedScale: 1) < 0)
        XCTAssertEqual(0, steering.lookAhead(line(0, 0, .nan), speedScale: 1), accuracy: 1e-9)
    }

    func testCornerAheadBrakesButDoesNotCutTheCorner() {
        let corner = LineTrackingResult(
            detected: true, roiFound: [true, true, true],
            centroidX: [Float](repeating: 0, count: 3), centroidY: [Float](repeating: 0, count: 3),
            positionPct: 0, angleDeg: 0, curveDeg: -90, confidence: 1, timestampMs: 0,
            endX: 60, endY: 90, cornerX: 160, cornerY: 90, cornerTurnDeg: -90, cornerRowPct: 0.5)
        XCTAssertEqual(0, steering.lookAhead(corner, speedScale: 1), accuracy: 1e-9)
        let c = compute(corner, 1, 0)
        XCTAssertEqual(Double(c.getLeft()), 0.5 * (1 - LineSteering.curveSlowdown), accuracy: 1e-6)
        XCTAssertEqual(c.getLeft(), c.getRight(), accuracy: 1e-6)
    }

    func testSmallTurnChangeIsSmoothed() {
        _ = compute(line(10, 0), 1, 0)
        let c = compute(line(20, 0), 1, 50)
        // Turn goes from 0.03 toward 0.06, only half way in one frame.
        XCTAssertEqual(Double(c.getLeft() - c.getRight()) / 2.0, 0.045, accuracy: 1e-6)
    }

    func testBigTurnChangePassesAtOnce() {
        _ = compute(line(0, 0), 1, 0)
        let c = compute(line(0, 30), 1, 50)
        XCTAssertEqual(Double(c.getLeft() - c.getRight()) / 2.0, 30 / 90.0, accuracy: 1e-6)
    }

    func testResetClearsSmoothing() {
        _ = compute(line(10, 0), 1, 0)
        steering.reset()
        let c = compute(line(20, 0), 1, 50)
        XCTAssertEqual(Double(c.getLeft() - c.getRight()) / 2.0, 0.06, accuracy: 1e-6)
    }

    func testSmallBendDoesNotSlowDown() {
        let c = compute(line(0, 0, LineSteering.curveStartDeg), 1, 0)
        XCTAssertEqual(c.getLeft(), 0.5, accuracy: 1e-6)
    }

    func testTurnIsLimitedByMaxCorrection() {
        s.maxCorrection = 0.2
        let c = compute(line(100, 90), 1, 0)
        // Line at the edge: no forward drive; turn capped at 0.2.
        XCTAssertEqual(c.getLeft(), 0.2, accuracy: 1e-6)
        XCTAssertEqual(c.getRight(), -0.2, accuracy: 1e-6)
    }

    func testFullTurnLetsInnerWheelReverse() {
        s.maxCorrection = 1
        s.minSpeed = 0
        let c = compute(line(100, 90), 1, 0)
        XCTAssertEqual(Double(c.getRight()), -LineSteering.pivotReverse, accuracy: 1e-6)
        XCTAssertTrue(c.getLeft() > 0.9)
    }

    func testSearchCreepsStraight() {
        let c = steering.search(speedScale: 0.5)
        XCTAssertEqual(Double(c.getLeft()), LineSteering.searchSpeed * 0.5, accuracy: 1e-6)
        XCTAssertEqual(c.getLeft(), c.getRight(), accuracy: 1e-6)
    }

    func testPivotSpinsOnItsAxis() {
        let right = steering.pivot(direction: 1, speedScale: 1)
        XCTAssertEqual(right.getLeft(), 1, accuracy: 1e-6)
        XCTAssertEqual(Double(right.getRight()), -LineSteering.spinReverseShare, accuracy: 1e-6)
        s.maxSpeed = 0.8
        let left = steering.pivot(direction: -1, speedScale: 0.5)
        XCTAssertEqual(Double(left.getLeft()), -0.4 * LineSteering.spinReverseShare, accuracy: 1e-6)
        XCTAssertEqual(left.getRight(), 0.4, accuracy: 1e-6)
    }

    func testLastErrorIsKeptAfterResetAndClearedOnRequest() {
        XCTAssertTrue(steering.lastError.isNaN)
        _ = compute(line(40, 0), 1, 0)
        steering.reset()
        XCTAssertEqual(steering.lastError, 0.12, accuracy: 1e-9)
        steering.clearLastError()
        XCTAssertTrue(steering.lastError.isNaN)
    }

    func testSpeedScaleLowersBaseSpeed() {
        let c = compute(line(0, 0), 0.4, 0)
        XCTAssertEqual(c.getLeft(), 0.2, accuracy: 1e-6)
    }

    func testSlowBendAheadNeverStopsBothWheels() {
        s.baseSpeed = 0.3
        steering.apply(s)
        for scale in [1, 0.6, 0.4] {
            for bend in [0.0, 30, 60] {
                steering.reset()
                let c = compute(line(13, -5, bend), scale, 0)
                // The outer wheel always turns; only the inner one may be slow in a turn.
                XCTAssertTrue(Double(max(c.getLeft(), c.getRight())) >= MotorPower.deadzone)
            }
        }
    }

    func testZeroSpeedScaleStillStops() {
        let c = compute(line(0, 0), 0, 0)
        XCTAssertEqual(c.getLeft(), 0, accuracy: 1e-6)
        XCTAssertEqual(c.getRight(), 0, accuracy: 1e-6)
    }

    func testMixKeepsTheTurnAtTopSpeed() {
        let c = LineSteering.mix(0.9, 0.3, -1, 1)
        XCTAssertEqual(c.getLeft(), 1.0, accuracy: 1e-6)
        XCTAssertEqual(c.getRight(), 0.4, accuracy: 1e-6)
    }

    func testMixRespectsMinSpeed() {
        let c = LineSteering.mix(0.1, 0.6, -0.2, 1)
        XCTAssertEqual(c.getLeft(), 0.7, accuracy: 1e-6)
        XCTAssertEqual(c.getRight(), -0.2, accuracy: 1e-6)
    }

    func testSteeringGainScalesTheTurn() {
        s.steeringGain = 2
        let c = compute(line(40, 0), 1, 0)
        XCTAssertEqual(c.getLeft(), 0.74, accuracy: 1e-6)
    }

    func testEdgeShareGrowsTowardThePictureEdge() {
        XCTAssertEqual(LineSteering.edgeShare(line(40, 0)), 0, accuracy: 1e-9)
        XCTAssertEqual(LineSteering.edgeShare(line(-60, 0)), 0.5, accuracy: 1e-9)
        XCTAssertEqual(LineSteering.edgeShare(line(95, 0)), 1, accuracy: 1e-9)
    }

    func testLineAtTheEdgeTurnsInPlaceWithoutDrivingOn() {
        let c = compute(line(80, 0), 1, 0)
        // Outer wheel forward, inner wheel backward: turning on the spot.
        XCTAssertTrue(c.getLeft() > 0)
        XCTAssertTrue(c.getRight() < 0)
    }

    func testLineNearEdgeTurnsTowardItEvenWhenAngledAway() {
        let c = compute(line(60, -30), 1, 0)
        XCTAssertTrue(c.getLeft() > c.getRight())
    }

    func testSteeringCsvRoundTripAndClamp() {
        s.kPos = 1.5
        s.maxFps = 99
        let back = LineFollowerSettings()
        back.steeringFromCsv(s.steeringToCsv())
        XCTAssertEqual(back.kPos, 1.5, accuracy: 1e-9)
        XCTAssertEqual(back.maxFps, 30)
        back.steeringFromCsv("broken")
        XCTAssertEqual(back.kPos, 1.5, accuracy: 1e-9)
    }

    func testSteeringCsvReadsOldSavesWithPidValues() {
        let back = LineFollowerSettings()
        back.steeringFromCsv("PID,1.0,0.5,0.1,0.6,0.0,0.0,0.3,1.2,0.6,-0.2,1.0,20")
        XCTAssertEqual(back.kPos, 0.5, accuracy: 1e-9)
        XCTAssertEqual(back.kD, 0.1, accuracy: 1e-9)
        XCTAssertEqual(back.steeringGain, 1.2, accuracy: 1e-9)
        XCTAssertEqual(back.maxFps, 20)
    }
}
