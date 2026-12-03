//
//  OpenBotTests.swift
//  OpenBotTests
//
//  Created by Sparsh Jain on 22/07/22.
//
//

import XCTest
import simd
@testable import OpenBot

class OpenBotTests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testExample() throws {
        // This is an example of a functional test case.
        // Use XCTAssert and related functions to verify your tests produce the correct results.
        // Any test you write for XCTest can be annotated as throws and async.
        // Mark your test throws to produce an unexpected failure when your test encounters an uncaught error.
        // Mark your test async to allow awaiting for asynchronous code to complete. Check the results with assertions afterwards.
    }

    func testPerformanceExample() throws {
        // This is an example of a performance test case.
        self.measure {
            // Put the code you want to measure the time of here.
        }
    }

}

class PointGoalMathTests: XCTestCase {

    // Phone mounted on the robot ~15 cm above the floor, world y is up.
    private let camera = simd_float3(0, 0, 0)

    func testStartingCameraHeightFollowsTheRobotBody() {
        XCTAssertEqual(PointGoalMath.startingCameraHeight(robotInfo: "fRTR_520:v1"), 0.16, accuracy: 1e-6)
        XCTAssertEqual(PointGoalMath.startingCameraHeight(robotInfo: "fRC_CAR:v1"), 0.22, accuracy: 1e-6)
        XCTAssertEqual(PointGoalMath.startingCameraHeight(robotInfo: "fMTV:v1"), 0.23, accuracy: 1e-6)
        XCTAssertEqual(PointGoalMath.startingCameraHeight(robotInfo: "fDIY:v1"), 0.12, accuracy: 1e-6)
        XCTAssertEqual(PointGoalMath.startingCameraHeight(robotInfo: ""), 0.12, accuracy: 1e-6)
    }

    func testRotateVectorKeepsForwardWhenPhoneIsRolled() {
        // Rolled phone (landscape): forward must not collapse to zero.
        let half = Float.pi / 4
        let pose = Pose(tx: 0, ty: 0, tz: 0, qx: 0, qy: 0, qz: sin(half), qw: cos(half))
        let forward = pose.rotateVector(vector: [0, 0, -1])
        XCTAssertEqual(forward[2], -1, accuracy: 1e-5)
        XCTAssertEqual(forward[0], 0, accuracy: 1e-5)
    }

    func testRotateVectorQuarterTurnAroundUp() {
        // A quarter turn around up turns forward (-z) into left (-x).
        let half = Float.pi / 4
        let pose = Pose(tx: 0, ty: 0, tz: 0, qx: 0, qy: sin(half), qz: 0, qw: cos(half))
        let rotated = pose.rotateVector(vector: [0, 0, -1])
        XCTAssertEqual(rotated[0], -1, accuracy: 1e-5)
        XCTAssertEqual(rotated[2], 0, accuracy: 1e-5)
    }

    func testFloorTwoMetersAheadIsAccepted() {
        XCTAssertEqual(PointGoalMath.validate(camera: camera, goal: simd_float3(0, -0.15, -2)), .ok)
    }

    func testTapNotReachingTheFloorIsNotFloor() {
        XCTAssertEqual(PointGoalMath.validate(camera: camera, goal: nil), .notFloor)
    }

    func testWindowOrBuildingAboveCameraIsNotFloor() {
        XCTAssertEqual(PointGoalMath.validate(camera: camera, goal: simd_float3(0, 3, -40)), .notFloor)
    }

    func testGoalUnderTheRobotIsTooClose() {
        XCTAssertEqual(PointGoalMath.validate(camera: camera, goal: simd_float3(0, -0.15, -0.2)), .tooClose)
    }

    func testSpotThirtyCentimetersAwayMeasuresThirtyCentimeters() {
        // Camera 12 cm up; a floor spot 0.3 m ahead is atan(0.12 / 0.3) = 21.8 deg below horizon.
        let angle = atan2(Float(0.12), Float(0.3))
        let origin = simd_float3(0, 0.12, 0)
        let hit = PointGoalMath.intersectFloor(origin: origin, direction: simd_float3(0, -sin(angle), -cos(angle)), floorY: 0)
        XCTAssertNotNil(hit)
        XCTAssertEqual(PointGoalMath.horizontalDistance(origin, hit!), 0.3, accuracy: 1e-4)
        XCTAssertEqual(PointGoalMath.validate(camera: origin, goal: hit), .ok)
    }

