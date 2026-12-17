import XCTest
@testable import OpenBot

final class LineFollowerControllerTests: XCTestCase {
    private typealias C = LineFollowerController
    private var controller = LineFollowerController(steering: LineSteering())

    override func setUp() {
        let steering = LineSteering()
        steering.apply(LineFollowerSettings())
        controller = LineFollowerController(steering: steering)
    }

    private static let zeros = [Float](repeating: 0, count: 3)

    private func frame(_ r: LineTrackingResult, _ speedScale: Double, _ nowMs: Int64) -> Control {
        controller.onFrame(r, speedScale: speedScale, nowMs: nowMs)
    }

    private static func result(_ found: [Bool], _ position: Double, _ angle: Double, _ curve: Double,
                               _ confidence: Double, _ t: Int64, detected: Bool = true) -> LineTrackingResult {
        LineTrackingResult(detected: detected, roiFound: found, centroidX: zeros, centroidY: zeros,
                           positionPct: position, angleDeg: angle, curveDeg: curve,
                           confidence: confidence, timestampMs: t)
    }

    private static func seen(_ t: Int64) -> LineTrackingResult {
        result([true, true, true], 0, 0, 0, 1, t)
    }

    private static func seenRight(_ t: Int64) -> LineTrackingResult {
        result([true, true, true], 80, 60, 0, 1, t)
    }

    private static func seenLeft(_ t: Int64) -> LineTrackingResult {
        result([true, true, true], -80, -60, 0, 1, t)
    }

    private static func weak(_ t: Int64) -> LineTrackingResult {
        result([false, false, true], 80, 0, 0, 0.2, t)
    }

    private static func lost(_ t: Int64) -> LineTrackingResult {
        result([false, false, false], 0, 0, .nan, 0, t, detected: false)
    }

    private func startRunning() {
        controller.onCameraReady()
        XCTAssertTrue(controller.start())
    }

    private func isStop(_ c: Control) -> Bool {
        c.getLeft() == 0 && c.getRight() == 0
    }

    func testCannotStartBeforeCamera() {
        XCTAssertFalse(controller.start())
        XCTAssertEqual(controller.state, .idle)
    }

    func testTrackingDrivesForward() {
        startRunning()
        let c = frame(Self.seen(0), 1, 0)
        XCTAssertTrue(c.getLeft() > 0 && c.getRight() > 0)
        XCTAssertEqual(controller.state, .tracking)
    }

    // Turning right (left wheel faster), then the line is gone.
    private func pivotRight() {
        startRunning()
        let last = frame(Self.seenRight(0), 1, 0)
        XCTAssertTrue(last.getLeft() > last.getRight())
        XCTAssertTrue(isStop(frame(Self.lost(50), 1, 50)))
        XCTAssertEqual(controller.state, .pivoting)
    }

    func testLineLostStopsThenSpinsRight() {
        pivotRight()
        XCTAssertTrue(isStop(frame(Self.lost(100), 1, 100)))
        let turnAt = 50 + C.pivotStopMs
        let c = frame(Self.lost(turnAt), 1, turnAt)
        XCTAssertEqual(c.getLeft(), 1, accuracy: 1e-6)
        XCTAssertEqual(Double(c.getRight()), -LineSteering.spinReverseShare, accuracy: 1e-6)
    }

    func testSpinningIsReportedOnlyWhileSpinning() {
        pivotRight()
        XCTAssertFalse(controller.isSpinning)
        let turnAt = 50 + C.pivotStopMs
        _ = frame(Self.lost(turnAt), 1, turnAt)
        XCTAssertTrue(controller.isSpinning)
        controller.stop(.user)
        XCTAssertFalse(controller.isSpinning)
    }

    func testLineLostWhileTurningLeftSpinsLeft() {
        startRunning()
        _ = frame(Self.seenLeft(0), 1, 0)
        _ = frame(Self.lost(50), 1, 50)
        let turnAt = 50 + C.pivotStopMs
        let c = frame(Self.lost(turnAt), 1, turnAt)
        XCTAssertEqual(Double(c.getLeft()), -LineSteering.spinReverseShare, accuracy: 1e-6)
        XCTAssertEqual(c.getRight(), 1, accuracy: 1e-6)
    }

