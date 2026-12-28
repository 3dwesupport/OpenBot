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

/// The same tests as PathPlannerTest, PathFollowerTest, JumpFilterTest and StartFrameTest in the Android app.
class DrawingTests: XCTestCase {
    // MARK: Planning

    func testPlanIsInMetersFromTheStart() {
        // An L: 0.4 of the grid up, then 0.2 to the right.
        let path = PathPlanner.plan(stroke((0.1, 0.9), (0.1, 0.5), (0.3, 0.5)), areaSize: 2)
        XCTAssertEqual(path.count, 2)
        XCTAssertLessThan(simd_distance(path[0], SIMD2<Float>(0, 0.8)), 1e-4)
        XCTAssertLessThan(simd_distance(path[1], SIMD2<Float>(0.4, 0.8)), 1e-4)
    }

    func testWobblyStraightStrokeBecomesOneLine() {
        let wobbly = (0...50).map { CGPoint(x: CGFloat($0) / 50, y: 0.005 * CGFloat($0 % 2)) }
        XCTAssertEqual(PathPlanner.plan(wobbly, areaSize: 1).count, 1)
    }

    func testShortLineIsOnlyDrivenOnALargerArea() {
        let short = stroke((0.5, 0.5), (0.6, 0.5))
        XCTAssertTrue(PathPlanner.plan(short, areaSize: 1).isEmpty)
        XCTAssertFalse(PathPlanner.plan(short, areaSize: 3).isEmpty)
        XCTAssertTrue(PathPlanner.plan([], areaSize: 1).isEmpty)
    }

    func testDrivingLengthCountsFromTheStart() {
        XCTAssertEqual(PathPlanner.drivingLength([SIMD2<Float>(0, 1), SIMD2<Float>(2, 1)]), 3, accuracy: 1e-4)
        XCTAssertEqual(PathPlanner.drivingLength([]), 0)
    }

    func testRobotFacesWhereTheLineStarts() {
        XCTAssertEqual(startDegrees(stroke((0.5, 0.5), (0.5, 0.1))), 0, accuracy: 0.1)
        XCTAssertEqual(startDegrees(stroke((0.5, 0.5), (0.9, 0.5))), 90, accuracy: 0.1)
        XCTAssertEqual(startDegrees(stroke((0.5, 0.5), (0.1, 0.5))), -90, accuracy: 0.1)
        XCTAssertEqual(abs(startDegrees(stroke((0.5, 0.5), (0.5, 0.9)))), 180, accuracy: 0.1)
        XCTAssertEqual(startDegrees([]), 0)
        // Only two points for the first part, like in a fast stroke.
        let fast = [CGPoint(x: 0.1, y: 0.6), CGPoint(x: 0.4, y: 0.6), CGPoint(x: 0.4, y: 0.1)]
        XCTAssertEqual(startDegrees(fast), 90, accuracy: 0.1)
        let shaky = stroke((0.5, 0.8), (0.51, 0.8), (0.51, 0.3))
        XCTAssertEqual(startDegrees(shaky), 0, accuracy: 10)
    }

    private func startDegrees(_ stroke: [CGPoint]) -> Float {
        PathPlanner.startHeading(stroke, areaSize: 1) * 180 / .pi
    }

    // MARK: Following

    func testFacingAlongTheLineDrivesStraightOff() {
        for end in [SIMD2<Float>(0, 1), SIMD2<Float>(1, 0), SIMD2<Float>(-1, 0), SIMD2<Float>(0, -1)] {
            var follower = PathFollower(waypoints: [end], maxSpeed: 0.6)
            let control = follower.update(position: SIMD2<Float>(0, 0), heading: atan2(end.x, end.y))
            XCTAssertGreaterThan(control.left, 0)
            XCTAssertEqual(control.left, control.right, accuracy: 1e-3)
        }
    }

    func testTargetStraightAheadDrivesStraightAtMaxSpeed() {
        var follower = PathFollower(waypoints: [SIMD2<Float>(0, 1)], maxSpeed: 0.75)
        let control = follower.update(position: SIMD2<Float>(0, 0), heading: 0)
        XCTAssertEqual(control.left, 0.75, accuracy: 1e-4)
        XCTAssertEqual(control.right, 0.75, accuracy: 1e-4)
    }

