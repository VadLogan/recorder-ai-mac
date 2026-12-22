import AppKit

/// B-052: the "Pebble" head in headphones, from the Satai brand canvas, on its 64-unit grid, y down.
/// `draw` is the one-colour glyph (menu bar, main window); `drawHead` is the shaded head (HUD).
struct BotPose {
    enum Eyes { case closed, open, squint }
    var eyes: Eyes
    /// State colour of the face. Nil: the glyph's ink.
    var light: CGColor?
    /// Shaded head only, from here down. The light on the ear cup.
    var lightOpacity: CGFloat = 1
    /// Opacity of the glow that fills the screen; nil for none.
    var glow: CGFloat?
    var smile = false
    /// Head lean in degrees, negative leans left.
    var tilt: CGFloat = 0
    /// Vertical offset in grid units, negative is up.
    var lift: CGFloat = 0
    /// Eye height multiplier: blink.
    var eyeScale: CGFloat = 1
}

enum Bot {
    /// The menu bar glyph, scaled so its 18 pt box fills `side` points. `ink` is the body colour.
    static func draw(_ c: CGContext, _ pose: BotPose, ink: CGColor, side: CGFloat = 18) {
        c.saveGState()
        defer { c.restoreGState() }
        c.scaleBy(x: side / 64, y: side / 64)
        c.translateBy(x: 32, y: 32)
        c.scaleBy(x: 1.12, y: 1.12)
        c.translateBy(x: -32, y: -29)
        c.setLineCap(.round)
        c.setStrokeColor(ink)
        c.setFillColor(ink)
        c.setLineWidth(5)
        c.addPath(band)
        c.strokePath()
        for x in [3.5, 50.5] { c.addPath(rounded(CGRect(x: x, y: 21, width: 10, height: 18), 5)) }
        c.fillPath()
        c.setLineWidth(5.5)
        c.addPath(pebble(17.5, 13.5))
        c.strokePath()
        c.setFillColor(pose.light ?? ink)
        switch pose.eyes {
        case .open: eyes(c, x: [23, 35], centerY: 28.5, width: 6, height: 9 * pose.eyeScale, radius: 2)
        case .closed, .squint: eyes(c, x: [22, 34], centerY: 29.5, width: 8, height: 3.6, radius: 1.8)
        }
    }

    /// The shaded head, filling `side` points. `tint` replaces the metal of the headband (045's orange).
    static func drawHead(_ c: CGContext, _ pose: BotPose, tint: CGColor? = nil, side: CGFloat) {
        let light = pose.light ?? CGColor(gray: 1, alpha: 1)
        c.saveGState()
        defer { c.restoreGState() }
        c.scaleBy(x: side / 54, y: side / 54)
        c.translateBy(x: -5, y: -0.5 + pose.lift)
        c.translateBy(x: 32, y: 28)
        c.rotate(by: pose.tilt * .pi / 180)
        c.translateBy(x: -32, y: -28)

        let bandShape = band.copy(strokingWithWidth: 2.3, lineCap: .round, lineJoin: .round, miterLimit: 10)
        if let tint {
            c.setFillColor(tint)
            c.addPath(bandShape)
            c.fillPath()
        } else {
            fill(c, bandShape, metal, 11, 25)
        }
        let shell = pebble(19.5, 15.5), glass = pebble(16.6, 12.8)
        fill(c, shell, shellShade, 14.5, 45.5)
        c.setStrokeColor(tint ?? CGColor(gray: 1, alpha: 0.16))
        c.setLineWidth(0.6)
        c.addPath(shell)
        c.strokePath()
        c.setFillColor(CGColor(srgbRed: 5 / 255, green: 5 / 255, blue: 6 / 255, alpha: 1))
        c.addPath(glass)
        c.fillPath()
        fill(c, glass, shine, 17.2, 42.8)
        if let glow = pose.glow, let clear = light.copy(alpha: 0), let lit = light.copy(alpha: 0.35 * glow),
           let gradient = CGGradient(colorsSpace: nil, colors: [lit, clear] as CFArray, locations: nil) {
            c.saveGState()
            c.addPath(glass)
            c.clip()
            c.drawRadialGradient(gradient, startCenter: CGPoint(x: 32, y: 30), startRadius: 0,
                                 endCenter: CGPoint(x: 32, y: 30), endRadius: 18, options: [])
            c.restoreGState()
        }

        c.setFillColor(light)
        switch pose.eyes {
        case .open: eyes(c, x: [23.5, 35.5], centerY: 27.8, width: 5, height: 7.6 * pose.eyeScale, radius: 1.7)
        case .closed, .squint: eyes(c, x: [23, 35], centerY: 27.8, width: 6, height: 2.4, radius: 1.2)
        }
        if pose.smile {
            c.setStrokeColor(light)
            c.setLineCap(.round)
            c.setLineWidth(1.5)
            c.move(to: CGPoint(x: 29.6, y: 36))
            c.addQuadCurve(to: CGPoint(x: 34.4, y: 36), control: CGPoint(x: 32, y: 38))
            c.strokePath()
        }
        for x in [6.5, 50] { fill(c, rounded(CGRect(x: x, y: 22.5, width: 7.5, height: 15), 3.75), cup, 22.5, 37.5) }
        c.setFillColor(light.copy(alpha: pose.lightOpacity) ?? light)
        c.fillEllipse(in: CGRect(x: 52.35, y: 28.6, width: 2.8, height: 2.8))
    }