    func testSpotTwoMetersToTheSideMeasuresTwoMeters() {
        let angle = atan2(Float(0.12), Float(2.0))
        let hit = PointGoalMath.intersectFloor(origin: simd_float3(0, 0.12, 0), direction: simd_float3(cos(angle), -sin(angle), 0), floorY: 0)
        XCTAssertEqual(hit!.x, 2, accuracy: 1e-3)
        XCTAssertEqual(hit!.z, 0, accuracy: 1e-5)
    }

    func testRayLevelOrUpNeverHitsTheFloor() {
        XCTAssertNil(PointGoalMath.intersectFloor(origin: simd_float3(0, 0.15, 0), direction: simd_float3(0, 0, -1), floorY: 0))
        XCTAssertNil(PointGoalMath.intersectFloor(origin: simd_float3(0, 0.15, 0), direction: simd_normalize(simd_float3(0, 0.5, -1)), floorY: 0))
    }

    func testFarSpotBeyondTrustedRangeIsRejected() {
        let angle = atan2(Float(0.12), Float(8.0))
        XCTAssertNil(PointGoalMath.intersectFloor(origin: simd_float3(0, 0.12, 0), direction: simd_float3(0, -sin(angle), -cos(angle)), floorY: 0))
    }

    func testDistanceIgnoresHeight() {
        XCTAssertEqual(PointGoalMath.horizontalDistance(simd_float3(0, 0, 0), simd_float3(3, -5, 4)), 5, accuracy: 1e-5)
    }

    private let phone = simd_float3(0, 0.12, 0)
    private var twoMetersAhead: simd_float3 { simd_normalize(simd_float3(0, 0, -2) - phone) }

    func testTapHittingTheFloorUsesTheExactHitPoint() {
        let hit = simd_float3(0.05, 0.01, -1.95)
        XCTAssertEqual(PointGoalMath.goalOnFloor(origin: phone, direction: twoMetersAhead, surfaceHit: hit, hitType: .otherPlane, floorY: 0, floorFound: true), hit)
    }

    func testTapOnFurnitureIsNotFloor() {
        let sofa = simd_float3(0, 0.4, -1)
        XCTAssertNil(PointGoalMath.goalOnFloor(origin: phone, direction: twoMetersAhead, surfaceHit: sofa, hitType: .otherPlane, floorY: 0, floorFound: true))
    }

    func testTapOnAWallIsNotFloor() {
        let wall = simd_float3(0, 0.3, -1.5)
        XCTAssertNil(PointGoalMath.goalOnFloor(origin: phone, direction: twoMetersAhead, surfaceHit: wall, hitType: .otherPlane, floorY: 0, floorFound: true))
    }

    func testHitJustAboveTheFloorIsStillFloor() {
        let hit = simd_float3(0, PointGoalMath.floorTolerance - 0.01, -2)
        XCTAssertEqual(PointGoalMath.goalOnFloor(origin: phone, direction: twoMetersAhead, surfaceHit: hit, hitType: .otherPlane, floorY: 0, floorFound: true), hit)
    }

    func testHitBelowTheFloorIsIgnored() {
        let goal = PointGoalMath.goalOnFloor(origin: phone, direction: twoMetersAhead, surfaceHit: simd_float3(0, -0.5, -3), hitType: .otherPlane, floorY: 0, floorFound: true)
        XCTAssertEqual(goal!.y, 0, accuracy: 1e-5)
        XCTAssertEqual(goal!.z, -2, accuracy: 1e-4)
    }

    func testNoHitUsesTheRayOnTheFloor() {
        let goal = PointGoalMath.goalOnFloor(origin: phone, direction: twoMetersAhead, surfaceHit: nil, hitType: .otherPlane, floorY: 0, floorFound: true)
        XCTAssertEqual(goal!.y, 0, accuracy: 1e-5)
        XCTAssertEqual(goal!.z, -2, accuracy: 1e-4)
    }