    func testLowMeanConfidenceAlsoStartsTheTurn() {
        startRunning()
        _ = frame(Self.seenRight(0), 1, 0)
        // Mean 0.6, 0.4, 0.3, 0.25: the turn starts once it is below 0.3.
        _ = frame(Self.weak(50), 1, 50)
        _ = frame(Self.weak(100), 1, 100)
        _ = frame(Self.weak(150), 1, 150)
        XCTAssertEqual(controller.state, .tracking)
        _ = frame(Self.weak(200), 1, 200)
        XCTAssertEqual(controller.state, .pivoting)
    }

    func testPivotEndsAsSoonAsTheLineIsSeen() {
        pivotRight()
        _ = frame(Self.lost(100), 1, 100)
        // Weak sighting (0.2) keeps turning; a clear one ends the turn at once.
        _ = frame(Self.weak(150), 1, 150)
        XCTAssertEqual(controller.state, .pivoting)
        let c = frame(Self.seen(200), 1, 200)
        XCTAssertEqual(controller.state, .recovering)
        XCTAssertTrue(c.getLeft() > 0 && c.getRight() > 0)
    }

    func testPivotEndsLineAfterTimeout() {
        pivotRight()
        _ = frame(Self.lost(1000), 1, 1000)
        XCTAssertEqual(controller.state, .pivoting)
        let end = 50 + C.pivotTimeoutMs
        XCTAssertTrue(isStop(frame(Self.lost(end), 1, end)))
        XCTAssertEqual(controller.stopReason, .lineEnded)
    }

    func testWatchdogEndsLineWhilePivoting() {
        pivotRight()
        let now = 50 + C.pivotTimeoutMs
        XCTAssertTrue(controller.check(nowMs: now, lastFrameMs: now, connected: true))
        XCTAssertEqual(controller.stopReason, .lineEnded)
    }

    func testLineLostWhileGoingStraightCreepsInsteadOfTurning() {
        startRunning()
        _ = frame(Self.seen(0), 1, 0)
        _ = frame(Self.lost(50), 1, 50)
        _ = frame(Self.lost(100), 1, 100)
        let c = frame(Self.lost(150), 1, 150)
        XCTAssertEqual(controller.state, .lineLost)
        XCTAssertEqual(c.getLeft(), c.getRight(), accuracy: 1e-6)
    }

    private static func withCorner(_ t: Int64, _ rowPct: Double, _ angleDeg: Double) -> LineTrackingResult {
        LineTrackingResult(detected: true, roiFound: [true, true, true], centroidX: zeros, centroidY: zeros,
                           positionPct: 0, angleDeg: angleDeg, curveDeg: -90, confidence: 1, timestampMs: t,
                           endX: 60, endY: 90, cornerX: 160, cornerY: Float(rowPct * 180),
                           cornerTurnDeg: -90, cornerRowPct: rowPct)
    }

    private static func withRightCorner(_ t: Int64, _ rowPct: Double) -> LineTrackingResult {
        LineTrackingResult(detected: true, roiFound: [true, true, true], centroidX: zeros, centroidY: zeros,
                           positionPct: 0, angleDeg: 0, curveDeg: 90, confidence: 1, timestampMs: t,
                           endX: 260, endY: 90, cornerX: 160, cornerY: Float(rowPct * 180),
                           cornerTurnDeg: 90, cornerRowPct: rowPct)
    }

    private static func tilted(_ t: Int64, _ angleDeg: Double) -> LineTrackingResult {
        result([true, true, true], 0, angleDeg, 0, 1, t)
    }

    // Straight line, then a left corner reached on three frames in a row.
    private func reachLeftCorner() {
        startRunning()
        _ = frame(Self.withCorner(0, 0.85, 0), 1, 0)
        _ = frame(Self.withCorner(50, 0.85, 0), 1, 50)
        XCTAssertEqual(controller.state, .tracking)
        let c = frame(Self.withCorner(100, 0.85, 0), 1, 100)
        XCTAssertEqual(controller.state, .cornerTurn)
        XCTAssertEqual(c.getLeft(), c.getRight(), accuracy: 1e-6)
        XCTAssertTrue(c.getLeft() > 0)
    }

