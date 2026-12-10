import Foundation

/// Camera tilt and robot heading from the phone's gravity and gyro. Thread safe.
final class PhoneMotion {
    static let defaultTiltDeg = 15.0
    // Slow average, so bumps do not move the angle.
    private static let smoothing = 0.95

    private let lock = NSLock()
    private var lookDown = Double.nan
    private var up = [0.0, 0.0, 0.0]
    private var hasUp = false
    private var lastGyroNs: Int64 = 0
    private var hasGyro = false
    private var heading = Double.nan

    /// Gravity in device axes; z points out of the screen.
    func onGravity(_ x: Float, _ y: Float, _ z: Float) {
        lock.lock()
        defer { lock.unlock() }
        let n = Double(x * x + y * y + z * z).squareRoot()
        if n < 1e-3 { return }
        let share = Double(z) / n
        lookDown = lookDown.isNaN ? share : PhoneMotion.smoothing * lookDown + (1 - PhoneMotion.smoothing) * share
        up = [Double(x) / n, Double(y) / n, Double(z) / n]
        hasUp = true
    }

    /// Gyroscope rad/s (device axes) at the sensor timestamp.
    func onGyro(_ x: Float, _ y: Float, _ z: Float, timestampNs: Int64) {
        lock.lock()
        defer { lock.unlock() }
        if !hasUp { return }
        if !hasGyro {
            hasGyro = true
            lastGyroNs = timestampNs
            heading = 0
            return
        }
        let dt = Double(timestampNs - lastGyroNs) / 1e9
        lastGyroNs = timestampNs
        if dt <= 0 || dt > 0.5 { return }
        let yawRate = Double(x) * up[0] + Double(y) * up[1] + Double(z) * up[2]
        heading += LineMath.toDegrees(yawRate * dt)
    }

    /// Camera look-down angle (0 = level, 90 = floor); back camera looks out of the back.
    func tiltDeg(frontCamera: Bool) -> Double {
        lock.lock()
        defer { lock.unlock() }
        if lookDown.isNaN { return PhoneMotion.defaultTiltDeg }
        let share = frontCamera ? -lookDown : lookDown
        return LineMath.toDegrees(asin(Swift.max(0, Swift.min(1, share))))
    }

    /// Robot heading in degrees; NaN until gravity and gyro are known.
    var headingDeg: Double {
        lock.lock()
        defer { lock.unlock() }
        return heading
    }
}