    func testRobotHeldUpGoalStaysOnTheDetectedFloor() {
        let lifted = simd_float3(0, 1, 0)
        let direction = simd_normalize(simd_float3(0, 0, -2) - lifted)
        let goal = PointGoalMath.goalOnFloor(origin: lifted, direction: direction, surfaceHit: nil, hitType: .otherPlane, floorY: 0, floorFound: true)
        XCTAssertEqual(goal!.y, 0, accuracy: 1e-5)
        XCTAssertEqual(goal!.z, -2, accuracy: 1e-4)
        XCTAssertEqual(PointGoalMath.validate(camera: lifted, goal: goal), .ok)
    }

    func testHitOnTheFloorTooFarAwayIsRejected() {
        let far = simd_float3(0, 0, -8)
        XCTAssertNil(PointGoalMath.goalOnFloor(origin: phone, direction: simd_normalize(far - phone), surfaceHit: far, hitType: .otherPlane, floorY: 0, floorFound: true))
    }

    func testRobotHeldUpFloorNotFoundUsesDepthHit() {
        // Phone lifted to 1 m, so the estimated floor is in the air at 0.88 m; depth hits the real floor.
        let lifted = simd_float3(0, 1, 0)
        let floorHit = simd_float3(0, 0, -2)
        let goal = PointGoalMath.goalOnFloor(origin: lifted, direction: simd_normalize(floorHit - lifted), surfaceHit: floorHit, hitType: .depth, floorY: 0.88, floorFound: false)
        XCTAssertEqual(goal, floorHit)
        XCTAssertEqual(PointGoalMath.validate(camera: lifted, goal: goal), .ok)
    }

    func testFloorNotFoundHitAboveTheEstimateIsNotFloor() {
        let sofa = simd_float3(0, 0.4, -1)
        XCTAssertNil(PointGoalMath.goalOnFloor(origin: phone, direction: twoMetersAhead, surfaceHit: sofa, hitType: .otherPlane, floorY: 0, floorFound: false))
    }

    func testFloorNotFoundJunkFarDepthHitFallsBackToTheRay() {
        let junk = simd_float3(0, -17, -30)
        let goal = PointGoalMath.goalOnFloor(origin: phone, direction: twoMetersAhead, surfaceHit: junk, hitType: .depth, floorY: 0, floorFound: false)
        XCTAssertEqual(goal!.y, 0, accuracy: 1e-5)
        XCTAssertEqual(goal!.z, -2, accuracy: 1e-4)
    }

    func testUpwardPlaneJustAboveTheFloorIsFloorAtFloorHeight() {
        let plane = simd_float3(0, 0.052, -2)
        XCTAssertEqual(PointGoalMath.goalOnFloor(origin: phone, direction: twoMetersAhead, surfaceHit: plane, hitType: .upwardPlane, floorY: 0, floorFound: true), simd_float3(0, 0, -2))
    }

    func testUpwardPlaneWellAboveTheFloorIsNotFloor() {
        let seat = simd_float3(0, 0.15, -2)
        XCTAssertNil(PointGoalMath.goalOnFloor(origin: phone, direction: twoMetersAhead, surfaceHit: seat, hitType: .upwardPlane, floorY: 0, floorFound: true))
    }

    func testRobotHeldUpFloorNotFoundUpwardPlaneHitStaysOnThatPlane() {
        // Estimated floor is in the air; the plane is the real floor.
        let lifted = simd_float3(0, 1, 0)
        let plane = simd_float3(0, 0, -2)
        XCTAssertEqual(PointGoalMath.goalOnFloor(origin: lifted, direction: simd_normalize(plane - lifted), surfaceHit: plane, hitType: .upwardPlane, floorY: 0.88, floorFound: false), plane)
    }

    func testRepeatTapCloseAndSoonOverridesOnTheFloorBelow() {
        XCTAssertTrue(PointGoalMath.isRepeatTap(from: CGPoint(x: 100, y: 200), at: 1, to: CGPoint(x: 130, y: 230), at: 3.5))
        let goal = PointGoalMath.onFloor(simd_float3(0, 0.4, -1), floorY: 0)
        XCTAssertEqual(goal, simd_float3(0, 0, -1))
        XCTAssertEqual(PointGoalMath.validate(camera: phone, goal: goal), .ok)
    }