    // Line on the right but running off to the left (end point on the left).
    private static func headingLeft(_ t: Int64) -> LineTrackingResult {
        LineTrackingResult(detected: true, roiFound: [true, true, true], centroidX: zeros, centroidY: zeros,
                           positionPct: 63, angleDeg: 0, curveDeg: 0, confidence: 1, timestampMs: t,
                           endX: 10, endY: 150, endPositionPct: -90)
    }

    private func spinTime(_ lostAt: Int64) -> Int64 {
        lostAt + C.pivotStopMs
    }

    func testLineLostTurnsTowardWhereTheLineWasGoing() {
        startRunning()
        _ = frame(Self.headingLeft(0), 1, 0)
        _ = frame(Self.lost(50), 1, 50)
        XCTAssertEqual(controller.state, .pivoting)
        let c = frame(Self.lost(spinTime(50)), 1, spinTime(50))
        XCTAssertTrue(c.getLeft() < 0 && c.getRight() > 0)
    }

    func testLineLostAfterCornerSeenTurnsTowardTheCorner() {
        startRunning()
        _ = frame(Self.seenRight(0), 1, 0)
        // Left corner far ahead, then the line on the right side is lost.
        _ = frame(Self.withCorner(30, 0.3, 0), 1, 30)
        _ = frame(Self.withCorner(50, 0.3, 0), 1, 50)
        _ = frame(Self.withCorner(100, 0.3, 0), 1, 100)
        _ = frame(Self.seenRight(150), 1, 150)
        _ = frame(Self.lost(200), 1, 200)
        XCTAssertEqual(controller.state, .pivoting)
        let c = frame(Self.lost(spinTime(200)), 1, spinTime(200))
        XCTAssertTrue(c.getLeft() < 0 && c.getRight() > 0)
    }

    func testCornerSeenOnceStillSetsTheTurnSide() {
        startRunning()
        _ = frame(Self.withCorner(0, 0.4, 0), 1, 0)
        // Fast robot: only the corner tip is left, on the other side.
        _ = frame(Self.seenRight(50), 1, 50)
        _ = frame(Self.lost(100), 1, 100)
        XCTAssertEqual(controller.state, .pivoting)
        let c = frame(Self.lost(spinTime(100)), 1, spinTime(100))
        XCTAssertTrue(c.getLeft() < 0 && c.getRight() > 0)
    }

    func testKnownCornerSideIsKeptUntilTheLineIsFoundAgain() {
        startRunning()
        _ = frame(Self.withCorner(0, 0.4, 0), 1, 0)
        _ = frame(Self.withCorner(50, 0.4, 0), 1, 50)
        // Long after the corner (well past its memory time) the line is on the right, then gone.
        for i in 1...5 {
            let t = Int64(i * 400 + 50)
            _ = frame(Self.seenRight(t), 1, t)
        }
        _ = frame(Self.lost(2450), 1, 2450)
        XCTAssertEqual(controller.state, .pivoting)
        let c = frame(Self.lost(spinTime(2450)), 1, spinTime(2450))
        XCTAssertTrue(c.getLeft() < 0 && c.getRight() > 0)
    }

    func testCornerSideIsForgottenAfterASteadyLine() {
        startRunning()
        _ = frame(Self.withCorner(0, 0.4, 0), 1, 0)
        _ = frame(Self.withCorner(25, 0.4, 0), 1, 25)
        let frames = C.sideForgetFrames + 2
        for i in 1...frames {
            let t = Int64(i * 100)
            _ = frame(Self.seenRight(t), 1, t)
        }
        let t = Int64((frames + 1) * 100)
        _ = frame(Self.lost(t), 1, t)
        let c = frame(Self.lost(spinTime(t)), 1, spinTime(t))
        // No corner any more: the line was on the right, so it spins right.
        XCTAssertTrue(c.getLeft() > 0 && c.getRight() < 0)
    }

    func testOneWrongCornerFrameDoesNotFlipTheTurn() {
        startRunning()
        for t in [Int64(0), 50, 100] { _ = frame(Self.withCorner(t, 0.5, 0), 1, t) }
        _ = frame(Self.withRightCorner(150, 0.85), 1, 150)
        XCTAssertEqual(controller.state, .cornerTurn)
        let spinAt = 150 + C.cornerCreepMs + C.pivotStopMs
        let c = frame(Self.lost(spinAt), 1, spinAt)
        XCTAssertTrue(c.getLeft() < 0 && c.getRight() > 0)
    }

