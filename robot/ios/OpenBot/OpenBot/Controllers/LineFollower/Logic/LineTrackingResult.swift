import Foundation

/// One frame's tracking output.
struct LineTrackingResult {
    let detected: Bool
    let roiFound: [Bool]
    /// Centroids in image pixels per ROI (0 = bottom); NaN when not found.
    let centroidX: [Float]
    let centroidY: [Float]
    /// Line offset at the lowest found ROI, -100 (left) to 100 (right).
    let positionPct: Double
    /// Line heading, -90 (left) to 90 (right); 0 = straight ahead.
    let angleDeg: Double
    /// Upper minus lower segment angle; NaN with fewer than 3 ROIs.
    let curveDeg: Double
    let confidence: Double
    let timestampMs: Int64
    /// End of the followed line in image pixels; NaN when not traced.
    let endX: Float
    let endY: Float
    /// Corner in image pixels; NaN when there is none.
    let cornerX: Float
    let cornerY: Float
    /// Corner turn in degrees, + right; NaN when there is none.
    let cornerTurnDeg: Double
    /// Corner height: 0 (top) to 1 (bottom).
    let cornerRowPct: Double
    /// Side of the line end, -100 (left) to 100 (right); NaN if unknown.
    let endPositionPct: Double

    init(detected: Bool, roiFound: [Bool], centroidX: [Float], centroidY: [Float],
         positionPct: Double, angleDeg: Double, curveDeg: Double, confidence: Double, timestampMs: Int64,
         endX: Float = .nan, endY: Float = .nan, cornerX: Float = .nan, cornerY: Float = .nan,
         cornerTurnDeg: Double = .nan, cornerRowPct: Double = .nan, endPositionPct: Double = .nan) {
        self.detected = detected
        self.roiFound = roiFound
        self.centroidX = centroidX
        self.centroidY = centroidY
        self.positionPct = positionPct
        self.angleDeg = angleDeg
        self.curveDeg = curveDeg
        self.confidence = confidence
        self.timestampMs = timestampMs
        self.endX = endX
        self.endY = endY
        self.cornerX = cornerX
        self.cornerY = cornerY
        self.cornerTurnDeg = cornerTurnDeg
        self.cornerRowPct = cornerRowPct
        self.endPositionPct = endPositionPct
    }

    var hasCorner: Bool {
        !cornerTurnDeg.isNaN
    }
}
