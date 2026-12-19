import ImageIO
import SwiftUI

/// Where a still comes from: still being captured, or a saved `stills/<n>.jpg`.
enum StillSource {
    case capturing(Task<CGImage, Error>)
    case file(URL)

    func load() async -> CGImage? {
        switch self {
        case .capturing(let task): return try? await task.value
        case .file(let url):
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
    }
}

/// A mark as drawn on its still (025), from the mark's data: points from the target's top-left.
struct StillMark: Equatable {
    let n: Int
    let kind: RecordingMark.Kind
    /// The exact click point (click).
    var point: CGPoint?
    /// The exact strokes (drawing), in the order drawn.
    var strokes: [[CGPoint]] = []
    /// Strokes of earlier drawing marks (B-043), drawn lighter on the still file only; no badge, no ring.
    var earlier: [[CGPoint]] = []
    /// The target's size in points; the still shows the whole target.
    let size: CGSize
}

/// Target points → a still shown at any size (025). Pure, so it is tested.
enum StillGeometry {
    /// Where an image of `pixels` sits in `box`, fitted and centred.
    static func fit(_ pixels: CGSize, in box: CGSize) -> CGRect {
        guard pixels.width > 0, pixels.height > 0 else { return CGRect(origin: .zero, size: box) }
        let scale = min(box.width / pixels.width, box.height / pixels.height)
        let size = CGSize(width: pixels.width * scale, height: pixels.height * scale)
        return CGRect(x: (box.width - size.width) / 2, y: (box.height - size.height) / 2, width: size.width, height: size.height)
    }

    /// A point from the target's top-left (target of `size` points) onto the still drawn in `rect`.
    static func map(_ p: CGPoint, from size: CGSize, onto rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + p.x / max(size.width, 1) * rect.width, y: rect.minY + p.y / max(size.height, 1) * rect.height)
    }

    /// The click ring's diameter on a still `width` wide: 26 on the strip's thumbnails, up to 48 full screen.
    static func ring(_ width: CGFloat) -> CGFloat { min(max(width * 0.16, 16), 48) }
    static func badge(_ width: CGFloat) -> CGFloat { min(max(width * 0.09, 11), 26) }

    /// The number badge's centre: up and right of the ring (never over the clicked element), or at a drawing's top-right
    /// corner; kept inside `rect`.
    static func badgeCentre(_ mark: StillMark, in rect: CGRect) -> CGPoint? {
        let d = ring(rect.width), b = badge(rect.width)
        let c: CGPoint
        if let p = mark.point {
            let q = map(p, from: mark.size, onto: rect)
            c = CGPoint(x: q.x + d * 0.62 + b * 0.15, y: q.y - d * 0.55 - b * 0.15)
        } else {
            let all = mark.strokes.joined().map { map($0, from: mark.size, onto: rect) }
            guard let x = all.map(\.x).max(), let y = all.map(\.y).min() else { return nil }
            c = CGPoint(x: x, y: y - b * 0.2)
        }
        return CGPoint(x: min(max(c.x, rect.minX + b / 2), rect.maxX - b / 2), y: min(max(c.y, rect.minY + b / 2), rect.maxY - b / 2))
    }
}

/// The mark drawn into its still file (B-037), so the agent sees it: a hollow ring around a click (what was clicked
/// stays readable inside), a drawing's strokes. The video and key frames stay clean.
enum StillMarker {
    /// The ring's diameter in pixels on a still `width` pixels wide: big enough to read in the strip's thumbnails.
    static func ring(_ width: CGFloat) -> CGFloat { max(48, width * 0.04) }

    static func draw(_ mark: StillMark, on image: CGImage) -> CGImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.draw(image, in: rect)
        ctx.translateBy(x: 0, y: h)
        ctx.scaleBy(x: 1, y: -1) // marks count from the top-left
        let orange = CGColor(srgbRed: 0xC2 / 255, green: 0x41 / 255, blue: 0x0C / 255, alpha: 1) // MarkStyle.orange
        let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let px = w / max(mark.size.width, 1)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        /// Orange over a thin white edge, so it reads on dark and light screens alike.
        func stroke(_ path: CGPath, _ width: CGFloat) {
            for (color, lw) in [(white, width + 2 * px), (orange, width)] {
                ctx.addPath(path)
                ctx.setStrokeColor(color)
                ctx.setLineWidth(lw)
                ctx.strokePath()
            }
        }
        func lines(_ strokes: [[CGPoint]]) {
            for s in strokes where !s.isEmpty {
                let path = CGMutablePath()
                path.addLines(between: s.map { StillGeometry.map($0, from: mark.size, onto: rect) })
                stroke(path, 3 * px)
            }
        }
        /// Earlier marks' strokes at 60%, so the mark's own stands out.
        ctx.setAlpha(0.6)
        lines(mark.earlier)
        ctx.setAlpha(1)
        if let p = mark.point {
            let q = StillGeometry.map(p, from: mark.size, onto: rect), d = ring(w)
            stroke(CGPath(ellipseIn: CGRect(x: q.x - d / 2, y: q.y - d / 2, width: d, height: d), transform: nil), d / 12)
        }
        lines(mark.strokes)
        return ctx.makeImage() ?? image
    }
}

/// One still with its mark (025): the Marks strip and the full-screen view.
/// The still file has the ring or strokes drawn in (B-037); this adds the number badge.
struct MarkedStill: View {
    let still: StillSource
    let mark: StillMark
    /// Behind the still where it doesn't fill the frame.
    var background = Color(white: 0.95)
    @State private var image: CGImage?

    var body: some View {
        GeometryReader { geo in
            let pixels = image.map { CGSize(width: $0.width, height: $0.height) } ?? mark.size
            let rect = StillGeometry.fit(pixels, in: geo.size)
            ZStack(alignment: .topLeading) {
                background
                if let image {
                    Image(decorative: image, scale: 1).resizable()
                        .frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
                }
                overlay(rect)
            }
        }
        .clipped()
        .task(id: mark.n) { image = await still.load() }
        .accessibilityElement()
        .accessibilityLabel(mark.kind == .drawing ? "Mark \(mark.n) still, with your drawing" : "Mark \(mark.n) still, clicked point shown")
    }

    @ViewBuilder private func overlay(_ rect: CGRect) -> some View {
        let b = StillGeometry.badge(rect.width)
        if let c = StillGeometry.badgeCentre(mark, in: rect) {
            Text("\(mark.n)").font(.system(size: b * 0.62, weight: .bold)).foregroundStyle(.white)
                .frame(width: b, height: b).background(MarkStyle.orange, in: Circle())
                .position(c)
        }
    }
}
