import Foundation

/// Line blobs per ROI (0 = bottom, 1 = middle, 2 = top); reused each frame.
final class LineCandidates {
    static let roiCount = 3
    static let maxPerRoi = 8

    private(set) var imageWidth = 0
    private(set) var imageHeight = 0
    private(set) var count = [Int](repeating: 0, count: roiCount)
    private(set) var x = LineCandidates.grid(0 as Float)
    private(set) var y = LineCandidates.grid(0 as Float)
    private(set) var area = LineCandidates.grid(0 as Float)
    private(set) var width = LineCandidates.grid(0 as Float)
    // A pixel inside the blob, to tell which line it belongs to.
    private(set) var seedX = LineCandidates.grid(0)
    private(set) var seedY = LineCandidates.grid(0)

    func clear(_ imageWidth: Int, _ imageHeight: Int) {
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        for i in 0..<LineCandidates.roiCount { count[i] = 0 }
    }

    /// Adds a blob; the seed defaults to its centre. A full ROI drops its smallest blob.
    func add(_ roi: Int, _ cx: Float, _ cy: Float, _ blobArea: Float, _ blobWidth: Float,
             seedX seedPx: Int? = nil, seedY seedPy: Int? = nil) {
        let n = count[roi]
        var slot = n
        if n == LineCandidates.maxPerRoi {
            slot = 0
            for i in 1..<n where area[roi][i] < area[roi][slot] { slot = i }
            if area[roi][slot] >= blobArea { return }
        } else {
            count[roi] = n + 1
        }
        x[roi][slot] = cx
        y[roi][slot] = cy
        area[roi][slot] = blobArea
        width[roi][slot] = blobWidth
        seedX[roi][slot] = seedPx ?? LineMath.round(cx)
        seedY[roi][slot] = seedPy ?? LineMath.round(cy)
    }

    private static func grid<T>(_ value: T) -> [[T]] {
        [[T]](repeating: [T](repeating: value, count: maxPerRoi), count: roiCount)
    }
}