    func testCornerAheadSlowsDownSmoothly() {
        startRunning()
        let far = frame(Self.withCorner(0, 0.2, 0), 1, 0)
        _ = frame(Self.withCorner(50, 0.5, 0), 1, 50)
        let near = frame(Self.withCorner(100, 0.6, 0), 1, 100)
        XCTAssertEqual(controller.state, .tracking)
        XCTAssertTrue(near.getLeft() < far.getLeft())
        XCTAssertEqual(C.cornerBrake(0.2), 1, accuracy: 1e-6)
        XCTAssertEqual(C.cornerBrake(0.65), 0.5, accuracy: 1e-6)
    }

    func testCornerPassedUnderCameraTurnsAtOnce() {
        startRunning()
        _ = frame(Self.withCorner(0, 0.5, 0), 1, 0)
        _ = frame(Self.withCorner(50, 0.5, 0), 1, 50)
        _ = frame(Self.withCorner(100, 0.5, 0), 1, 100)
        XCTAssertEqual(controller.state, .tracking)
        // One frame without the corner is not enough; two in a row are.
        _ = frame(Self.tilted(150, 0), 1, 150)
        XCTAssertEqual(controller.state, .tracking)
        _ = frame(Self.tilted(200, 0), 1, 200)
        XCTAssertEqual(controller.state, .cornerTurn)
        let spinAt = 200 + C.cornerCreepMs + C.pivotStopMs
        let c = frame(Self.tilted(spinAt, 0), 1, spinAt)
        XCTAssertTrue(c.getLeft() < 0 && c.getRight() > 0)
    }

    func testSpinMsGrowsWhileSpinning() {
        pivotRight()
        let turnAt = 50 + C.pivotStopMs
        _ = frame(Self.lost(turnAt), 1, turnAt)
        _ = frame(Self.lost(turnAt + 500), 1, turnAt + 500)
        XCTAssertEqual(controller.spinMs(nowMs: turnAt + 500), 500)
    }

    func testPivotIgnoresTheOldLineBehind() {
        pivotRight()
        let turnAt = 50 + C.pivotStopMs
        controller.setHeading(0)
        _ = frame(Self.lost(turnAt), 1, turnAt)
        // Turned 160 degrees: the line in view is the track it came from.
        controller.setHeading(160)
        _ = frame(Self.seen(turnAt + 50), 1, turnAt + 50)
        XCTAssertEqual(controller.state, .pivoting)
        controller.setHeading(60)
        _ = frame(Self.seen(turnAt + 100), 1, turnAt + 100)
        XCTAssertEqual(controller.state, .recovering)
    }

    func testCornerTurnWithGyroWaitsUntilTurnedAway() {
        reachLeftCorner()
        let spinAt = 100 + C.cornerCreepMs + C.pivotStopMs
        controller.setHeading(0)
        _ = frame(Self.tilted(spinAt, 0), 1, spinAt)
        // Old line still lined up after 10 degrees: keep turning.
        controller.setHeading(10)
        _ = frame(Self.tilted(spinAt + 50, 0), 1, spinAt + 50)
        XCTAssertEqual(controller.state, .cornerTurn)
        controller.setHeading(80)
        _ = frame(Self.tilted(spinAt + 100, 10), 1, spinAt + 100)
        XCTAssertEqual(controller.state, .recovering)
    }

    func testSeeingALineRestartsTheSpinRamp() {
        pivotRight()
        let turnAt = 50 + C.pivotStopMs
        _ = frame(Self.lost(turnAt), 1, turnAt)
        _ = frame(Self.weak(turnAt + 500), 1, turnAt + 500)
        XCTAssertEqual(controller.spinMs(nowMs: turnAt + 500), 0)
    }

