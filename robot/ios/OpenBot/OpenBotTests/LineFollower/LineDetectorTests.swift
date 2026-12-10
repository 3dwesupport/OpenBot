import XCTest
@testable import OpenBot

final class LineDetectorTests: XCTestCase {
    private let width = 64
    private let height = 48
    private let roiTop = [30, 15, 0]
    private let roiBottom = [48, 30, 15]
    private let grey: (UInt8, UInt8, UInt8) = (128, 128, 128)
    private let red: (UInt8, UInt8, UInt8) = (220, 30, 30)

    private func frame(background: (UInt8, UInt8, UInt8), order: LineDetector.PixelOrder = .bgra,
                       rects: [(x: Int, y: Int, w: Int, h: Int, color: (UInt8, UInt8, UInt8))] = []) -> [UInt8] {
        var data = [UInt8](repeating: 255, count: width * height * 4)
        func set(_ x: Int, _ y: Int, _ c: (UInt8, UInt8, UInt8)) {
            let i = (y * width + x) * 4
            data[i] = order == .bgra ? c.2 : c.0
            data[i + 1] = c.1
            data[i + 2] = order == .bgra ? c.0 : c.2
        }
        for y in 0..<height { for x in 0..<width { set(x, y, background) } }
        for r in rects {
            for y in r.y..<(r.y + r.h) { for x in r.x..<(r.x + r.w) { set(x, y, r.color) } }
        }
        return data
    }

    private func detect(_ data: [UInt8], preset: ColorPreset, order: LineDetector.PixelOrder = .bgra,
                        minArea: Double = 20, rois: (top: [Int], bottom: [Int])? = nil) -> (LineDetector, LineCandidates) {
        let detector = LineDetector()
        detector.setRange(preset.range!)
        data.withUnsafeBufferPointer {
            detector.detect($0.baseAddress!, width: width, height: height, bytesPerRow: width * 4, order: order)
        }
        let out = LineCandidates()
        detector.findCandidates(roiTop: rois?.top ?? roiTop, roiBottom: rois?.bottom ?? roiBottom, minArea: minArea, out: out)
        return (detector, out)
    }

    func testRedBarIsFoundWithCentroidWidthAndArea() {
        let data = frame(background: grey, rects: [(28, 0, 8, 48, red)])
        let (detector, out) = detect(data, preset: .red)
        XCTAssertEqual(detector.width, width)
        XCTAssertEqual(detector.height, height)
        XCTAssertEqual(out.imageWidth, width)
        for roi in 0..<LineCandidates.roiCount {
            XCTAssertEqual(out.count[roi], 1)
            XCTAssertEqual(out.x[roi][0], 31.5, accuracy: 0.5)
            XCTAssertEqual(out.width[roi][0], 8, accuracy: 2)
        }
        XCTAssertEqual(out.y[0][0], 38.5, accuracy: 0.5)
        XCTAssertEqual(out.area[0][0], 8 * 18, accuracy: 8 * 18 * 0.25)
    }

    func testSeedLiesOnBlobWithRoiOffset() {
        let data = frame(background: grey, rects: [(28, 0, 8, 48, red)])
        let (detector, out) = detect(data, preset: .red)
        let mask = detector.maskPixels
        for roi in 0..<LineCandidates.roiCount {
            let sx = out.seedX[roi][0]
            let sy = out.seedY[roi][0]
            XCTAssertEqual(sy, roiTop[roi])
            XCTAssertEqual(mask[sy * width + sx], 255)
            XCTAssertEqual(sx, mask[sy * width..<(sy + 1) * width].firstIndex(of: 255).map { $0 - sy * width })
        }
    }

    func testRgbaOrderGivesSameResult() {
        let rects = [(x: 28, y: 0, w: 8, h: 48, color: red)]
        let (_, bgra) = detect(frame(background: grey, rects: rects), preset: .red)
        let (_, rgba) = detect(frame(background: grey, order: .rgba, rects: rects), preset: .red, order: .rgba)
        XCTAssertEqual(rgba.count[0], 1)
        XCTAssertEqual(rgba.x[0][0], bgra.x[0][0])
        XCTAssertEqual(rgba.area[0][0], bgra.area[0][0])
    }

    func testBlackPresetFindsBlackLineOnWhite() {
        let data = frame(background: (240, 240, 240), rects: [(10, 0, 6, 48, (10, 10, 10))])
        let (_, out) = detect(data, preset: .black)
        XCTAssertEqual(out.count[1], 1)
        XCTAssertEqual(out.x[1][0], 12.5, accuracy: 0.5)
    }

    func testRedHuePresetMatchesBothSidesOfTheWrap() {
        let pinkRed: (UInt8, UInt8, UInt8) = (220, 20, 60)
        let orangeRed: (UInt8, UInt8, UInt8) = (220, 60, 20)
        let data = frame(background: grey, rects: [(8, 0, 8, 48, pinkRed), (40, 0, 8, 48, orangeRed)])
        let (_, out) = detect(data, preset: .red)
        XCTAssertEqual(out.count[0], 2)
    }

    func testFullWidthBlobIsRejected() {
        let data = frame(background: grey, rects: [(0, 32, 64, 10, red)])
        let (_, out) = detect(data, preset: .red)
        XCTAssertEqual(out.count[0], 0)
    }

    func testTooSmallBlobIsRejected() {
        let data = frame(background: grey, rects: [(30, 36, 4, 4, red)])
        XCTAssertEqual(detect(data, preset: .red, minArea: 5).1.count[0], 1)
        XCTAssertEqual(detect(data, preset: .red, minArea: 100).1.count[0], 0)
    }

    func testHollowBlobIsRejected() {
        var rects: [(x: Int, y: Int, w: Int, h: Int, color: (UInt8, UInt8, UInt8))] = []
        for i in 0..<36 { rects.append((10 + i, 6 + i, 3, 1, red)) }
        let data = frame(background: grey, rects: rects)
        let rois = (top: [0, 0, 0], bottom: [48, 48, 48])
        let (detector, out) = detect(data, preset: .red, minArea: 10, rois: rois)
        XCTAssertGreaterThan(detector.coverage(), 0)
        XCTAssertEqual(out.count[0], 0)
    }

    func testEmptyFrameHasNoCoverageOrCandidates() {
        let (detector, out) = detect(frame(background: grey), preset: .black)
        XCTAssertEqual(detector.coverage(), 0)
        XCTAssertEqual(out.count, [0, 0, 0])
    }

    func testCoverageIsShareOfLinePixels() {
        let data = frame(background: grey, rects: [(0, 0, 32, 48, red)])
        let (detector, _) = detect(data, preset: .red)
        XCTAssertEqual(detector.coverage(), 0.5, accuracy: 0.05)
    }

    func testCoverageBeforeDetectIsZero() {
        XCTAssertEqual(LineDetector().coverage(), 0)
    }

    func testMorphologyRemovesSpecksAndFillsHoles() {
        let speck = frame(background: grey, rects: [(20, 20, 1, 1, red)])
        XCTAssertEqual(detect(speck, preset: .red).0.coverage(), 0)
        let hole = frame(background: grey, rects: [(10, 10, 20, 12, red), (19, 15, 2, 2, grey)])
        let (detector, _) = detect(hole, preset: .red)
        XCTAssertEqual(detector.maskPixels[15 * width + 19], 255)
        XCTAssertEqual(detector.maskPixels[16 * width + 20], 255)
    }
}
