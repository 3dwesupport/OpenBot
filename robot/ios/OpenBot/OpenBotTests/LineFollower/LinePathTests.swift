import XCTest
@testable import OpenBot

final class LinePathTests: XCTestCase {
    static let w = 320
    static let h = 180

    private var mask = [UInt8]()
    private var path = LinePath()

    override func setUp() {
        mask = [UInt8](repeating: 0, count: LinePathTests.w * LinePathTests.h)
        path = LinePath()
    }

    static func fill(_ mask: inout [UInt8], _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) {
        for y in y0...y1 {
            for x in x0...x1 { mask[y * w + x] = 255 }
        }
    }

    func testStraightLineEndsAtTopWithoutCorner() {
        LinePathTests.fill(&mask, 158, 60, 162, 170)
        path.set(mask, width: LinePathTests.w, height: LinePathTests.h, top: 60, bottom: 175)
        XCTAssertTrue(path.trace(160, 165, startX: 160, startY: 165))
        XCTAssertEqual(path.endX, 160, accuracy: 1.5)
        XCTAssertEqual(path.endY, 61, accuracy: 2)
        XCTAssertTrue(path.cornerOffset < 3)
    }

    func testLTurnFindsCornerAndEnd() {
        LinePathTests.fill(&mask, 158, 88, 162, 170)
        LinePathTests.fill(&mask, 60, 88, 162, 92)
        path.set(mask, width: LinePathTests.w, height: LinePathTests.h, top: 60, bottom: 175)
        XCTAssertTrue(path.trace(160, 165, startX: 160, startY: 165))
        XCTAssertEqual(path.endX, 61, accuracy: 2)
        XCTAssertEqual(path.endY, 90, accuracy: 2)
        XCTAssertEqual(path.cornerX, 160, accuracy: 4)
        XCTAssertEqual(path.cornerY, 90, accuracy: 4)
        XCTAssertTrue(path.cornerOffset > 40)
    }

    func testSeparateBlobIsNotPartOfTheLine() {
        LinePathTests.fill(&mask, 158, 60, 162, 170)
        LinePathTests.fill(&mask, 200, 70, 210, 80)
        path.set(mask, width: LinePathTests.w, height: LinePathTests.h, top: 60, bottom: 175)
        path.trace(160, 165)
        XCTAssertTrue(path.contains(160, 70))
        XCTAssertFalse(path.contains(205, 75))
    }

    func testStartOffTheLineTracesNothing() {
        LinePathTests.fill(&mask, 158, 60, 162, 170)
        path.set(mask, width: LinePathTests.w, height: LinePathTests.h, top: 60, bottom: 175)
        XCTAssertFalse(path.trace(100, 100))
        XCTAssertFalse(path.isTraced)
        XCTAssertTrue(path.endX.isNaN)
    }

    func testRowsOutsideTheRegionAreIgnored() {
        LinePathTests.fill(&mask, 158, 20, 162, 170)
        path.set(mask, width: LinePathTests.w, height: LinePathTests.h, top: 60, bottom: 175)
        path.trace(160, 165)
        XCTAssertEqual(path.endY, 60, accuracy: 2)
        XCTAssertFalse(path.contains(160, 30))
    }
}
