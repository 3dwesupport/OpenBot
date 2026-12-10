import XCTest
@testable import OpenBot

final class LineTrackerTests: XCTestCase {
    private let w = 320
    private let h = 180
    private let roiY: [Float] = [153, 117, 81]

    private var tracker = LineTracker()
    private var c = LineCandidates()
    private var topDown = BirdsEyeMapper(imageWidth: 320, imageHeight: 180, hfovDeg: 65, tiltDownDeg: 90)

    override func setUp() {
        tracker = LineTracker()
        c = LineCandidates()
        topDown = BirdsEyeMapper(imageWidth: w, imageHeight: h, hfovDeg: 65, tiltDownDeg: 90)
    }

    private func update(_ timestampMs: Int64) -> LineTrackingResult {
        tracker.update(c, mapper: topDown, timestampMs: timestampMs)
    }

    private func update(_ path: LinePath, _ timestampMs: Int64) -> LineTrackingResult {
        tracker.update(c, path: path, mapper: topDown, timestampMs: timestampMs)
    }

    /// One blob per ROI at the given x; NaN means no blob in that ROI.
    private func frame(_ bottom: Float, _ middle: Float, _ top: Float) {
        c.clear(w, h)
        let xs = [bottom, middle, top]
        for i in 0..<3 where !xs[i].isNaN {
            c.add(i, xs[i], roiY[i], 200, 12)
        }
    }

    func testCentredStraightLineZeroPositionAndAngle() {
        frame(159.5, 159.5, 159.5)
        let r = update(0)
        XCTAssertTrue(r.detected)
        XCTAssertEqual(r.positionPct, 0, accuracy: 0.5)
        XCTAssertEqual(r.angleDeg, 0, accuracy: 0.5)
        XCTAssertEqual(r.confidence, 1.0, accuracy: 1e-9)
    }

    func testLineOnTheRightPositivePosition() {
        frame(239.5, 239.5, 239.5)
        let r = update(0)
        XCTAssertEqual(r.positionPct, 50, accuracy: 0.5)
    }

    func testLineBendingRightPositiveAngle() {
        // Top-down: 36 px right per 36 px forward = 45 degrees.
        frame(160, 196, 232)
        let r = update(0)
        XCTAssertEqual(r.angleDeg, 45, accuracy: 0.5)
        XCTAssertEqual(r.curveDeg, 0, accuracy: 0.5)
    }

    func testCurveIsUpperMinusLowerSegmentAngle() {
        frame(160, 160, 196)
        let r = update(0)
        XCTAssertEqual(r.curveDeg, 45, accuracy: 0.5)
    }

    func testNoBlobsNotDetected() {
        frame(.nan, .nan, .nan)
        let r = update(0)
        XCTAssertFalse(r.detected)
        XCTAssertEqual(r.confidence, 0, accuracy: 0)
    }

    func testOnlyTopBlobIsNotEnough() {
        frame(.nan, .nan, 160)
        XCTAssertFalse(update(0).detected)
    }

    func testPicksBlobNearestToLastPosition() {
        frame(100, 100, 100)
        _ = update(0)
        c.clear(w, h)
        c.add(0, 110, roiY[0], 200, 12)
        c.add(0, 300, roiY[0], 900, 12)
        let r = update(33)
        XCTAssertEqual(r.centroidX[0], 110, accuracy: 0.01)
    }

    func testBigJumpIsRejectedWhileRemembered() {
        frame(60, 60, 60)
        _ = update(0)
        frame(300, .nan, .nan)
        XCTAssertFalse(update(33).detected)
    }

    func testAfterMemoryExpiresNewPositionIsAccepted() {
        frame(60, 60, 60)
        _ = update(0)
        frame(300, .nan, .nan)
        let later = LineTracker.memoryMs + 1
        XCTAssertTrue(update(later).detected)
    }

    func testUpperRoiFollowsTheBlobBelow() {
        c.clear(w, h)
        c.add(0, 100, roiY[0], 200, 12)
        c.add(1, 110, roiY[1], 200, 12)
        c.add(1, 250, roiY[1], 200, 12)
        let r = update(0)
        XCTAssertEqual(r.centroidX[1], 110, accuracy: 0.01)
        XCTAssertEqual(r.confidence, 0.8, accuracy: 1e-9)
    }

    // Line bending right through the zones (x 160, 196, 250) and a dark spot next to the top.
    private func curvedLineWithSpot() -> LinePath {
        var mask = [UInt8](repeating: 0, count: w * h)
        for y in 60...170 {
            let x: Double
            if y >= 153 { x = 160 }
            else if y >= 117 { x = Double(160 + (153 - y)) }
            else { x = 196 + Double(117 - y) * 1.5 }
            let xi = Int((x + 0.5).rounded(.down))
            LinePathTests.fill(&mask, xi - 3, y, min(w - 1, xi + 3), y)
        }
        LinePathTests.fill(&mask, 226, 76, 234, 86)
        let path = LinePath()
        path.set(mask, width: w, height: h, top: 60, bottom: 175)
        c.clear(w, h)
        c.add(0, 160, roiY[0], 200, 12, seedX: 160, seedY: 153)
        c.add(1, 196, roiY[1], 200, 12, seedX: 196, seedY: 117)
        c.add(2, 250, roiY[2], 200, 12, seedX: 250, seedY: 81)
        c.add(2, 230, roiY[2], 200, 12, seedX: 230, seedY: 81)
        return path
    }

