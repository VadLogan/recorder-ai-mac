import SwiftUI

/// The look the owner picked for the terminal: "Glass" on the "Terminal looks" canvas. It is dark in both appearances.
enum Glass {
    static let tint: UInt32 = 0x0D1822
    static let text: UInt32 = 0xEEF6F8
    static let dim: UInt32 = 0xA9C0C9
    static let peach: UInt32 = 0xFFC38A
    static let green: UInt32 = 0x7BF0B4
    static let blue: UInt32 = 0x93D7FF
    static let pill: UInt32 = 0x34454F
    /// The 16 colours programs pick by number.
    static let ansi: [UInt32] = [0x22333D, 0xFFA598, green, peach, blue, 0xF3B4F0, 0x8FE9EE, 0xDCE8EC,
                                 dim, 0xFFBDB3, 0xA6F7CF, 0xFFD9B0, 0xB9E5FF, 0xF8CFF6, 0xB9F3F6, 0xFFFFFF]

    static func color(_ hex: UInt32) -> Color { Color(nsColor: NSColor(hex: hex)) }
}

/// Frosted glass over a colourful ground; plain with Reduce Transparency.
struct GlassPanel<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceTransparency) private var isPlain
    private let inset: CGFloat = 22

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        content
            .background {
                if isPlain { Glass.color(Glass.tint) } else {
                    // The ground again where it is, out of focus and darkened.
                    Ground().blur(radius: inset).padding(-inset).overlay(Glass.color(Glass.tint).opacity(0.74))
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.26)))
            .padding(inset)
            .background { Ground() }
            .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    private struct Ground: View {
        var body: some View {
            Canvas { context, size in
                // Drawn on the canvas at 888 × 640.
                context.scaleBy(x: size.width / 888, y: size.height / 640)
                func fill(_ hex: UInt32, _ draw: (inout Path) -> Void) { context.fill(Path(draw), with: .color(Glass.color(hex))) }
                func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
                fill(0x0E6A80) { $0.addRect(CGRect(x: 0, y: 0, width: 888, height: 640)) }
                fill(0xF08A5D) {
                    $0.addLines([p(0, 0), p(888, 0), p(888, 170)])
                    $0.addCurve(to: p(360, 150), control1: p(700, 260), control2: p(560, 60))
                    $0.addCurve(to: p(0, 220), control1: p(160, 240), control2: p(90, 290))
                }
                fill(0xD9486E) {
                    $0.move(to: p(0, 150))
                    $0.addCurve(to: p(430, 170), control1: p(160, 250), control2: p(280, 110))
                    $0.addCurve(to: p(888, 130), control1: p(580, 230), control2: p(720, 280))
                    $0.addLine(to: p(888, 330))
                    $0.addCurve(to: p(330, 360), control1: p(700, 430), control2: p(520, 260))
                    $0.addCurve(to: p(0, 370), control1: p(140, 460), control2: p(90, 410))
                }
                fill(0x134E7C) {
                    $0.addLines([p(0, 640), p(0, 470)])
                    $0.addCurve(to: p(520, 460), control1: p(180, 400), control2: p(330, 540))
                    $0.addCurve(to: p(888, 430), control1: p(710, 380), control2: p(760, 380))
                    $0.addLine(to: p(888, 640))
                }
            }
            .accessibilityHidden(true)
        }
    }
}

/// Claude Code's status line in Recorder's terminal: model, project, branch and context, as pills. No changed
/// lines: it doesn't count edits made by shell commands, and the Changed files card does. Claude Code
/// runs it and passes the facts as JSON; `jq` is part of macOS 15.
// ponytail: it takes the place of a status line of the user's own, in Recorder's runs only; read their settings first if that is missed.
enum StatusLine {
    static let command: String = {
        func rgb(_ hex: UInt32) -> String { "\(hex >> 16 & 0xFF);\(hex >> 8 & 0xFF);\(hex & 0xFF)" }
        let pill = rgb(Glass.pill)
        let program = #"""
        def pill(c): tostring | gsub("[[:cntrl:]]"; "") | if . == "" then empty else
          "\u001b[0;38;2;PILLm\ue0b6\u001b[48;2;PILL;38;2;\(c)m\(.)\u001b[0;38;2;PILLm\ue0b4\u001b[0m " end;
        (.model.display_name // "" | pill("PEACH")),
        (.workspace.project_dir // "" | split("/") | last // "" | pill("TEXT")),
        ($branch | pill("BLUE")),
        ("Context \(.context_window.used_percentage // 0 | floor)%" | pill("TEXT"))
        """#
        .replacingOccurrences(of: "PILL", with: pill).replacingOccurrences(of: "PEACH", with: rgb(Glass.peach))
        .replacingOccurrences(of: "TEXT", with: rgb(Glass.text)).replacingOccurrences(of: "BLUE", with: rgb(Glass.blue))
        return "/usr/bin/jq -j --arg branch \"$(git branch --show-current 2>/dev/null)\" \(AgentLauncher.quote(program))"
    }()

    /// For `--settings`: this run only, the user's own settings stay.
    static let settings: String = {
        let all: [String: Any] = ["theme": "dark", "statusLine": ["type": "command", "command": command]]
        let data = try! JSONSerialization.data(withJSONObject: all, options: [.sortedKeys, .withoutEscapingSlashes]) // only strings
        return String(decoding: data, as: UTF8.self)
    }()
}
