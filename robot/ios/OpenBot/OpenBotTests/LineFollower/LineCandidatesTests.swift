import XCTest
@testable import OpenBot

final class LineCandidatesTests: XCTestCase {

    func testFullRoiKeepsTheBiggestBlobs() {
        let c = LineCandidates()
        c.clear(320, 180)
        for i in 0..<LineCandidates.maxPerRoi { c.add(0, Float(i), 0, Float(10 + i), 5) }
        c.add(0, 99, 0, 1, 5)
        c.add(0, 100, 0, 500, 5)
        XCTAssertEqual(c.count[0], LineCandidates.maxPerRoi)
        var hasBig = false
        for i in 0..<c.count[0] {
            if c.x[0][i] == 100 { hasBig = true }
            XCTAssertFalse(c.x[0][i] == 99)
        }
        XCTAssertTrue(hasBig)
    }

    func testClearResetsCounts() {
        let c = LineCandidates()
        c.clear(320, 180)
        c.add(1, 5, 5, 50, 5)
        c.clear(640, 360)
        XCTAssertEqual(c.count[1], 0)
        XCTAssertEqual(c.imageWidth, 640)
    }

    func testRoiRowsFollowPercentages() {
        let s = LineFollowerSettings()
        let rows = s.roiRows(imageHeight: 180)
        XCTAssertEqual(rows.top, [142, 106, 70])
        XCTAssertEqual(rows.bottom, [164, 128, 92])
    }

    func testRoiCsvRoundTripAndRejectsBadOrder() {
        let s = LineFollowerSettings()
        s.roiFromCsv("90,60,30,10")
        XCTAssertEqual(s.roiToCsv(), "90,60,30,10")
        s.roiFromCsv("30,60,90,10")
        XCTAssertEqual(s.roiToCsv(), "85,65,45,12")
        s.roiFromCsv(nil)
        XCTAssertEqual(s.roiToCsv(), "85,65,45,12")
    }
}