    func testUpperZoneIgnoresDarkSpotNotJoinedToTheLine() {
        let path = curvedLineWithSpot()
        XCTAssertEqual(update(path, 0).centroidX[2], 250, accuracy: 0.01)
    }

    func testWithoutPathDarkSpotNearTheGuessWins() {
        _ = curvedLineWithSpot()
        XCTAssertEqual(update(0).centroidX[2], 230, accuracy: 0.01)
    }

    func testLTurnAheadReportsLeftCorner() {
        var mask = [UInt8](repeating: 0, count: w * h)
        LinePathTests.fill(&mask, 158, 88, 162, 170)
        LinePathTests.fill(&mask, 60, 88, 162, 92)
        let path = LinePath()
        path.set(mask, width: w, height: h, top: 60, bottom: 175)
        c.clear(w, h)
        c.add(0, 160, roiY[0], 200, 12, seedX: 160, seedY: 153)
        c.add(1, 160, roiY[1], 200, 12, seedX: 160, seedY: 117)
        let r = update(path, 0)
        XCTAssertTrue(r.hasCorner)
        XCTAssertEqual(r.cornerTurnDeg, -90, accuracy: 10)
        XCTAssertEqual(r.cornerRowPct, 0.5, accuracy: 0.05)
        XCTAssertEqual(r.curveDeg, -90, accuracy: 10)
        XCTAssertEqual(r.endX, 61, accuracy: 3)
    }

    func testCrossingIsNotACorner() {
        var mask = [UInt8](repeating: 0, count: w * h)
        LinePathTests.fill(&mask, 157, 60, 163, 170)
        LinePathTests.fill(&mask, 0, 97, w - 1, 103)
        let path = LinePath()
        path.set(mask, width: w, height: h, top: 60, bottom: 175)
        frame(160, 160, 160)
        let r = update(path, 0)
        XCTAssertFalse(r.hasCorner)
    }

    private func barAhead(_ barLeft: Int, _ barRight: Int) -> LineTrackingResult {
        var mask = [UInt8](repeating: 0, count: w * h)
        LinePathTests.fill(&mask, 157, 100, 163, 170)
        LinePathTests.fill(&mask, barLeft, 94, barRight, 100)
        let path = LinePath()
        path.set(mask, width: w, height: h, top: 60, bottom: 175)
        c.clear(w, h)
        c.add(0, 160, roiY[0], 200, 7, seedX: 160, seedY: 153)
        c.add(1, 160, roiY[1], 200, 7, seedX: 160, seedY: 117)
        return update(path, 0)
    }

    func testTJunctionTurnsLeft() {
        let r = barAhead(40, 280)
        XCTAssertTrue(r.hasCorner)
        XCTAssertEqual(r.cornerTurnDeg, LineTracker.junctionTurnDeg, accuracy: 1e-9)
        XCTAssertEqual(r.cornerY, 97, accuracy: 4)
        XCTAssertTrue(r.endPositionPct < 0)
    }

    func testRightCornerIsNotAJunction() {
        let r = barAhead(157, 300)
        XCTAssertTrue(r.hasCorner)
        XCTAssertTrue(r.cornerTurnDeg > 0)
    }

    func testStraightLineHasEndButNoCorner() {
        var mask = [UInt8](repeating: 0, count: w * h)
        LinePathTests.fill(&mask, 158, 60, 162, 170)
        let path = LinePath()
        path.set(mask, width: w, height: h, top: 60, bottom: 175)
        frame(160, 160, 160)
        let r = update(path, 0)
        XCTAssertFalse(r.hasCorner)
        XCTAssertEqual(r.endY, 61, accuracy: 3)
    }

    func testThinSeamIsIgnoredOnceTapeWidthIsKnown() {
        frame(160, 160, 160)
        _ = update(0)
        c.clear(w, h)
        c.add(0, 150, roiY[0], 40, 3)
        c.add(0, 200, roiY[0], 200, 12)
        XCTAssertEqual(update(50).centroidX[0], 200, accuracy: 0.01)
    }

    func testSmallSpeckIsIgnoredOnceTapeWidthIsKnown() {
        frame(160, 160, 160)
        _ = update(0)
        c.clear(w, h)
        // As wide as the tape but tiny (a seam crossing): skipped.
        c.add(0, 150, roiY[0], 30, 12)
        c.add(0, 200, roiY[0], 200, 12)
        XCTAssertEqual(update(50).centroidX[0], 200, accuracy: 0.01)
    }

    func testWideSlantedTapeIsNotTakenForASpeck() {
        // Wide tape cut by a short zone: area is far below width squared.
        c.clear(w, h)
        c.add(0, 160, roiY[0], 1100, 55)
        _ = update(0)
        c.clear(w, h)
        c.add(0, 170, roiY[0], 1000, 60)
        XCTAssertTrue(update(50).roiFound[0])
    }

    func testFitAngleNeedsTwoPoints() {
        let pts: [GroundPoint?] = [(5, 5), nil, nil]
        XCTAssertEqual(LineTracker.fitAngle(pts), 0, accuracy: 0)
    }
}
