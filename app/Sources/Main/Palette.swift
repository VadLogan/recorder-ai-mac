import AppKit
import SwiftUI

/// Design 013 (dark) and 046's light artboard hexes. Each colour resolves with the window's appearance (System, Light
/// or Dark, Settings › Appearance).
enum Palette {
    static let ground = Color(dark: 0x0E0F11, light: 0xE9E7E2)
    static let window = Color(dark: 0x1A1C20, light: 0xFFFFFF)
    static let titleBar = Color(dark: 0x15171A, light: 0xF6F5F2)
    static let card = Color(dark: 0x15171A, light: 0xF6F5F2)
    static let line = Color(dark: 0x2C2F35, light: 0xE0DDD6)
    static let control = Color(dark: 0x22252A, light: 0xEFEDE8)
    static let controlBorder = Color(dark: 0x3A3D44, light: 0xCFCBC3)
    static let track = Color(dark: 0x34373E, light: 0xD9D6CF)
    static let well = Color(dark: 0x0B0C0E, light: 0xF1F0EC)
    /// Text fields and search.
    static let field = Color(dark: 0x0B0C0E, light: 0xFFFFFF)
    static let selection = Color(dark: 0x2A2D33, light: 0xE4E1DA)
    static let blue = Color(dark: 0x2F6FE4, light: 0x2F6FE4)
    /// Meetings' waveform and the agent's "Reading" note.
    static let meeting = Color(dark: 0x8FB8FF, light: 0x2F6FE4)
    static let blueText = Color(dark: 0x8FB8FF, light: 0x2F6FE4)
    /// Primary text and glyphs.
    static let cream = Color(dark: 0xF2EDE3, light: 0x1D1F23)
    static let text = Color(dark: 0xE4DFD5, light: 0x1D1F23)
    static let secondary = Color(dark: 0xB9B4AA, light: 0x5E5A53)
    static let tertiary = Color(dark: 0x9C978E, light: 0x6B675F)
    static let green = Color(dark: 0x3DDC74, light: 0x1E7A41)
    static let yellow = Color(dark: 0xFFC83D, light: 0x8A5A00)
    static let red = Color(dark: 0xFF4F3A, light: 0xFF4F3A)
    static let redText = Color(dark: 0xFF8A7A, light: 0xB8321F)
    /// Bulk delete: a picked row, the bar, the confirm panel and its text, the disabled Delete…, text on red.
    static let picked = Color(dark: 0x3A2422, light: 0xFBE3DF)
    static let bar = Color(dark: 0x1E2024, light: 0xEFEDE8)
    static let confirm = Color(dark: 0x241615, light: 0xFDECE9)
    static let confirmText = Color(dark: 0xD9CFC8, light: 0x5E5A53)
    static let redDisabled = Color(dark: 0x5A3A36, light: 0xF2B8AF)
    static let onRed = Color(dark: 0x1A0A07, light: 0x1A0A07)
    /// 021: a folder that doesn't look like a project.
    static let warning = Color(dark: 0x2A2312, light: 0xFBF3E0)
    /// 021: a diff's added and removed lines.
    static let added = Color(dark: 0x14301E, light: 0xE3F1E6)
    static let removed = Color(dark: 0x3A1C18, light: 0xFBE6E2)
    static let boxBorder = Color(dark: 0x6E6A63, light: 0xA8A399)
    /// The video's control bar.
    static let controlBar = Color(nsColor: NSColor(name: nil) { $0.isDark ? NSColor(hex: 0x0E0F11).withAlphaComponent(0.85) : NSColor.white.withAlphaComponent(0.9) })
}

/// Settings › Appearance.
enum AppearanceChoice: String, CaseIterable {
    case system, light, dark

    var title: String { rawValue.capitalized }
    /// The window's appearance: nil follows the Mac.
    var appearance: NSAppearance? {
        switch self { case .system: nil; case .light: NSAppearance(named: .aqua); case .dark: NSAppearance(named: .darkAqua) }
    }

    static var current: AppearanceChoice {
        AppearanceChoice(rawValue: UserDefaults.standard.string(forKey: Prefs.appearance) ?? "") ?? .system
    }
}

/// 010's bot glyph in the text colour of the appearance it is drawn in.
struct BotGlyph: View {
    let state: AgentState
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, _ in
            let pose = BotPose(eyes: state == .none ? .closed : .open, light: state.color?.cgColor)
            context.withCGContext { Bot.draw($0, pose, ink: NSColor(hex: scheme == .dark ? 0xF2EDE3 : 0x1D1F23).cgColor) }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

extension Color {
    /// A colour that follows the appearance it is drawn in.
    init(dark: UInt32, light: UInt32) {
        self.init(nsColor: NSColor(name: nil) { $0.isDark ? NSColor(hex: dark) : NSColor(hex: light) })
    }

    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// 010/011's bot glyph with the agent light, and the agent state text, on the right of the title bar.
struct AgentTitleStatus: View {
    let agent: AgentMonitor
    /// 021: what Claude does here comes first.
    var runs: AgentRuns?

    var body: some View {
        let state = agent.state
        HStack(spacing: 6) {
            BotGlyph(state: state)
            Text(runs?.headline ?? state.title).font(.system(size: 12)).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 12)
        // The title bar gives it one size for good, so it is wide enough for every text.
        .frame(width: 320, height: 28, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }
}