    // Immutable Core Graphics objects, only not marked Sendable: safe to share.
    private nonisolated(unsafe) static let band: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 10.5, y: 25))
        p.addCurve(to: CGPoint(x: 53.5, y: 25), control1: CGPoint(x: 10.5, y: 6.5), control2: CGPoint(x: 53.5, y: 6.5))
        return p
    }()

    /// The head outline: a superellipse (exponent 4.2) around (32, 30) with half-axes `a` and `b`.
    private static func pebble(_ a: CGFloat, _ b: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.addLines(between: (0..<72).map { i in
            let t = CGFloat(i) * .pi / 36, x = cos(t), y = sin(t)
            return CGPoint(x: 32 + a * copysign(pow(abs(x), 2 / 4.2), x), y: 30 + b * copysign(pow(abs(y), 2 / 4.2), y))
        })
        p.closeSubpath()
        return p
    }

    private static func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
        let radius = min(radius, r.width / 2, r.height / 2)
        return CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private static func eyes(_ c: CGContext, x: [CGFloat], centerY: CGFloat, width: CGFloat, height: CGFloat, radius: CGFloat) {
        for x in x { c.addPath(rounded(CGRect(x: x, y: centerY - height / 2, width: width, height: height), radius)) }
        c.fillPath()
    }

    // Immutable Core Graphics objects, only not marked Sendable: safe to share.
    private nonisolated(unsafe) static let metal = shade(0xC4C7CE, 0x5E6067)
    private nonisolated(unsafe) static let shellShade = shade(0x4A4C53, 0x1A1B1F)
    private nonisolated(unsafe) static let cup = shade(0x3A3C42, 0x16171A)
    private nonisolated(unsafe) static let shine = CGGradient(colorsSpace: nil, colors: [CGColor(gray: 1, alpha: 0.1), CGColor(gray: 1, alpha: 0)] as CFArray,
                                          locations: [0, 0.45])!

    private static func shade(_ top: UInt32, _ bottom: UInt32) -> CGGradient {
        CGGradient(colorsSpace: nil, colors: [NSColor(hex: top).cgColor, NSColor(hex: bottom).cgColor] as CFArray, locations: nil)!
    }

    /// Fills `path` with a vertical gradient from `top` to `bottom`.
    private static func fill(_ c: CGContext, _ path: CGPath, _ gradient: CGGradient, _ top: CGFloat, _ bottom: CGFloat) {
        c.saveGState()
        c.addPath(path)
        c.clip()
        c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: bottom),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }

    /// Spec 011 "Menu bar", B-052: one colour when idle; while recording, the eyes in the state colour, squinting for a
    /// voice problem. 010's agent dot sits at the bottom-right.
    @MainActor
    static func menuBarIcon(_ status: RecordingStatus?, agent: AgentState) -> NSImage {
        let pose = status.map { BotPose(eyes: $0.poorVoice ? .squint : .open, light: $0.color.menuBar.cgColor) } ?? BotPose(eyes: .open)
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            // Drawn at display time, so labelColor follows the menu bar's light or dark appearance like a template.
            draw(c, pose, ink: NSColor.labelColor.cgColor)
            if let color = agent.color {
                let dot = CGRect(x: 13, y: 13, width: 5, height: 5)
                c.setBlendMode(.clear)
                c.fillEllipse(in: dot.insetBy(dx: -1.2, dy: -1.2))
                c.setBlendMode(.normal)
                c.setFillColor(color.cgColor)
                c.fillEllipse(in: dot)
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = (status.map { "Recorder, \($0.accessibilityLabel)" } ?? "Recorder") + ", \(agent.title)"
        return image
    }
}

extension RecordingStatus.Color {
    /// System colours, so dark mode and Increase Contrast work in the menu bar.
    var menuBar: NSColor {
        switch self { case .green: .systemGreen; case .yellow: .systemYellow; case .red: .systemRed }
    }
}