    // Left corner folding back 135 degrees (like a zig-zag point), reached on three frames.
    private func reachSharpLeftCorner() -> Int64 {
        startRunning()
        for i in 0..<3 {
            let t = Int64(i) * 50
            let r = LineTrackingResult(
                detected: true, roiFound: [true, true, true], centroidX: Self.zeros, centroidY: Self.zeros,
                positionPct: 0, angleDeg: 0, curveDeg: -90, confidence: 1, timestampMs: t,
                endX: 60, endY: 90, cornerX: 160, cornerY: 153, cornerTurnDeg: -135, cornerRowPct: 0.85)
            _ = frame(r, 1, t)
        }
        XCTAssertEqual(controller.state, .cornerTurn)
        // Short creep: already stopped where a 90 degree corner would still creep.
        let stopAt = 100 + C.sharpCornerCreepMs
        XCTAssertTrue(isStop(frame(Self.lost(stopAt), 1, stopAt)))
        let spinAt = stopAt + C.pivotStopMs
        controller.setHeading(0)
        let c = frame(Self.lost(spinAt), 1, spinAt)
        XCTAssertTrue(c.getLeft() < 0 && c.getRight() > 0)
        return spinAt
    }

    func testSharpCornerShortCreepThenSpin() {
        _ = reachSharpLeftCorner()
        XCTAssertTrue(C.sharpCornerCreepMs < C.cornerCreepMs)
    }

    func testSharpCornerAcceptsNewLineAt130Degrees() {
        let spinAt = reachSharpLeftCorner()
        controller.setHeading(130)
        _ = frame(Self.tilted(spinAt + 50, -5), 1, spinAt + 50)
        XCTAssertEqual(controller.state, .recovering)
    }

    func testSharpCornerStillIgnoresTheOldTrack() {
        let spinAt = reachSharpLeftCorner()
        // Turned 160 degrees left; the line 20 degrees further left points straight back.
        controller.setHeading(160)
        _ = frame(Self.tilted(spinAt + 50, -20), 1, spinAt + 50)
        XCTAssertEqual(controller.state, .cornerTurn)
    }

    func testSharpCornerSpinsCalmNearItsAngle() {
        let spinAt = reachSharpLeftCorner()
        controller.setHeading(40)
        _ = frame(Self.lost(spinAt + 300), 1, spinAt + 300)
        XCTAssertEqual(controller.spinMs(nowMs: spinAt + 300), 300)
        controller.setHeading(100)
        _ = frame(Self.lost(spinAt + 600), 1, spinAt + 600)
        XCTAssertEqual(controller.spinMs(nowMs: spinAt + 600), 0)
    }

    func testCornerFarAheadKeepsFollowing() {
        startRunning()
        for i in 0..<5 { _ = frame(Self.withCorner(Int64(i) * 50, 0.5, 0), 1, Int64(i) * 50) }
        XCTAssertEqual(controller.state, .tracking)
    }

    func testCornerReachedCreepsStopsThenSpinsToward() {
        reachLeftCorner()
        let stopAt = 100 + C.cornerCreepMs
        XCTAssertTrue(isStop(frame(Self.tilted(stopAt, 0), 1, stopAt)))
        let spinAt = stopAt + C.pivotStopMs
        let c = frame(Self.tilted(spinAt, 0), 1, spinAt)
        XCTAssertTrue(c.getLeft() < 0 && c.getRight() > 0)
        XCTAssertEqual(controller.state, .cornerTurn)
    }

    func testCornerTurnEndsWhenNewLineIsLinedUp() {
        reachLeftCorner()
        let spinAt = 100 + C.cornerCreepMs + C.pivotStopMs
        _ = frame(Self.tilted(spinAt, 70), 1, spinAt)
        XCTAssertEqual(controller.state, .cornerTurn)
        let c = frame(Self.tilted(spinAt + 50, 5), 1, spinAt + 50)
        XCTAssertEqual(controller.state, .recovering)
        XCTAssertTrue(c.getLeft() > 0 && c.getRight() > 0)
    }

    func testCornerTurnStopsAfterTimeout() {
        reachLeftCorner()
        let end = 100 + C.cornerCreepMs + C.pivotStopMs + C.pivotTimeoutMs
        XCTAssertTrue(isStop(frame(Self.lost(end), 1, end)))
        XCTAssertEqual(controller.stopReason, .lineEnded)
    }

