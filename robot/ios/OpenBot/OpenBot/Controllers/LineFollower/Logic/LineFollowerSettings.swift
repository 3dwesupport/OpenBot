import Foundation

/// All Line Follower settings. Plain data; copy() before another thread.
final class LineFollowerSettings {
    static let defaultSensitivity = 50
    static let defaultMinContourArea = 60
    static let defaultRoiCentersPct = [85, 65, 45]
    static let defaultRoiHeightPct = 12
    // Above SpeedLimiter.stopFps, so it never stops the robot.
    static let minMaxFps = 8

    var preset = ColorPreset.black
    // Custom line colour, 0xRRGGBB.
    var customRgb = 0x000000
    var sensitivity = defaultSensitivity
    var minContourArea = defaultMinContourArea
    // ROI centres (bottom, middle, top) and height, in % of the image height.
    var roiCentersPct = defaultRoiCentersPct
    var roiHeightPct = defaultRoiHeightPct

    // Steering: angle and position weights plus damping (D).
    var kAngle = 1.0
    var kPos = 0.3
    var kD = 0.0
    // Speeds are wheel commands from -1 to 1.
    var baseSpeed = 0.5
    var steeringGain = 1.0
    var maxCorrection = 0.6
    var minSpeed = -0.2
    var maxSpeed = 1.0
    var maxFps = 20

    func activeRange() -> HsvRange {
        if preset != .custom, let range = preset.range { return range }
        return HsvRange.fromRgb(red, green, blue, sensitivity: sensitivity)
    }

    var red: Int { (customRgb >> 16) & 0xFF }
    var green: Int { (customRgb >> 8) & 0xFF }
    var blue: Int { customRgb & 0xFF }

    func setCustomRgb(_ r: Int, _ g: Int, _ b: Int) {
        customRgb = (clampByte(r) << 16) | (clampByte(g) << 8) | clampByte(b)
    }

    /// Pixel rows (top, bottom) of each ROI for this image height.
    func roiRows(imageHeight: Int) -> (top: [Int], bottom: [Int]) {
        var top = [Int](repeating: 0, count: LineCandidates.roiCount)
        var bottom = top
        for i in 0..<LineCandidates.roiCount {
            let center = Double(imageHeight * roiCentersPct[i]) / 100.0
            let half = Double(imageHeight * roiHeightPct) / 200.0
            top[i] = Swift.max(0, LineMath.round(center - half))
            bottom[i] = Swift.min(imageHeight, LineMath.round(center + half))
        }
        return (top, bottom)
    }

    func roiToCsv() -> String {
        "\(roiCentersPct[0]),\(roiCentersPct[1]),\(roiCentersPct[2]),\(roiHeightPct)"
    }

    /// Reads ROIs; keeps them ordered and inside the image, else defaults.
    func roiFromCsv(_ csv: String?) {
        roiCentersPct = LineFollowerSettings.defaultRoiCentersPct
        roiHeightPct = LineFollowerSettings.defaultRoiHeightPct
        guard let csv = csv else { return }
        let p = LineFollowerSettings.split(csv)
        if p.count != 4 { return }
        guard let bottom = Int(p[0]), let middle = Int(p[1]), let top = Int(p[2]), let height = Int(p[3]) else {
            return
        }
        if bottom > middle && middle > top && top >= 0 && bottom <= 100 && height >= 2 {
            roiCentersPct = [bottom, middle, top]
            roiHeightPct = Swift.min(30, height)
        }
    }

    func steeringToCsv() -> String {
        "\(kAngle),\(kPos),\(kD),\(baseSpeed),\(steeringGain),\(maxCorrection),\(minSpeed),\(maxSpeed),\(maxFps)"
    }

    /// Reads steering values; keeps defaults when the text is broken.
    func steeringFromCsv(_ csv: String?) {
        guard let csv = csv else { return }
        var p = LineFollowerSettings.split(csv)
        // Older saves also held PID mode and gains (fields 0, 4, 5, 6).
        if p.count == 13 {
            for i in [6, 5, 4, 0] { p.remove(at: i) }
        }
        if p.count != 9 { return }
        var v = [Double]()
        for field in p {
            guard let value = Double(field.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
            v.append(value)
        }
        kAngle = v[0]
        kPos = v[1]
        kD = v[2]
        baseSpeed = v[3]
        steeringGain = v[4]
        maxCorrection = v[5]
        minSpeed = v[6]
        maxSpeed = v[7]
        maxFps = LineMath.toInt(v[8])
        clampSteering()
    }

    /// Keeps steering values inside the UI ranges.
    func clampSteering() {
        kAngle = LineMath.clamp(kAngle, 0, 3)
        kPos = LineMath.clamp(kPos, 0, 3)
        kD = LineMath.clamp(kD, 0, 1)
        baseSpeed = LineMath.clamp(baseSpeed, 0, 1)
        steeringGain = LineMath.clamp(steeringGain, 0.2, 2)
        maxCorrection = LineMath.clamp(maxCorrection, 0.1, 1)
        maxSpeed = LineMath.clamp(maxSpeed, 0.1, 1)
        minSpeed = LineMath.clamp(minSpeed, -1, maxSpeed)
        maxFps = LineMath.toInt(LineMath.clamp(Double(maxFps), Double(LineFollowerSettings.minMaxFps), 30))
    }

    func copy() -> LineFollowerSettings {
        let c = LineFollowerSettings()
        c.preset = preset
        c.customRgb = customRgb
        c.sensitivity = sensitivity
        c.minContourArea = minContourArea
        c.roiCentersPct = roiCentersPct
        c.roiHeightPct = roiHeightPct
        c.kAngle = kAngle
        c.kPos = kPos
        c.kD = kD
        c.baseSpeed = baseSpeed
        c.steeringGain = steeringGain
        c.maxCorrection = maxCorrection
        c.minSpeed = minSpeed
        c.maxSpeed = maxSpeed
        c.maxFps = maxFps
        return c
    }

    private func clampByte(_ value: Int) -> Int {
        Swift.max(0, Swift.min(255, value))
    }

    // Splits on commas and drops trailing empty fields, like Java's String.split.
    private static func split(_ csv: String) -> [String] {
        var parts = csv.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        while parts.count > 1 && parts.last == "" { parts.removeLast() }
        if parts == [""] && !csv.isEmpty { return [] }
        return parts
    }
}
