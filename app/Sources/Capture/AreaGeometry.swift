import CoreGraphics

/// A frame handle in the area picker. Edges resize one axis, corners both.
enum Handle: CaseIterable {
    case top, bottom, left, right, topLeft, topRight, bottomLeft, bottomRight

    var movesLeft: Bool { self == .left || self == .topLeft || self == .bottomLeft }
    var movesRight: Bool { self == .right || self == .topRight || self == .bottomRight }
    var movesTop: Bool { self == .top || self == .topLeft || self == .topRight }
    var movesBottom: Bool { self == .bottom || self == .bottomLeft || self == .bottomRight }
}

/// Picker rects are display-local points with a top-left origin (what `SCStreamConfiguration.sourceRect` takes).
/// Click filtering works in Quartz global points (top-left origin of the primary display).
enum AreaGeometry {
    // ponytail: 320×200 is the plan's assumed minimum; tune during the eval.
    static let minSize = CGSize(width: 320, height: 200)
    static let defaultSize = CGSize(width: 800, height: 500)
    /// Gap between the picked app window and the bar or HUD (B-021).
    static let windowBarGap: CGFloat = 12

    static func centred(_ size: CGSize, in bounds: CGRect) -> CGRect {
        CGRect(x: (bounds.midX - size.width / 2).rounded(), y: (bounds.midY - size.height / 2).rounded(),
               width: size.width, height: size.height)
    }

    /// Moves only the edges the handle owns, never past `bounds` and never below `minSize`.
    static func resize(_ r: CGRect, handle: Handle, by d: CGSize, within b: CGRect) -> CGRect {
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        if handle.movesLeft { minX = min(max(r.minX + d.width, b.minX), maxX - minSize.width) }
        if handle.movesRight { maxX = max(min(r.maxX + d.width, b.maxX), minX + minSize.width) }
        if handle.movesTop { minY = min(max(r.minY + d.height, b.minY), maxY - minSize.height) }
        if handle.movesBottom { maxY = max(min(r.maxY + d.height, b.maxY), minY + minSize.height) }
        return CGRect(x: minX.rounded(), y: minY.rounded(), width: (maxX - minX).rounded(), height: (maxY - minY).rounded())
    }

    static func move(_ r: CGRect, by d: CGSize, within b: CGRect) -> CGRect {
        CGRect(x: min(max(r.minX + d.width, b.minX), b.maxX - r.width).rounded(),
               y: min(max(r.minY + d.height, b.minY), b.maxY - r.height).rounded(),
               width: r.width, height: r.height)
    }

    /// Fits a remembered or typed rect onto the current screen.
    static func clamp(_ r: CGRect, within b: CGRect) -> CGRect {
        let size = CGSize(width: min(max(r.width, minSize.width), b.width).rounded(),
                          height: min(max(r.height, minSize.height), b.height).rounded())
        return move(CGRect(origin: r.origin, size: size), by: .zero, within: b)
    }

    /// Centre of a bar of `size` hugging `area` (B-020): just below it, else just above, else inside along its bottom.
    /// Top-left origin; x is kept on `bounds`.
    static func barCenter(size: CGSize, around area: CGRect, within b: CGRect, gap: CGFloat = 14) -> CGPoint {
        let half = size.height / 2
        let y = area.maxY + gap + size.height <= b.maxY ? area.maxY + gap + half
            : area.minY - gap - size.height >= b.minY ? area.minY - gap - half
            : area.maxY - gap - half
        let x = size.width >= b.width ? b.midX : min(max(area.midX, b.minX + size.width / 2), b.maxX - size.width / 2)
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    static func cocoaToQuartz(_ p: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    /// Point relative to the area's top-left, or nil when it is outside the area (dropped).
    static func areaPoint(_ global: CGPoint, area: CGRect) -> CGPoint? {
        area.contains(global) ? CGPoint(x: global.x - area.minX, y: global.y - area.minY) : nil
    }
}