    func testTargetToTheRightLeftWheelFaster() {
        var follower = PathFollower(waypoints: [SIMD2<Float>(1, 1)], maxSpeed: 0.6)
        let control = follower.update(position: SIMD2<Float>(0, 0), heading: 0)
        XCTAssertGreaterThan(control.left, control.right)
    }

    func testTargetBehindRotatesInPlace() {
        var follower = PathFollower(waypoints: [SIMD2<Float>(0.2, -1)], maxSpeed: 0.6)
        let control = follower.update(position: SIMD2<Float>(0, 0), heading: 0)
        XCTAssertGreaterThan(control.left, 0)
        XCTAssertEqual(control.left, -control.right, accuracy: 1e-4)
    }

    func testReachingTheLastWaypointFinishesAndStops() {
        var follower = PathFollower(waypoints: [SIMD2<Float>(0, 1)], maxSpeed: 0.6)
        XCTAssertEqual(follower.update(position: SIMD2<Float>(0, 0.97), heading: 0), .stop)
        XCTAssertEqual(follower.status, .finished)
        XCTAssertEqual(follower.update(position: SIMD2<Float>(0, 0), heading: 0), .stop)
    }

    func testDrivingAwayFromTheTargetIsOffCourse() {
        var follower = PathFollower(waypoints: [SIMD2<Float>(0, 2)], maxSpeed: 0.6)
        _ = follower.update(position: SIMD2<Float>(0, 1), heading: 0)
        XCTAssertEqual(follower.update(position: SIMD2<Float>(0, 0.5), heading: 0), .stop)
        XCTAssertEqual(follower.status, .offCourse)
    }

    func testStuckRobotIsPushedHarder() {
        var follower = PathFollower(waypoints: [SIMD2<Float>(0.2, -1)], maxSpeed: 0.6)
        let first = follower.update(position: SIMD2<Float>(0, 0), heading: 0).left
        var last: Float = 0
        for _ in 0..<60 {
            last = follower.update(position: SIMD2<Float>(0, 0), heading: 0).left
        }
        XCTAssertGreaterThan(last, first + 0.2)
        XCTAssertLessThanOrEqual(last, 1)
    }

    func testNeverMovingIsStuck() {
        var follower = PathFollower(waypoints: [SIMD2<Float>(0, 1)], maxSpeed: 0.6)
        XCTAssertEqual(updateInPlace(&follower, times: 150), .stop)
        XCTAssertEqual(follower.status, .stuck)
    }

    func testSpinningAroundWithoutProgressIsStuck() {
        var follower = PathFollower(waypoints: [SIMD2<Float>(0, 1)], maxSpeed: 0.6)
        for i in 0..<310 {
            _ = follower.update(position: SIMD2<Float>(0, 0), heading: 0.1 * Float(i))
        }
        XCTAssertEqual(follower.status, .stuck)
    }

    func testPausingDoesNotCountAsStuck() {
        var follower = PathFollower(waypoints: [SIMD2<Float>(0, 1)], maxSpeed: 0.6)
        for _ in 0..<5 {
            _ = updateInPlace(&follower, times: 50)
            follower.resume()
        }
        XCTAssertEqual(follower.status, .following)
    }

    func testHardTurnDoesNotMakeDrivingFaster() {
        var follower = PathFollower(waypoints: [SIMD2<Float>(0, -1)], maxSpeed: 0.4)
        XCTAssertGreaterThan(abs(updateInPlace(&follower, times: 60).left), 0.6)
        XCTAssertEqual(follower.update(position: SIMD2<Float>(0, 0), heading: .pi).left, 0.4, accuracy: 1e-3)
    }

    func testSlowRobotKeepsTheChosenSpeed() {
        var follower = PathFollower(waypoints: [SIMD2<Float>(0, 3)], maxSpeed: 0.4)
        // 4 cm/s
        for i in 0..<600 {
            let control = follower.update(position: SIMD2<Float>(0, 0.04 * Float(i) / 30), heading: 0)
            XCTAssertEqual(control.left, 0.4, accuracy: 1e-3)
        }
    }

