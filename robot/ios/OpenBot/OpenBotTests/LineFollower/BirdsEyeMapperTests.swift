import XCTest
@testable import OpenBot

final class BirdsEyeMapperTests: XCTestCase {

    func testLookingStraightDownIsATopDownView() throws {
        let m = BirdsEyeMapper(imageWidth: 320, imageHeight: 180, hfovDeg: 65, tiltDownDeg: 90)
        let centre = try XCTUnwrap(m.toGround(159.5, 89.5))
        XCTAssertEqual(centre.lateral, 0, accuracy: 1e-6)
        XCTAssertEqual(centre.forward, 0, accuracy: 1e-6)
        // Right of centre is to the right, higher in the picture is further ahead.
        let p = try XCTUnwrap(m.toGround(260, 40))
        XCTAssertTrue(p.lateral > 0)
        XCTAssertTrue(p.forward > 0)
    }

    func testLevelCentreRowIsTheHorizon() {
        let m = BirdsEyeMapper(imageWidth: 320, imageHeight: 180, hfovDeg: 65, tiltDownDeg: 0)
        XCTAssertNil(m.toGround(159.5, 89.5))
        XCTAssertNil(m.toGround(159.5, 10))
        XCTAssertNotNil(m.toGround(159.5, 170))
    }

    func testTiltedCentreRowHitsTheFloorAtHeightOverTan() throws {
        let m = BirdsEyeMapper(imageWidth: 320, imageHeight: 180, hfovDeg: 65, tiltDownDeg: 30)
        let p = try XCTUnwrap(m.toGround(159.5, 89.5))
        let expected = BirdsEyeMapper.defaultHeightCm / tan(30 / 180.0 * Double.pi)
        XCTAssertEqual(p.lateral, 0, accuracy: 1e-9)
        XCTAssertEqual(p.forward, expected, accuracy: 1e-6)
    }

    func testLowerRowsAreCloser() throws {
        let m = BirdsEyeMapper(imageWidth: 320, imageHeight: 180, hfovDeg: 65, tiltDownDeg: 15)
        let near = try XCTUnwrap(m.toGround(160, 170)).forward
        let far = try XCTUnwrap(m.toGround(160, 120)).forward
        XCTAssertTrue(near < far)
    }

    func testTiltedStraightLineStaysStraightOnTheFloor() throws {
        // A floor line parallel to the robot at 5 cm right, seen in perspective.
        let m = BirdsEyeMapper(imageWidth: 320, imageHeight: 180, hfovDeg: 65, tiltDownDeg: 30)
        let focal = 160 / tan(32.5 / 180.0 * Double.pi)
        var pts = [GroundPoint?]()
        let rows = [160.0, 130.0, 100.0]
        for row in rows {
            let z = try XCTUnwrap(m.toGround(159.5, row)).forward
            // Pixel column of the point (5 cm, z): u = cx + focal * x / depth.
            let dy = (row - 89.5) / focal
            let angle = 30 / 180.0 * Double.pi
            let depth = BirdsEyeMapper.defaultHeightCm / (dy * cos(angle) + sin(angle))
            let u = 159.5 + focal * 5 / depth
            let p = try XCTUnwrap(m.toGround(u, row))
            pts.append(p)
            XCTAssertEqual(z, p.forward, accuracy: 1e-6)
        }
        XCTAssertEqual(LineTracker.fitAngle(pts), 0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(pts[0]).lateral, 5, accuracy: 1e-6)
    }
}
