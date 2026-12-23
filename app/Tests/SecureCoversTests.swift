import CoreImage
import XCTest
@testable import Recorder

/// 047, B-053: a cover hides what is under it at every size and place. Core Image's blur came out empty for some.
@MainActor
final class SecureCoversTests: XCTestCase {
    static let size = CGSize(width: 1728, height: 1084)

    struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ state >> 29 }
    }

    /// Black and white rows, so anything that shows through differs from row to row.
    static func stripes() -> CGImage {
        let ctx = SmallTextMeasurement.context(size)
        for y in 0..<Int(size.height) {
            let level = y % 4 < 2 ? 0.0 : 1.0
            ctx.setFillColor(CGColor(srgbRed: level, green: level, blue: level, alpha: 1))
            ctx.fill(CGRect(x: 0, y: y, width: Int(size.width), height: 1))
        }
        return ctx.makeImage()!
    }

    /// The largest difference between two rows in `rect`, and the lowest alpha. Text or stripes give a large one.
    func look(_ image: CIImage, _ rect: CGRect) -> (rows: Int, alpha: Int) {
        let width = Int(rect.width), height = Int(rect.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        SecureCovers.context.render(image, toBitmap: &pixels, rowBytes: width * 4, bounds: rect, format: .RGBA8, colorSpace: nil)
        var rows = 0, alpha = 255
        for i in pixels.indices {
            if i % 4 == 3 { alpha = min(alpha, Int(pixels[i])) } else { rows = max(rows, abs(Int(pixels[i]) - Int(pixels[i % (width * 4)]))) }
        }
        return (rows, alpha)
    }

    func testEveryPixelIsCoveredAtEverySize() throws {
        let source = CIImage(cgImage: Self.stripes(), options: [.colorSpace: NSNull()])
        var random = Random(state: 53), rects = [CGRect(x: 84, y: 15, width: 252, height: 28)]
        for (width, height) in [(1, 1), (1, 40), (300, 1), (7, 60), (1728, 1084), (1728, 3), (900, 700)] { rects.append(CGRect(x: 0, y: 0, width: width, height: height)) }
        for _ in 0..<240 { // B-053 hit 1 in 15; all of 960 passed on 2026-12-22
            let width = Int.random(in: 30...600, using: &random), height = Int.random(in: 18...60, using: &random)
            rects.append(CGRect(x: .random(in: 0...1728 - width, using: &random), y: .random(in: 0...1084 - height, using: &random), width: width, height: height))
        }
        for style in [SecureOptions.Cover.blur, .solid] {
            var bad: [CGRect] = []
            for rect in rects {
                let patch = SecureCovers.patch(rect, of: source, style), seen = look(patch, rect)
                if patch.extent != rect || seen.alpha != 255 || seen.rows > 1 { bad.append(rect) }
            }
            XCTAssertEqual(bad.count, 0, "\(style), of \(rects.count): \(bad.prefix(3))")
        }
        func pixels(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> CGRect? {
            SecureCovers.pixels(CGRect(x: x, y: y, width: width, height: height), in: source.extent)
        }
        XCTAssertNil(pixels(1.1, 0.2, 0.1, 0.1), "outside")
        XCTAssertEqual(pixels(0.9, 0.9, 0.5, 0.5)?.maxX, 1728, "partly outside")
        XCTAssertEqual(pixels(0.5, 0.5, 0, 0)?.size, CGSize(width: 1, height: 1), "never nothing")
    }

    /// As key frames and stills get them: many boxes of different sizes in one picture.
    func testAPictureIsHiddenInEveryBox() throws {
        var random = Random(state: 7), boxes: [CGRect] = []
        for row in 0..<15 { for column in 0..<4 {
            boxes.append(CGRect(x: (Double(column) * 432 + 3) / 1728, y: (Double(row) * 72 + 3) / 1084,
                                width: .random(in: 30...420, using: &random) / 1728, height: .random(in: 18...60, using: &random) / 1084))
        } }
        for style in [SecureOptions.Cover.blur, .solid] {
            let hidden = CIImage(cgImage: try SecureCovers.cover(boxes, in: Self.stripes(), style), options: [.colorSpace: NSNull()])
            let open = boxes.filter { look(hidden, SecureCovers.pixels($0, in: hidden.extent)!).rows > 1 }
            XCTAssertEqual(open.count, 0, "\(style), of \(boxes.count)")
            XCTAssertEqual(look(hidden, CGRect(x: 0, y: 0, width: 1728, height: 4)).rows, 255, "the rest is as it was")
        }
    }

    /// The averages change along the area, and nothing finer than a cell does.
    func testTheBlurIsMadeOfAverages() throws {
        let ctx = SmallTextMeasurement.context(CGSize(width: 200, height: 20))
        for x in 0..<200 {
            let level = x < 100 ? (x % 2 == 0 ? 0.0 : 0.4) : (x % 2 == 0 ? 0.6 : 1)
            ctx.setFillColor(CGColor(srgbRed: level, green: level, blue: level, alpha: 1))
            ctx.fill(CGRect(x: x, y: 0, width: 1, height: 20))
        }
        let source = CIImage(cgImage: ctx.makeImage()!, options: [.colorSpace: NSNull()]), rect = source.extent
        var pixels = [UInt8](repeating: 0, count: 200 * 20 * 4)
        SecureCovers.context.render(try XCTUnwrap(SecureCovers.patch(rect, of: source, .blur)), toBitmap: &pixels, rowBytes: 800, bounds: rect, format: .RGBA8, colorSpace: nil)
        let row = (0..<200).map { Int(pixels[$0 * 4]) }
        XCTAssertEqual(row[20], 51, accuracy: 3)
        XCTAssertEqual(row[180], 204, accuracy: 3)
        XCTAssertLessThan(zip(row, row.dropFirst()).map { abs($0 - $1) }.max()!, 20, "no edge as sharp as the text's")
    }
}