    func testFarFromTheLineIsOffCourse() {
        var follower = PathFollower(waypoints: [SIMD2<Float>(0, 3)], maxSpeed: 0.6)
        _ = follower.update(position: SIMD2<Float>(0, 0), heading: 0)
        // Still getting closer to the end, but 35 cm beside the line.
        _ = follower.update(position: SIMD2<Float>(0.35, 1.5), heading: 0)
        XCTAssertEqual(follower.status, .offCourse)
    }

    private func updateInPlace(_ follower: inout PathFollower, times: Int) -> DriveControl {
        var control = DriveControl.stop
        for _ in 0..<times {
            control = follower.update(position: SIMD2<Float>(0, 0), heading: 0)
        }
        return control
    }

    func testMotorCommandIsLimitedLikeInAndroidsNormalSpeedMode() {
        let command = DriveControl(left: 0.6, right: -1).motorCommand
        XCTAssertTrue((152...153).contains(command.left))
        XCTAssertEqual(command.right, -192)
    }

    func testDriveShapes() {
        let shapes = [
            "L": stroke((0.2, 0.8), (0.2, 0.2), (0.8, 0.2)),
            "square": square,
            "triangle": triangle,
            "zigzag": stroke((0.3, 0.9), (0.7, 0.7), (0.3, 0.5), (0.7, 0.3), (0.3, 0.1)),
            "backwards": stroke((0.2, 0.2), (0.2, 0.8), (0.8, 0.8)),
            "circle": circle,
        ]
        // Slow wheels are dragged along by the others, and the wheels slip in turns.
        let robots = [
            ("TT", SimulatedRobot(minPower: 0.3, slip: 1.5, track: 0.15), Float(0.1)),
            ("520", SimulatedRobot(minPower: 0.48, slip: 1.5, track: 0.15), Float(0.1)),
            ("big", SimulatedRobot(minPower: 0.3, slip: 1.8, track: 0.35), Float(0.2)),
            ("hardly starts turning", SimulatedRobot(minPower: 0, slip: 1, track: 0.15, hasFriction: true), Float(0.2)),
        ]
        for (robotName, robot, tolerance) in robots {
            for (name, stroke) in shapes {
                for speed in [Float(0.4), 0.6, 0.7, 0.75] {
                    assertDrawn(stroke, maxSpeed: speed, robot: robot, tolerance: tolerance, "\(robotName) \(name) \(speed)")
                }
            }
        }
    }

    func testCarSteeringNeverTurnsOnTheSpot() {
        var follower = PathFollower(waypoints: [SIMD2<Float>(0.2, -1)], maxSpeed: 0.6, carSteering: true)
        let control = follower.update(position: SIMD2<Float>(0, 0), heading: 0)
        XCTAssertGreaterThan(control.left, control.right)
        XCTAssertGreaterThan(control.right, 0)
    }

    func testCarSteeringFollowsCornersAndCircles() {
        let robot = SimulatedRobot(minPower: 0.15, slip: 1, track: 0.2, carSteering: true)
        for stroke in [square, circle] {
            for speed in [Float(0.4), 0.6, 0.75] {
                assertDrawn(stroke, maxSpeed: speed, robot: robot, tolerance: 0.2, "car \(speed)")
            }
        }
    }

    // MARK: Jumps of the camera position

    func testTrackingJumpDoesNotFinish() {
        var follower = PathFollower(waypoints: [SIMD2<Float>(0, 3)], maxSpeed: 0.6)
        _ = follower.update(position: SIMD2<Float>(0, 0), heading: 0)
        _ = follower.update(position: SIMD2<Float>(0, 1.5), heading: 0)
        XCTAssertEqual(follower.status, .following)
    }

    func testNormalDrivingIsNotChanged() {
        let positions = (0..<100).map { SIMD2<Float>(0.01, 0.03) * Float($0) }
        XCTAssertLessThan(simd_distance(filtered(positions).last!, positions.last!), 1e-4)
    }

