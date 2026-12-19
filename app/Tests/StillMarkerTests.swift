import CoreGraphics
import XCTest
@testable import Recorder

/// B-037: each mark is drawn onto its still, so the agent sees it.
final class StillMarkerTests: XCTestCase {
    /// A white still of a 400 × 300 pt target at 2 px per pt.
    func white() -> CGImage {
        let ctx = CGContext(data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        return ctx.makeImage()!
    }

    /// The pixel at (x, y) from the top-left, as 0–255 RGB.
    func rgb(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return [Int(p[0]), Int(p[1]), Int(p[2])]
    }

    func isOrange(_ c: [Int]) -> Bool { c[0] > 150 && c[1] < 110 && c[2] < 60 }

    func testClickGetsAHollowRing() {
        let mark = StillMark(n: 1, kind: .click, point: CGPoint(x: 100, y: 50), size: CGSize(width: 400, height: 300))
        let out = StillMarker.draw(mark, on: white())
        let r = StillMarker.ring(800) / 2
        XCTAssertTrue(isOrange(rgb(out, 200 + Int(r) - 2, 100)), "the ring passes at the click point plus its radius")
        XCTAssertEqual(rgb(out, 200 + Int(r * 0.6), 100), [255, 255, 255], "inside the ring the clicked thing stays readable")
        XCTAssertEqual(rgb(out, 700, 500), [255, 255, 255], "the rest of the still is untouched")
    }

    func testDrawingGetsItsStroke() {
        let mark = StillMark(n: 2, kind: .drawing, strokes: [[CGPoint(x: 50, y: 200), CGPoint(x: 350, y: 200)]],
                             size: CGSize(width: 400, height: 300))
        let out = StillMarker.draw(mark, on: white())
        XCTAssertTrue(isOrange(rgb(out, 400, 400)), "the stroke is on the still, top-down")
        XCTAssertEqual(rgb(out, 400, 200), [255, 255, 255])
    }
}
