import Foundation

/// A point on the floor in cm: lateral (+ right) and forward.
typealias GroundPoint = (lateral: Double, forward: Double)

/// Projects image pixels onto the floor using the camera tilt (0-90 degrees).
final class BirdsEyeMapper {
    /// Typical horizontal field of view of a phone camera.
    static let defaultHfovDeg = 65.0
    /// Camera height in cm; only scales distances.
    static let defaultHeightCm = 15.0

    private let cx: Double
    private let cy: Double
    private let focal: Double
    private let sinPitch: Double
    private let cosPitch: Double
    private let height: Double

    init(imageWidth: Int, imageHeight: Int, hfovDeg: Double, tiltDownDeg: Double) {
        cx = Double(imageWidth - 1) / 2.0
        cy = Double(imageHeight - 1) / 2.0
        focal = (Double(imageWidth) / 2.0) / tan(LineMath.toRadians(hfovDeg) / 2)
        sinPitch = sin(LineMath.toRadians(tiltDownDeg))
        cosPitch = cos(LineMath.toRadians(tiltDownDeg))
        height = BirdsEyeMapper.defaultHeightCm
    }

    /// Nil above the horizon.
    func toGround(_ u: Double, _ v: Double) -> GroundPoint? {
        let dx = (u - cx) / focal
        let dy = (v - cy) / focal
        // Ray rotated by the camera pitch; y down, z forward.
        let down = dy * cosPitch + sinPitch
        let forward = -dy * sinPitch + cosPitch
        if down <= 1e-6 { return nil }
        let t = height / down
        return (t * dx, t * forward)
    }
}
