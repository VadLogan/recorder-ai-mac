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

/// B-043: each still shows the strokes of every earlier kept drawing mark, plus its own mark.
extension StillMarkerTests {
    var size: CGSize { CGSize(width: 400, height: 300) }

    func kept(_ marks: [RecordingMarks.Mark]) -> [(mark: RecordingMarks.Mark, entry: RecordingMark)] {
        marks.enumerated().map { i, m in
            (m, RecordingMark(n: i + 1, type: m.kind, t: m.t, element: nil, still: "stills/\(i + 1).jpg", said: "w", fix: "w"))
        }
    }

    func line(_ y: CGFloat, t: Double) -> RecordingMarks.Mark {
        RecordingMarks.Mark(kind: .drawing, t: t, stroke: [CGPoint(x: 50, y: y), CGPoint(x: 350, y: y)])
    }

    func testEachStillCarriesEarlierStrokes() {
        let click = RecordingMarks.Mark(kind: .click, t: 4, point: CGPoint(x: 200, y: 250))
        let stills = PackageWriter.stillMarks(kept([line(50, t: 1), line(100, t: 2), line(150, t: 3), click]), size: size)
        XCTAssertEqual(stills.map(\.earlier.count), [0, 1, 2, 3])
        XCTAssertEqual(stills[2].strokes.count, 1, "the mark's own stroke stays its own (badge, strokes JSON)")
        XCTAssertEqual(stills[3].point, CGPoint(x: 200, y: 250))

        let out = StillMarker.draw(stills[2], on: white())
        for y in [100, 200, 300] { XCTAssertTrue(rgb(out, 400, y)[0] > 150 && rgb(out, 400, y)[2] < 200, "stroke at y=\(y) drawn") }
        XCTAssertTrue(isOrange(rgb(out, 400, 300)), "its own stroke at full strength")
        let ring = StillMarker.draw(stills[3], on: white())
        XCTAssertTrue(rgb(ring, 400, 100)[2] < 200 && rgb(ring, 400, 300)[2] < 200, "a click's still shows the drawings before it")
    }

    /// B-066: the page scrolled between the marks: an earlier stroke is on a later still where its content was then,
    /// and not at all while that was out of sight.
    func testEarlierStrokesAreWhereTheirContentWas() {
        let a = line(200, t: 1), b = line(250, t: 2)
        var click = RecordingMarks.Mark(kind: .click, t: 3, point: CGPoint(x: 200, y: 20))
        click.earlier = [a.id: CGVector(dx: 0, dy: -120)]
        let still = PackageWriter.stillMarks(kept([a, b, click]), size: size)[2]
        XCTAssertEqual(still.earlier, [[CGPoint(x: 50, y: 80), CGPoint(x: 350, y: 80)]])
        XCTAssertEqual(still.point, CGPoint(x: 200, y: 20))
    }
}