    func testLineLostOnStraightCreepsForward() {
        startRunning()
        _ = frame(Self.seen(0), 1, 0)
        let c = frame(Self.lost(50), 1, 50)
        XCTAssertEqual(Double(c.getLeft()), LineSteering.searchSpeed, accuracy: 1e-6)
        XCTAssertEqual(Double(c.getRight()), LineSteering.searchSpeed, accuracy: 1e-6)
    }

    func testLineNeverSeenStaysStill() {
        startRunning()
        XCTAssertTrue(isStop(frame(Self.lost(0), 1, 0)))
        XCTAssertEqual(controller.state, .lineLost)
    }

    func testRestartForgetsLastSide() {
        startRunning()
        _ = frame(Self.seenRight(0), 1, 0)
        controller.stop(.user)
        XCTAssertTrue(controller.start())
        XCTAssertTrue(isStop(frame(Self.lost(50), 1, 50)))
    }

    func testLineEndsAfterTimeout() {
        startRunning()
        _ = frame(Self.seen(0), 1, 0)
        _ = frame(Self.lost(50), 1, 50)
        _ = frame(Self.lost(300), 1, 300)
        XCTAssertEqual(controller.state, .lineLost)
        _ = frame(Self.lost(600), 1, 50 + C.lineLostTimeoutMs)
        XCTAssertEqual(controller.state, .stopped)
        XCTAssertEqual(controller.stopReason, .lineEnded)
        XCTAssertTrue(isStop(frame(Self.seen(700), 1, 700)))
    }

    func testLineBackInTimeRecoversWithSlowerSpeed() {
        startRunning()
        let normal = frame(Self.seen(0), 1, 0)
        _ = frame(Self.lost(50), 1, 50)
        let back = frame(Self.seen(100), 1, 100)
        XCTAssertEqual(controller.state, .recovering)
        XCTAssertTrue(back.getLeft() < normal.getLeft())
        _ = frame(Self.seen(600), 1, 100 + C.recoverRampMs)
        XCTAssertEqual(controller.state, .tracking)
    }

    func testWatchdogStopsOnCameraStall() {
        startRunning()
        XCTAssertTrue(controller.check(nowMs: 1000, lastFrameMs: 1000 - C.cameraTimeoutMs - 1, connected: true))
        XCTAssertEqual(controller.state, .error)
        XCTAssertEqual(controller.stopReason, .cameraStalled)
    }

    func testWatchdogStopsOnConnectionLoss() {
        startRunning()
        XCTAssertTrue(controller.check(nowMs: 1000, lastFrameMs: 1000, connected: false))
        XCTAssertEqual(controller.stopReason, .connectionLost)
    }

    func testWatchdogEndsLineWithoutFrames() {
        startRunning()
        _ = frame(Self.lost(0), 1, 0)
        XCTAssertTrue(controller.check(nowMs: C.lineLostTimeoutMs, lastFrameMs: 400, connected: true))
        XCTAssertEqual(controller.stopReason, .lineEnded)
    }

    func testWatchdogIgnoresWhenNotRunning() {
        controller.onCameraReady()
        XCTAssertFalse(controller.check(nowMs: 10_000, lastFrameMs: 0, connected: false))
        XCTAssertEqual(controller.state, .ready)
    }

    func testStoppedAndErrorStatesNeverDrive() {
        startRunning()
        controller.stop(.user)
        XCTAssertEqual(controller.state, .stopped)
        XCTAssertTrue(isStop(frame(Self.seen(0), 1, 0)))
        controller.start()
        controller.stop(.error)
        XCTAssertEqual(controller.state, .error)
        XCTAssertTrue(isStop(frame(Self.seen(10), 1, 10)))
    }

    func testRestartAfterLineEndedWorks() {
        startRunning()
        controller.stop(.lineEnded)
        XCTAssertTrue(controller.start())
        XCTAssertEqual(controller.state, .tracking)
        XCTAssertEqual(controller.stopReason, .none)
    }

    func testStateFlags() {
        XCTAssertTrue(LineFollowerState.lineLost.isRunning)
        XCTAssertTrue(LineFollowerState.pivoting.isRunning)
        XCTAssertTrue(LineFollowerState.cornerTurn.isRunning)
        XCTAssertTrue(LineFollowerState.recovering.isRunning)
        XCTAssertFalse(LineFollowerState.stopped.isRunning)
    }
}