    func testJumpIsTakenOutAndDrivingGoesOn() {
        // Away, a bit further, and back.
        let seen = filtered([SIMD2<Float>(0, 1), SIMD2<Float>(-0.5, 0.4), SIMD2<Float>(-0.5, 0.42), SIMD2<Float>(0, 1.02)])
        for (position, y) in zip(seen, [Float(1), 1, 1.02, 1.02]) {
            XCTAssertLessThan(simd_distance(position, SIMD2<Float>(0, y)), 1e-4)
        }
    }

    func testLongGapBetweenFramesIsNotAJump() {
        var filter = JumpFilter()
        _ = filter.filter(SIMD2<Float>(0, 0), time: 0)
        XCTAssertEqual(filter.filter(SIMD2<Float>(0, 0.3), time: 0.33).y, 0.3, accuracy: 1e-4)
    }

    func testCarriedAwayIsStillSeen() {
        XCTAssertEqual(filtered((0...10).map { SIMD2<Float>(0.2 * Float($0), 0) }).last!.x, 1.8, accuracy: 0.01)
    }

    func testAfterLosingThePositionTheNewOneCounts() {
        var filter = JumpFilter()
        _ = filter.filter(SIMD2<Float>(0, 0), time: 0)
        filter.resume()
        XCTAssertEqual(filter.filter(SIMD2<Float>(0.5, 0), time: 0.033).x, 0.5, accuracy: 1e-4)
    }

    /// One position per camera frame.
    private func filtered(_ positions: [SIMD2<Float>]) -> [SIMD2<Float>] {
        var filter = JumpFilter()
        return positions.enumerated().map { filter.filter($0.element, time: Double($0.offset) * 0.033) }
    }

    // MARK: ARKit poses

    func testPoseIsRelativeToTheStart() {
        // Starts looking along +x, then drives 1 m that way and 0.5 m to its right, and turns right.
        let along = simd_quatf(angle: -.pi / 2, axis: simd_float3(0, 1, 0))
        let start = StartPose(position: simd_float3(3, 0.2, 5), orientation: along, startHeading: 0)
        let turned = simd_quatf(angle: -.pi / 2 - 0.3, axis: simd_float3(0, 1, 0))
        // A phone in portrait instead of landscape is only rolled around its viewing direction.
        for roll in [Float(0), .pi / 2] {
            let phone = turned * simd_quatf(angle: roll, axis: simd_float3(0, 0, 1))
            let (position, heading) = start.relative(position: simd_float3(4, 0.2, 5.5), orientation: phone)
            XCTAssertLessThan(simd_distance(position, SIMD2<Float>(0.5, 1)), 1e-4)
            XCTAssertEqual(heading, 0.3, accuracy: 1e-4)
        }
    }

    func testRobotStartsInTheDirectionOfTheLine() {
        // Half a meter straight ahead, along ARKit's -z.
        let orientation = simd_quatf(angle: 0, axis: simd_float3(0, 1, 0))
        for line in [Float(0), .pi / 2, .pi, -.pi / 2, 0.5] {
            let start = StartPose(position: simd_float3(1, 0.2, 2), orientation: orientation, startHeading: line)
            let (position, heading) = start.relative(position: simd_float3(1, 0.2, 1.5), orientation: orientation)
            XCTAssertLessThan(simd_distance(position, 0.5 * SIMD2<Float>(sin(line), cos(line))), 1e-4)
            XCTAssertEqual(cos(heading - line), 1, accuracy: 1e-4)
        }
    }

    // MARK: Canvas

    func testSizeWheelKeepsToItsSizes() {
        let wheel = SizeWheelView()
        // Nothing saved yet.
        wheel.setSize(0)
        XCTAssertEqual(wheel.size, 1)
        var changes = 0
        wheel.onSizeChanged = { changes += 1 }
        for _ in 0..<6 {
            wheel.accessibilityIncrement()
        }
        XCTAssertEqual(wheel.size, 5)
        XCTAssertEqual(changes, 4)
        wheel.isEnabled = false
        wheel.accessibilityDecrement()
        XCTAssertEqual(wheel.size, 5)
    }

    func testSizeWheelTellsWhenItTurns() {
        let wheel = SizeWheelView()
        var positions: [CGFloat] = []
        wheel.onTurned = { positions.append(wheel.position) }
        wheel.setSize(4)
        XCTAssertEqual(positions, [4])
    }