    func testRepeatTapFarOrLateIsNotAnOverride() {
        XCTAssertFalse(PointGoalMath.isRepeatTap(from: CGPoint(x: 100, y: 200), at: 1, to: CGPoint(x: 200, y: 200), at: 1.5))
        XCTAssertFalse(PointGoalMath.isRepeatTap(from: CGPoint(x: 100, y: 200), at: 1, to: CGPoint(x: 100, y: 200), at: 4.5))
    }

    // Phone mounted in landscape: rolled 90 degrees around its forward axis.
    private let landscape = simd_quatf(angle: .pi / 2, axis: simd_float3(0, 0, -1))
    private let portrait = simd_quatf(angle: 0, axis: simd_float3(0, 1, 0))

    private func yaw(_ orientation: simd_quatf, goal: simd_float3) -> Float {
        PointGoalMath.deltaYaw(position: simd_float3(0, 0, 0), orientation: orientation, goal: goal)
    }

    func testGoalAheadIsZeroYaw() {
        XCTAssertEqual(yaw(portrait, goal: simd_float3(0, -0.15, -1)), 0, accuracy: 1e-4)
        XCTAssertEqual(yaw(landscape, goal: simd_float3(0, -0.15, -1)), 0, accuracy: 1e-4)
    }

    func testGoalToTheSidesIsQuarterTurn() {
        for orientation in [portrait, landscape] {
            XCTAssertEqual(abs(yaw(orientation, goal: simd_float3(1, -0.15, 0))), .pi / 2, accuracy: 1e-4)
            XCTAssertEqual(abs(yaw(orientation, goal: simd_float3(-1, -0.15, 0))), .pi / 2, accuracy: 1e-4)
            XCTAssertNotEqual(yaw(orientation, goal: simd_float3(1, -0.15, 0)).sign, yaw(orientation, goal: simd_float3(-1, -0.15, 0)).sign)
        }
    }

    func testGoalBehindIsHalfTurn() {
        XCTAssertEqual(abs(yaw(landscape, goal: simd_float3(0, -0.15, 1))), .pi, accuracy: 1e-4)
    }

    func testRobotTurnedTowardGoalIsZeroYaw() {
        // Robot turned 90 degrees left (and phone still in landscape) facing a goal on its left.
        let turned = simd_quatf(angle: .pi / 2, axis: simd_float3(0, 1, 0)) * landscape
        XCTAssertEqual(yaw(turned, goal: simd_float3(-1, -0.15, 0)), 0, accuracy: 1e-4)
    }
}

class ArrivalCheckTests: XCTestCase {

    func testFarAwayNotArrived() {
        var check = ArrivalCheck()
        XCTAssertFalse(check.hasArrived(distance: 2, deltaYaw: 0))
    }

    func testWithinTenCentimetersArrived() {
        var check = ArrivalCheck()
        XCTAssertTrue(check.hasArrived(distance: 0.09, deltaYaw: 0))
    }

    func testCloseAndStillAheadKeepsDriving() {
        var check = ArrivalCheck()
        XCTAssertFalse(check.hasArrived(distance: 0.25, deltaYaw: 0.2))
        XCTAssertFalse(check.hasArrived(distance: 0.18, deltaYaw: 0.3))
    }

    func testPassedTheGoalSidewaysArrived() {
        var check = ArrivalCheck()
        XCTAssertTrue(check.hasArrived(distance: 0.20, deltaYaw: 100 * Float.pi / 180))
    }

    func testStartingWithGoalBehindFarAwayKeepsDriving() {
        var check = ArrivalCheck()
        XCTAssertFalse(check.hasArrived(distance: 1.5, deltaYaw: Float.pi))
    }

    func testGettingFurtherAwayAfterClosestPointArrived() {
        var check = ArrivalCheck()
        XCTAssertFalse(check.hasArrived(distance: 0.22, deltaYaw: 0.4))
        XCTAssertFalse(check.hasArrived(distance: 0.15, deltaYaw: 0.8))
        XCTAssertTrue(check.hasArrived(distance: 0.19, deltaYaw: 0.9))
    }

