import AppKit
import SwiftUI

/// Design 013 hexes: the window is always dark, like the HUD.
enum Palette {
    static let ground = Color(hex: 0x0E0F11)
    static let window = Color(hex: 0x1A1C20)
    static let titleBar = Color(hex: 0x15171A)
    static let card = Color(hex: 0x15171A)
    static let line = Color(hex: 0x2C2F35)
    static let control = Color(hex: 0x22252A)
    static let controlBorder = Color(hex: 0x3A3D44)
    static let track = Color(hex: 0x34373E)
    static let well = Color(hex: 0x0B0C0E)
    /// Text fields and search.
    static let field = Color(hex: 0x0B0C0E)
    static let selection = Color(hex: 0x2A2D33)
    static let blue = Color(hex: 0x2F6FE4)
    /// Meetings' waveform and the agent's "Reading" note.
    static let meeting = Color(hex: 0x8FB8FF)
    static let blueText = Color(hex: 0x8FB8FF)
    static let cream = Color(hex: 0xF2EDE3)
    static let text = Color(hex: 0xE4DFD5)
    static let secondary = Color(hex: 0xB9B4AA)
    static let tertiary = Color(hex: 0x9C978E)
    static let green = Color(hex: 0x3DDC74)
    static let yellow = Color(hex: 0xFFC83D)
    static let red = Color(hex: 0xFF4F3A)
    static let redText = Color(hex: 0xFF8A7A)
    /// Bulk delete: a picked row, the bar, the confirm panel and its text, the disabled Delete…, text on red.
    static let picked = Color(hex: 0x3A2422)
    static let bar = Color(hex: 0x1E2024)
    static let confirm = Color(hex: 0x241615)
    static let confirmText = Color(hex: 0xD9CFC8)
    static let redDisabled = Color(hex: 0x5A3A36)
    static let onRed = Color(hex: 0x1A0A07)
    static let boxBorder = Color(hex: 0x6E6A63)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// 010/011's bot glyph with the agent light, and the agent state text, on the right of the title bar.
struct AgentTitleStatus: View {
    let agent: AgentMonitor

    var body: some View {
        let state = agent.state
        HStack(spacing: 6) {
            Canvas { context, _ in
                let pose = BotPose(eyes: state == .none ? .closed : .open, light: state.color?.cgColor)
                context.withCGContext { Bot.draw($0, pose, ink: NSColor(Palette.cream).cgColor) }
            }
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
            Text(state.title).font(.system(size: 12)).foregroundStyle(Palette.secondary)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