    func testGridSquaresAreHalfAMeter() {
        XCTAssertEqual(DrawingCanvasView.gridLines(floorSize: 1), [0.5])
        XCTAssertEqual(DrawingCanvasView.gridLines(floorSize: 2), [0.25, 0.5, 0.75])
        for size in SizeWheelView.sizes {
            XCTAssertEqual(DrawingCanvasView.gridLines(floorSize: CGFloat(size)).count, 2 * size - 1)
        }
    }

    func testCanvasHistory() {
        let canvas = DrawingCanvasView()
        var changes = 0
        canvas.onDrawingChanged = { changes += 1 }
        let first = [CGPoint(x: 0.1, y: 0.9), CGPoint(x: 0.1, y: 0.1)], second = [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.9, y: 0.5)]
        canvas.finishStroke(first)
        // An accidental touch doesn't replace the line.
        canvas.finishStroke([CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.5, y: 0.51)])
        XCTAssertEqual(canvas.stroke, first)
        canvas.finishStroke(second)
        canvas.undo()
        XCTAssertEqual(canvas.stroke, first)
        canvas.redo()
        XCTAssertEqual(canvas.stroke, second)
        canvas.clear()
        XCTAssertTrue(canvas.stroke.isEmpty)
        canvas.undo()
        XCTAssertEqual(canvas.stroke, second)
        XCTAssertTrue(canvas.canRedo)
        XCTAssertEqual(changes, 6)
    }

    // MARK: Helpers

    /// A straight-edged stroke through the given points of the grid, as a finger would draw it.
    private func stroke(_ corners: (CGFloat, CGFloat)...) -> [CGPoint] {
        var points = [CGPoint(x: corners[0].0, y: corners[0].1)]
        for (from, to) in zip(corners, corners.dropFirst()) {
            for step in 1...50 {
                let t = CGFloat(step) / 50
                points.append(CGPoint(x: from.0 + t * (to.0 - from.0), y: from.1 + t * (to.1 - from.1)))
            }
        }
        return points
    }

    private var square: [CGPoint] { stroke((0, 1), (0, 0), (1, 0), (1, 1), (0, 1)) }
    private var triangle: [CGPoint] { stroke((0, 1), (1, 1), (0.5, 0), (0, 1)) }
    private var circle: [CGPoint] {
        stride(from: 0.0, through: 360, by: 3).map { degrees -> CGPoint in
            let angle = degrees * .pi / 180
            return CGPoint(x: 0.6 - 0.6 * cos(angle), y: 0.6 - 0.6 * sin(angle))
        }
    }

    /// Plans the stroke, drives it and checks the result.
    private func assertDrawn(_ stroke: [CGPoint], maxSpeed: Float, robot: SimulatedRobot, tolerance: Float, _ name: String) {
        let waypoints = PathPlanner.plan(stroke, areaSize: 1)
        var follower = PathFollower(waypoints: waypoints, maxSpeed: maxSpeed, carSteering: robot.carSteering)
        var robot = robot
        robot.start(heading: PathPlanner.startHeading(stroke, areaSize: 1))
        var worst: Float = 0
        for _ in 0..<3000 where follower.status == .following {
            let seen = robot.seenPose()
            robot.apply(follower.update(position: seen.position, heading: seen.heading))
            worst = max(worst, distance(from: robot.position, to: waypoints))
        }
        XCTAssertEqual(follower.status, .finished, name)
        XCTAssertLessThan(simd_distance(robot.position, waypoints.last!), 0.12, name)
        XCTAssertLessThan(worst, tolerance, name)
    }

    private func distance(from point: SIMD2<Float>, to waypoints: [SIMD2<Float>]) -> Float {
        zip([SIMD2<Float>(0, 0)] + waypoints, waypoints).map { a, b -> Float in
            let d = b - a
            let t = max(0, min(1, simd_dot(point - a, d) / simd_length_squared(d)))
            return simd_distance(point, a + t * d)
        }.min()!
    }
}