    func testSmallNoiseNearClosestPointIsNotMovingAway() {
        var check = ArrivalCheck()
        XCTAssertFalse(check.hasArrived(distance: 0.20, deltaYaw: 0.2))
        XCTAssertFalse(check.hasArrived(distance: 0.21, deltaYaw: 0.2))
    }

    // Floor at 0 m, larger table at 0.7 m.
    private let floorAndLargerTable: [(y: Float, area: Float)] = [(0, 1), (0.7, 3)]

    func testRobotHeldUpFloorAndLargerTablePicksFloor() {
        XCTAssertEqual(PointGoalMath.pickFloorY(planes: floorAndLargerTable, cameraY: 1.2, lockedFloorY: nil)!, 0, accuracy: 1e-6)
    }

    func testRobotOnFloorFloorAndLargerTableLocksFloor() {
        let floorY = PointGoalMath.pickFloorY(planes: floorAndLargerTable, cameraY: 0.12, lockedFloorY: nil)
        XCTAssertEqual(floorY!, 0, accuracy: 1e-6)
        // Lifted over the table: floor stays locked.
        let tableOnly: [(y: Float, area: Float)] = [(0.7, 5)]
        XCTAssertEqual(PointGoalMath.pickFloorY(planes: tableOnly, cameraY: 1.2, lockedFloorY: floorY)!, 0, accuracy: 1e-6)
    }

    func testNoPlanesNoFloor() {
        XCTAssertNil(PointGoalMath.pickFloorY(planes: [], cameraY: 0, lockedFloorY: nil))
    }
}

class DrawingMathTests: XCTestCase {
    // ARKit floor coordinates are (x, z); a robot facing -z looks "up" the drawing.
    let facingMinusZ = SIMD2<Float>(0, -1)

    func testEveryShapeIsOneLineInsideTheUnitBox() {
        for shape in DrawingShape.allCases {
            let path = DrawingMath.prepare(shape.points)
            XCTAssertNotNil(path, "\(shape)")
            XCTAssertGreaterThanOrEqual(path!.count, 3, "\(shape)")
            for p in path! {
                XCTAssertTrue((-1e-6...1 + 1e-6).contains(p.x) && (-1e-6...1 + 1e-6).contains(p.y), "\(shape) \(p)")
            }
        }
    }

    func testSquareKeepsItsFiveCorners() {
        XCTAssertEqual(DrawingMath.prepare(DrawingShape.square.points)?.count, 5)
    }

    func testWobblyStraightStrokeBecomesOneLine() {
        let stroke = (0...50).map { CGPoint(x: CGFloat($0) * 4, y: CGFloat($0 % 2)) }
        XCTAssertEqual(DrawingMath.prepare(stroke)?.count, 2)
    }

    func testDotIsTooSmallToDraw() {
        XCTAssertNil(DrawingMath.prepare([CGPoint(x: 5, y: 5), CGPoint(x: 5, y: 5)]))
    }

    func testDrawingStartsUnderThePhoneAndUpIsForward() {
        // Square: starts bottom-left, first line goes up.
        let path = DrawingMath.prepare(DrawingShape.square.points)!
        let start = DrawingMath.floorPoint(camera: simd_float3(1, 0.15, 2))
        let points = DrawingMath.floorWaypoints(unit: path, size: 0.5, start: start, forward: facingMinusZ)
        XCTAssertEqual(points[0].x, 1, accuracy: 1e-5)
        XCTAssertEqual(points[0].y, 2, accuracy: 1e-5)
        // Up the screen = 0.5 m ahead (-z).
        XCTAssertEqual(points[1].x, 1, accuracy: 1e-5)
        XCTAssertEqual(points[1].y, 1.5, accuracy: 1e-5)
        // Then right on the screen = +x when facing -z.
        XCTAssertEqual(points[2].x, 1.5, accuracy: 1e-5)
        XCTAssertEqual(points[2].y, 1.5, accuracy: 1e-5)
    }

