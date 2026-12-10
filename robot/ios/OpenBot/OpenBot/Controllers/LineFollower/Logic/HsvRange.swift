import Foundation

/// OpenCV HSV range: H 0-179, S and V 0-255; hMin > hMax wraps.
struct HsvRange: Hashable {
    static let hMaxValue = 179
    static let svMax = 255
    /// Below this saturation (0-255) the hue does not matter.
    static let greySaturation = 60

    let hMin: Int
    let hMax: Int
    let sMin: Int
    let sMax: Int
    let vMin: Int
    let vMax: Int

    init(hMin: Int, hMax: Int, sMin: Int, sMax: Int, vMin: Int, vMax: Int) {
        self.hMin = HsvRange.clamp(hMin, HsvRange.hMaxValue)
        self.hMax = HsvRange.clamp(hMax, HsvRange.hMaxValue)
        self.sMin = HsvRange.clamp(Swift.min(sMin, sMax), HsvRange.svMax)
        self.sMax = HsvRange.clamp(Swift.max(sMin, sMax), HsvRange.svMax)
        self.vMin = HsvRange.clamp(Swift.min(vMin, vMax), HsvRange.svMax)
        self.vMax = HsvRange.clamp(Swift.max(vMin, vMax), HsvRange.svMax)
    }

    /// Range around an RGB colour; sensitivity 0-100 widens it.
    static func fromRgb(_ r: Int, _ g: Int, _ b: Int, sensitivity: Int) -> HsvRange {
        let hsv = toHsv(r, g, b)
        let t = Double(Swift.max(0, Swift.min(100, sensitivity))) / 100.0
        let h = hsv[0]
        let sat = hsv[1]
        let v = hsv[2]
        if sat < greySaturation {
            if v < 128 {
                return HsvRange(hMin: 0, hMax: hMaxValue, sMin: 0, sMax: svMax,
                                vMin: 0, vMax: round(Double(v) + 40 + 60 * t))
            }
            return HsvRange(hMin: 0, hMax: hMaxValue, sMin: 0, sMax: round(Double(sat) + 30 + 40 * t),
                            vMin: round(Double(v) - 40 - 60 * t), vMax: svMax)
        }
        let half = round(8 + 12 * t)
        let hues = hMaxValue + 1
        return HsvRange(
            hMin: floorMod(h - half, hues),
            hMax: floorMod(h + half, hues),
            sMin: Swift.max(40, round(Double(sat) - 60 - 60 * t)),
            sMax: svMax,
            vMin: Swift.max(40, round(Double(v) - 80 - 60 * t)),
            vMax: svMax)
    }

    /// RGB (0-255) to OpenCV HSV.
    static func toHsv(_ r: Int, _ g: Int, _ b: Int) -> [Int] {
        let maxC = Swift.max(r, Swift.max(g, b))
        let minC = Swift.min(r, Swift.min(g, b))
        let delta = maxC - minC
        var deg: Double
        if delta == 0 { deg = 0 }
        else if maxC == r { deg = 60.0 * Double(g - b) / Double(delta) }
        else if maxC == g { deg = 60.0 * Double(b - r) / Double(delta) + 120 }
        else { deg = 60.0 * Double(r - g) / Double(delta) + 240 }
        if deg < 0 { deg += 360 }
        let sat = maxC == 0 ? 0 : round(255.0 * Double(delta) / Double(maxC))
        return [round(deg / 2) % (hMaxValue + 1), sat, maxC]
    }

    var wrapsHue: Bool {
        hMin > hMax
    }

    /// Lower range: hMin..179 when wrapping.
    func lowerA() -> [Double] {
        [Double(hMin), Double(sMin), Double(vMin)]
    }

    func upperA() -> [Double] {
        [Double(wrapsHue ? HsvRange.hMaxValue : hMax), Double(sMax), Double(vMax)]
    }

    /// Second range 0..hMax, only when the hue wraps.
    func lowerB() -> [Double] {
        [0, Double(sMin), Double(vMin)]
    }

    func upperB() -> [Double] {
        [Double(hMax), Double(sMax), Double(vMax)]
    }

    func contains(_ h: Int, _ s: Int, _ v: Int) -> Bool {
        let hueOk = wrapsHue ? (h >= hMin || h <= hMax) : (h >= hMin && h <= hMax)
        return hueOk && s >= sMin && s <= sMax && v >= vMin && v <= vMax
    }

    private static func clamp(_ value: Int, _ max: Int) -> Int {
        Swift.max(0, Swift.min(max, value))
    }

    private static func round(_ value: Double) -> Int {
        LineMath.round(value)
    }

    private static func floorMod(_ a: Int, _ b: Int) -> Int {
        ((a % b) + b) % b
    }
}