/// A robot with motor lag, a camera delay, dragged wheels and slip, at 30 Hz. The same as in PathFollowerTest in the Android app.
private struct SimulatedRobot {
    private static let step: Float = 1 / 30
    private static let motorLag: Float = 0.12
    private static let cameraDelayUpdates = 4
    private static let drag: Float = 0.85
    /// What the robot gets at most.
    private static let maxPower: Float = 0.75
    private static let topSpeed: Float = 0.8
    private static let wheelbase: Float = 0.3

    let minPower: Float
    let slip: Float
    let track: Float
    var carSteering = false
    /// Needs much more power to start turning than to keep turning, and rolls on.
    var hasFriction = false

    private(set) var position = SIMD2<Float>(0, 0)
    private var heading: Float = 0
    private var poses: [(position: SIMD2<Float>, heading: Float)] = []
    private var left: Float = 0, right: Float = 0
    private var rollingSpeed: Float = 0, rollingTurnRate: Float = 0

    init(minPower: Float, slip: Float, track: Float, carSteering: Bool = false, hasFriction: Bool = false) {
        self.minPower = minPower
        self.slip = slip
        self.track = track
        self.carSteering = carSteering
        self.hasFriction = hasFriction
    }

    mutating func start(heading: Float) {
        self.heading = heading
        poses = Array(repeating: (position, heading), count: SimulatedRobot.cameraDelayUpdates)
    }

    mutating func seenPose() -> (position: SIMD2<Float>, heading: Float) {
        poses.append((position, heading))
        return poses.removeFirst()
    }

    mutating func apply(_ control: DriveControl) {
        left += (turning(control.left) - left) * SimulatedRobot.step / SimulatedRobot.motorLag
        right += (turning(control.right) - right) * SimulatedRobot.step / SimulatedRobot.motorLag
        let leftWheels = SimulatedRobot.dragged(left, by: right, power: control.left)
        let rightWheels = SimulatedRobot.dragged(right, by: left, power: control.right)
        var speed = (leftWheels + rightWheels) / 2 * SimulatedRobot.topSpeed
        var turnRate = (leftWheels - rightWheels) * SimulatedRobot.topSpeed / track / slip
        if carSteering {
            // The firmware drives with the sum of both sides and steers with the difference.
            speed = turning((control.left + control.right) / 2) * SimulatedRobot.topSpeed
            let wheel = max(-.pi / 6, min(.pi / 6, (control.left - control.right) * .pi / 4))
            turnRate = speed * tan(wheel) / SimulatedRobot.wheelbase
        }
        if hasFriction {
            applyFriction(control)
            speed = rollingSpeed
            turnRate = rollingTurnRate
        }
        heading += turnRate * SimulatedRobot.step
        position += SIMD2<Float>(sin(heading), cos(heading)) * (speed * SimulatedRobot.step)
    }

    private mutating func applyFriction(_ control: DriveControl) {
        let limit = SimulatedRobot.maxPower
        let leftPower = max(-limit, min(limit, control.left)), rightPower = max(-limit, min(limit, control.right))
        let drive = (leftPower + rightPower) / 2, turn = (leftPower - rightPower) / 2
        let isTurning = abs(rollingTurnRate) > 0.1
        let driveStart: Float = abs(rollingSpeed) > 0.02 || isTurning ? 0.2 : 0.35
        let turnStart: Float = isTurning ? 0.35 : abs(rollingSpeed) > 0.1 ? 0.4 : 0.7
        let speed = abs(drive) < driveStart ? 0 : 1.9 * (drive - (drive < 0 ? -0.2 : 0.2))
        let turnRate = abs(turn) < turnStart ? 0 : 7.5 * (turn - (turn < 0 ? -0.3 : 0.3))
        rollingSpeed += (speed - rollingSpeed) * SimulatedRobot.step / 0.25
        rollingTurnRate += (turnRate - rollingTurnRate) * SimulatedRobot.step / SimulatedRobot.motorLag
    }

    private func turning(_ power: Float) -> Float {
        let turned = max(0, (abs(power) - minPower) / (1 - minPower))
        return power < 0 ? -turned : turned
    }

    /// Only a wheel driven backwards resists the others.
    private static func dragged(_ wheel: Float, by other: Float, power: Float) -> Float {
        power < 0 ? wheel : max(wheel, drag * other)
    }
}
