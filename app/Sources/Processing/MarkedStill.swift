import ImageIO
import SwiftUI

/// Where a still comes from: still being captured (a guide being made or saved), or a saved `stills/<n>.jpg`.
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
    let kind: Guide.Mark.Kind
    /// The exact click point (click, label).
    var point: CGPoint?
    /// The exact strokes (drawing), in the order drawn.
    var strokes: [[CGPoint]] = []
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

    /// The click ring's diameter on a still `width` wide: 26 on Ready's 160 pt thumbnails, up to 48 full screen.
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

/// One still with its mark drawn as made (025): Ready's strip, the full-screen view and the finished-mark card.
/// The still file itself stays clean (015).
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
        let d = StillGeometry.ring(rect.width), b = StillGeometry.badge(rect.width)
        if let p = mark.point {
            let q = StillGeometry.map(p, from: mark.size, onto: rect)
            ZStack {
                Circle().fill(GuideStyle.orange.opacity(0.14))
                Circle().strokeBorder(GuideStyle.orange, lineWidth: max(1.5, d / 14))
                Circle().fill(GuideStyle.orange).overlay(Circle().strokeBorder(.white, lineWidth: 1)).frame(width: d * 0.25, height: d * 0.25)
            }
            .frame(width: d, height: d)
            .position(q)
        }
        Path { path in
            for stroke in mark.strokes where !stroke.isEmpty {
                path.addLines(stroke.map { StillGeometry.map($0, from: mark.size, onto: rect) })
            }
        }
        // Same colour and width as on screen (GuideMarksLayer).
        .stroke(GuideStyle.orange, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        if let c = StillGeometry.badgeCentre(mark, in: rect) {
            Text("\(mark.n)").font(.system(size: b * 0.62, weight: .bold)).foregroundStyle(.white)
                .frame(width: b, height: b).background(GuideStyle.orange, in: Circle())
                .position(c)
        }
    }
}