    func testFloorPointMapsBackIntoTheDrawing() {
        let path = DrawingMath.prepare(DrawingShape.house.points)!
        let points = DrawingMath.floorWaypoints(unit: path, size: 0.4, start: SIMD2<Float>(0.3, -0.2), forward: SIMD2<Float>(0.6, 0.8))
        for (floor, unit) in zip(points, path) {
            let back = DrawingMath.unitPoint(floor: floor, unitStart: path[0], size: 0.4, start: points[0], forward: SIMD2<Float>(0.6, 0.8))
            XCTAssertEqual(back.x, unit.x, accuracy: 1e-5)
            XCTAssertEqual(back.y, unit.y, accuracy: 1e-5)
        }
    }

    func testHeadingErrorIsPositiveToTheLeft() {
        // Facing -z, the left side is -x.
        XCTAssertEqual(DrawingMath.headingError(forward: facingMinusZ, direction: SIMD2<Float>(-1, 0)), .pi / 2, accuracy: 1e-5)
        XCTAssertEqual(DrawingMath.headingError(forward: facingMinusZ, direction: SIMD2<Float>(1, 0)), -.pi / 2, accuracy: 1e-5)
        XCTAssertEqual(DrawingMath.headingError(forward: facingMinusZ, direction: facingMinusZ), 0, accuracy: 1e-6)
    }

    private func motors(_ command: DrawingCommand) -> (left: Float, right: Float)? {
        guard case let .motors(left, right) = command else {
            XCTFail("expected motors, got \(command)")
            return nil
        }
        return (left, right)
    }

    func testControllerDrivesStraightWhenFacingTheCorner() {
        var controller = DrawingController(waypoints: [SIMD2<Float>(0, 0), SIMD2<Float>(0, -0.4)])
        guard let m = motors(controller.step(point: SIMD2<Float>(0, 0), forward: facingMinusZ)) else {
            return
        }
        XCTAssertGreaterThan(m.left, 0)
        XCTAssertEqual(m.left, m.right, accuracy: 1e-5)
    }

    func testControllerTurnsLeftForACornerOnTheLeft() {
        // Turning left swings the point under the camera to the left.
        var controller = DrawingController(waypoints: [SIMD2<Float>(0, 0), SIMD2<Float>(-0.4, 0)])
        guard let m = motors(controller.step(point: SIMD2<Float>(0, 0), forward: facingMinusZ)) else {
            return
        }
        XCTAssertLessThan(m.left, 0)
        XCTAssertGreaterThan(m.right, 0)
    }

    func testControllerTurnsRightForACornerOnTheRight() {
        var controller = DrawingController(waypoints: [SIMD2<Float>(0, 0), SIMD2<Float>(0.4, 0)])
        guard let m = motors(controller.step(point: SIMD2<Float>(0, 0), forward: facingMinusZ)) else {
            return
        }
        XCTAssertGreaterThan(m.left, 0)
        XCTAssertLessThan(m.right, 0)
    }

    func testControllerSteersBackOntoTheLine() {
        // Right of the line: the right wheels speed up to steer left.
        var controller = DrawingController(waypoints: [SIMD2<Float>(0, 0), SIMD2<Float>(0, -0.4)])
        guard let m = motors(controller.step(point: SIMD2<Float>(0.02, -0.1), forward: facingMinusZ)) else {
            return
        }
        XCTAssertGreaterThan(m.right, m.left)
        XCTAssertGreaterThan(m.left + m.right, 0)
    }

    func testControllerBacksUpForACornerBehind() {
        var controller = DrawingController(waypoints: [SIMD2<Float>(0, 0), SIMD2<Float>(0, 0.4)])
        guard let m = motors(controller.step(point: SIMD2<Float>(0, 0), forward: facingMinusZ)) else {
            return
        }
        XCTAssertLessThan(m.left, 0)
        XCTAssertLessThan(m.right, 0)
    }

