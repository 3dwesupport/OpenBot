import Foundation

/// PID with anti-windup and a smoothed derivative.
class PidController {
    /// Longest time step used; longer gaps are clamped.
    static let maxDtS = 0.2
    /// Share of the old derivative kept per step.
    static let derivativeSmoothing = 0.5

    private var kp = 0.0
    private var ki = 0.0
    private var kd = 0.0
    private var outputLimit = 1.0

    private var integral = 0.0
    private var previousError = 0.0
    private var derivative = 0.0
    private var previousTimeMs: Int64 = 0
    private var hasPrevious = false
    private var lastOutput = 0.0

    init(kp: Double, ki: Double, kd: Double) {
        setGains(kp: kp, ki: ki, kd: kd)
    }

    func setGains(kp: Double, ki: Double, kd: Double) {
        self.kp = Swift.max(0, kp)
        self.ki = Swift.max(0, ki)
        self.kd = Swift.max(0, kd)
    }

    func setOutputLimit(_ outputLimit: Double) {
        self.outputLimit = abs(outputLimit)
    }

    func reset() {
        integral = 0
        derivative = 0
        hasPrevious = false
        lastOutput = 0
    }

    func update(_ error: Double, timeMs: Int64) -> Double {
        if !hasPrevious {
            hasPrevious = true
            previousError = error
            previousTimeMs = timeMs
            lastOutput = clamp(kp * error)
            return lastOutput
        }
        var dt = Double(timeMs - previousTimeMs) / 1000.0
        if dt <= 0 { return lastOutput }
        dt = Swift.min(dt, PidController.maxDtS)

        let rawDerivative = (error - previousError) / dt
        derivative = PidController.derivativeSmoothing * derivative
            + (1 - PidController.derivativeSmoothing) * rawDerivative

        let unclamped = kp * error + ki * (integral + error * dt) + kd * derivative
        // Anti-windup: no integrating while saturated in the same direction.
        let saturated = abs(unclamped) > outputLimit
            && LineMath.signum(unclamped) == LineMath.signum(error)
        if !saturated && ki > 0 {
            let limit = outputLimit / ki
            integral = Swift.max(-limit, Swift.min(limit, integral + error * dt))
        }

        previousError = error
        previousTimeMs = timeMs
        lastOutput = clamp(kp * error + ki * integral + kd * derivative)
        return lastOutput
    }

    private func clamp(_ value: Double) -> Double {
        LineMath.clamp(value, -outputLimit, outputLimit)
    }
}
