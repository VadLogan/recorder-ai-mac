import AppKit

/// Design 011/03: the bot glyph on an 18 pt grid, y down. One drawing for the menu bar and the HUD.
struct BotPose {
    enum Eyes { case closed, open, squint }
    var eyes: Eyes
    /// Nil: hollow ring (idle, light off).
    var light: CGColor?
    var lightRadius: CGFloat = 1.9
    var lightOpacity: CGFloat = 1
    /// Pulse ring around the light: scale of the light radius and opacity (design 04 "Recording").
    var ring: (scale: CGFloat, opacity: CGFloat)?
    /// Head lean in degrees, negative leans left (design 05).
    var tilt: CGFloat = 0
    /// Eye height multiplier: blink and squint.
    var eyeScale: CGFloat = 1
}

enum Bot {
    /// Draws into `c` scaled so the 18 pt grid fills `side` points. `ink` is the body colour.
    static func draw(_ c: CGContext, _ pose: BotPose, ink: CGColor, side: CGFloat = 18) {
        c.saveGState()
        defer { c.restoreGState() }
        c.scaleBy(x: side / 18, y: side / 18)
        c.setLineCap(.round)
        c.setStrokeColor(ink)
        c.setFillColor(ink)
        if pose.tilt != 0 {
            // CSS transform-origin 50% 100% of the head.
            c.translateBy(x: 9, y: 16.5)
            c.rotate(by: pose.tilt * .pi / 180)
            c.translateBy(x: -9, y: -16.5)
        }
        // Antenna and head.
        c.setLineWidth(1.4)
        c.strokeLineSegments(between: [CGPoint(x: 9, y: 6), CGPoint(x: 9, y: 4.2)])
        c.setLineWidth(1.5)
        c.addPath(CGPath(roundedRect: CGRect(x: 2.2, y: 6.2, width: 13.6, height: 10.3), cornerWidth: 3.2, cornerHeight: 3.2, transform: nil))
        c.strokePath()
        // Light.
        let center = CGPoint(x: 9, y: 2.6)
        if let light = pose.light {
            if let ring = pose.ring, ring.opacity > 0 {
                c.setStrokeColor(light.copy(alpha: ring.opacity) ?? light)
                c.setLineWidth(0.45)
                c.strokeEllipse(in: circle(center, pose.lightRadius * ring.scale))
                c.setStrokeColor(ink)
            }
            c.setFillColor(light.copy(alpha: light.alpha * pose.lightOpacity) ?? light)
            c.fillEllipse(in: circle(center, pose.lightRadius))
            c.setFillColor(ink)
        } else {
            c.setLineWidth(1.1)
            c.strokeEllipse(in: circle(center, 1.6))
        }
        // Face.
        switch pose.eyes {
        case .closed:
            c.setLineWidth(1.5)
            c.strokeLineSegments(between: [CGPoint(x: 5.8, y: 11.4), CGPoint(x: 7.6, y: 11.4),
                                           CGPoint(x: 10.4, y: 11.4), CGPoint(x: 12.2, y: 11.4)])
        case .open:
            eyes(c, centerY: 11.2, height: 3.6 * pose.eyeScale)
        case .squint:
            c.setLineWidth(1.1)
            c.strokeLineSegments(between: [CGPoint(x: 5.6, y: 9.6), CGPoint(x: 7.8, y: 9),
                                           CGPoint(x: 12.4, y: 9.6), CGPoint(x: 10.2, y: 9)])
            eyes(c, centerY: 11.8, height: 2 * pose.eyeScale)
        }
    }

    private static func eyes(_ c: CGContext, centerY: CGFloat, height: CGFloat) {
        for x in [5.9, 10.3] {
            let r = CGRect(x: x, y: centerY - height / 2, width: 1.8, height: height)
            let radius = min(0.9, height / 2)
            c.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
        }
        c.fillPath()
    }

    private static func circle(_ center: CGPoint, _ r: CGFloat) -> CGRect {
        CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
    }

    /// Spec 011 "Menu bar": eyes closed and hollow light when idle; while recording, the light in the state colour
    /// and the face by cause. 010's agent dot sits at the bottom-right, clear of the light.
    @MainActor
    static func menuBarIcon(_ status: RecordingStatus?, agent: AgentState) -> NSImage {
        let pose = status.map { BotPose(eyes: $0.poorVoice ? .squint : .open, light: $0.color.menuBar.cgColor) } ?? BotPose(eyes: .closed)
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