    func testControllerMovesOnAfterPassingACornerAndFinishes() {
        var controller = DrawingController(waypoints: [SIMD2<Float>(0, 0), SIMD2<Float>(0, -0.4), SIMD2<Float>(0.4, -0.4)])
        _ = controller.step(point: SIMD2<Float>(0, 0), forward: facingMinusZ)
        XCTAssertEqual(controller.currentLine, 1)
        // Slightly past the first corner: next line, swinging right.
        guard let m = motors(controller.step(point: SIMD2<Float>(0, -0.41), forward: facingMinusZ)) else {
            return
        }
        XCTAssertEqual(controller.currentLine, 2)
        XCTAssertGreaterThan(m.left, m.right)
        // At the last corner: done.
        XCTAssertEqual(controller.step(point: SIMD2<Float>(0.4, -0.4), forward: SIMD2<Float>(1, 0)), .finished)
        XCTAssertTrue(controller.isFinished)
    }

    /// Simulates a four-wheel robot whose camera is `cameraAhead` in front of its turning center, drawing `shape`.
    /// Commands reach the wheels `delay` seconds late, like over Bluetooth. Returns the camera's path and the corners.
    private func simulate(_ shape: DrawingShape, cameraAhead: Float, trackWidth: Float, delay: Float = 0.1)
        -> (corners: [SIMD2<Float>], reached: [SIMD2<Float>], path: [SIMD2<Float>], finished: Bool) {
        let maxSpeed: Float = 0.15, dt: Float = 1.0 / 30
        var center = SIMD2<Float>(0, cameraAhead)
        var heading = atan2(facingMinusZ.y, facingMinusZ.x)
        var forward: SIMD2<Float> { SIMD2<Float>(cos(heading), sin(heading)) }
        var point: SIMD2<Float> { center + forward * cameraAhead }

        let unit = DrawingMath.prepare(shape.points)!
        let corners = DrawingMath.floorWaypoints(unit: unit, size: 0.4, start: point, forward: forward)
        var controller = DrawingController(waypoints: corners)
        var pending = Array(repeating: (left: Float(0), right: Float(0)), count: Int((delay / dt).rounded()) + 1)
        var reached = [point], path = [point]
        var lastLine = controller.currentLine
        for _ in 0..<30 * 180 {
            let command = controller.step(point: point, forward: forward)
            if controller.currentLine != lastLine {
                lastLine = controller.currentLine
                reached.append(point)
            }
            guard case let .motors(left, right) = command else {
                break
            }
            pending.append((left, right))
            let applied = pending.removeFirst()
            let l = max(-1, min(1, applied.left)) * maxSpeed, r = max(-1, min(1, applied.right)) * maxSpeed
            center += forward * ((l + r) / 2) * dt
            // Turning left decreases the heading angle in ARKit's (x, z) seen from above.
            heading -= (r - l) / trackWidth * dt
            path.append(point)
        }
        reached.append(point)
        return (corners, reached, path, controller.isFinished)
    }

    /// Largest distance from a point of `path` to the nearest line of the drawing.
    private func worstDeviation(_ path: [SIMD2<Float>], from corners: [SIMD2<Float>]) -> Float {
        path.map { p in
            zip(corners, corners.dropFirst()).map { a, b -> Float in
                let d = b - a
                let t = max(0, min(1, simd_dot(p - a, d) / simd_length_squared(d)))
                return simd_distance(p, a + d * t)
            }.min()!
        }.max()!
    }

    func testSimulatedRobotDrawsEveryShapeUnderThePhone() {
        // Different camera positions and wheel slip (a wider effective track turns slower): no tuning needed.
        for (ahead, track) in [(Float(0.1), Float(0.3)), (0.06, 0.2), (0.15, 0.45)] {
            for shape in DrawingShape.allCases {
                let run = simulate(shape, cameraAhead: ahead, trackWidth: track)
                XCTAssertTrue(run.finished, "\(shape) \(ahead) \(track)")
                XCTAssertEqual(run.reached.count, run.corners.count, "\(shape)")
                for (actual, planned) in zip(run.reached, run.corners) {
                    XCTAssertLessThan(simd_distance(actual, planned), 0.025, "\(shape) \(ahead) \(track)")
                }
                XCTAssertLessThan(worstDeviation(run.path, from: run.corners), 0.03, "\(shape) \(ahead) \(track)")
            }
        }
    }
}
