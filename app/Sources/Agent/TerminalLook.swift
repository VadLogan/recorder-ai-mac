import SwiftTerm
import SwiftUI

/// The look the owner picked for the terminal: "6. Satai" on the "Terminal looks" canvas, dark and light. Claude Code gets a
/// theme that names colours of the terminal, not fixed ones, so a run follows the appearance while it goes on.
enum Satai {
    typealias Pair = (dark: UInt32, light: UInt32)
    static let ground: Pair = (0x0C1430, 0xFAFBFE)
    static let text: Pair = (0xD3DBEF, 0x1F2A4B)
    static let caret: Pair = (0xF1F4FB, 0x0C1633)
    static let selection: Pair = (0x34488F, 0xBFD0FA)
    static let edge: Pair = (0x26335A, 0xC3CEE3)
    static let band: Pair = (0x1D3AA6, 0x2347C5)
    static let wave: Pair = (0x3D5EDB, 0x6C87EA)
    static let coral: UInt32 = 0xFF7A68
    /// Glass: how solid the strips under the text are. Any less, and the lightest of `ansi` can't be read over a dark app.
    static let strip: CGFloat = 0.97

    /// The 16 colours programs pick by number. White is text and black is ink in light mode too, where white can't be read.
    static let ansi: [Pair] = [(0x26335A, 0x0C1633), (0xFF9385, 0xB32A18), (0x7FD6B0, 0x1E7A5A), (0xF2CC80, 0x855700),
                               (0x9DB2F5, 0x2347C5), (0xD3B0F0, 0x7A3AA0), (0x8FD6EA, 0x0F6C80), (0xD3DBEF, 0x1F2A4B),
                               (0x93A2CC, 0x51608C), (0xFFB3A8, 0xB32A18), (0x7FD6B0, 0x1E7A5A), (0xFFE0A3, 0x7A5200),
                               (0xA9BBF5, 0x2347C5), (0xE6CCFA, 0x7A3AA0), (0xB5E8F5, 0x0F6C80), (0xF1F4FB, 0x0C1633)]
    /// What Claude Code's theme calls a colour, and ours for it. They take the numbers from `first` on, which programs hardly use.
    static let first = 89
    static let theme: [(tokens: [String], color: Pair)] = [
        (["inactive"], (0x93A2CC, 0x51608C)),
        (["subtle", "promptBorder"], (0x33437A, 0xC3CEE3)),
        (["permission", "suggestion"], (0xA9BBF5, 0x2347C5)),
        (["userMessageBackground", "userMessageBackgroundHover", "bashMessageBackgroundColor", "memoryBackgroundColor"], (0x1B2957, 0xDFE7FA)),
        (["diffAdded", "diffAddedDimmed"], (0x17357E, 0xDAE5FF)),
        (["diffAddedWord"], (0x2A4FB0, 0xB5C9FF)),
        (["diffRemoved", "diffRemovedDimmed"], (0x4A2033, 0xFFE3DE)),
        (["diffRemovedWord"], (0x7A2E43, 0xFFC4BB)),
    ]

    static func color(_ pair: Pair) -> SwiftUI.Color { SwiftUI.Color(dark: pair.dark, light: pair.light) }

    // ponytail: not in the app, so a Mac without JetBrains Mono gets the system's; bundle it (OFL) once others use Recorder.
    static func font(_ size: CGFloat) -> NSFont {
        ["JetBrainsMono-Regular", "JetBrainsMonoNFM-Regular"].lazy.compactMap { NSFont(name: $0, size: size) }.first
            ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

/// What Claude Code gets for its look, for Recorder's runs only: a plugin folder with the theme, and a status line that prints
/// nothing but writes down what the terminal's header shows. The user's own settings and themes stay as they are.
// ponytail: it takes the place of a status line of the user's own; read their settings first if that is missed.
enum ClaudeLook {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recorder-terminal")

    /// Written at each start: macOS clears its temporary folder.
    static func write() {
        let slots = Satai.theme.enumerated().flatMap { i, entry in entry.tokens.map { ($0, "ansi256(\(Satai.first + i))") } }
        // Claude Code's logo keeps its colour.
        let theme: [String: Any] = ["name": "Satai", "base": "dark-ansi", "overrides": Dictionary(uniqueKeysWithValues: slots + [("claude", "#D97757")])]
        let plugin = ["name": folder.lastPathComponent, "version": "1.0.0", "description": "The colours of the terminal in Recorder"]
        for (path, json) in [("themes/satai.json", theme), (".claude-plugin/plugin.json", plugin)] {
            let file = folder.appendingPathComponent(path)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONSerialization.data(withJSONObject: json, options: .sortedKeys).write(to: file, options: .atomic)
        }
    }

    static func arguments(session: String) -> [String] {
        let settings: [String: Any] = ["theme": "custom:\(folder.lastPathComponent):satai",
                                       "statusLine": ["type": "command", "command": statusLine(to: RunFacts.file(of: session))]]
        let data = try! JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes]) // only strings
        return ["--plugin-dir", folder.path, "--settings", String(decoding: data, as: UTF8.self)]
    }

    /// `jq` is part of macOS 15.
    static func statusLine(to file: URL) -> String {
        "/usr/bin/jq -c --arg branch \"$(git branch --show-current 2>/dev/null)\" "
            + "'{model: .model.display_name, context: .context_window.used_percentage, $branch}' > \(AgentLauncher.quote(file.path))"
    }
}

/// What the terminal's header shows besides the project. Claude Code hides its status line while it asks something; this stays.
struct RunFacts: Decodable, Equatable {
    var model: String?
    var context: Double?
    var branch: String?

    static func file(of session: String) -> URL { ClaudeLook.folder.appendingPathComponent(session + ".json") }
    /// Nil while it is being written.
    static func read(_ file: URL) -> RunFacts? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(RunFacts.self, from: $0) } }
}

/// The band over the terminal: the run's state, the project, engraved lines, and what Claude Code says of itself.
struct TerminalHeader: View {
    let project: String
    let state: RunState
    let facts: RunFacts?
    /// Nil without a terminal to look through.
    let isGlass: Binding<Bool>?

    var body: some View {
        HStack(spacing: 12) {
            parts
            if let isGlass { GlassButton(isOn: isGlass) }
        }
        .padding(.leading, 18).padding(.trailing, isGlass != nil ? 8 : facts == nil ? 0 : 18).frame(height: 42)
        .background(Satai.color(Satai.band))
    }

    private var parts: some View {
        HStack(spacing: 12) {
            Circle().fill(state == .needsInput ? SwiftUI.Color(hex: Satai.coral) : .white.opacity(state == .working ? 1 : 0.6))
                .frame(width: 9, height: 9)
                .padding(2).background(state == .needsInput ? .white : .clear, in: Circle())
                .accessibilityHidden(true)
            Text(verbatim: project).truncationMode(.middle).layoutPriority(1)
            Waves().frame(minWidth: 0, maxWidth: .infinity)
            if let facts {
                HStack(spacing: 16) {
                    if let branch = facts.branch, !branch.isEmpty {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.triangle.branch").font(.system(size: 11, weight: .medium)).accessibilityLabel("Branch")
                            Text(verbatim: DiffBox.visible(branch)).truncationMode(.middle)
                        }
                    }
                    if let model = facts.model { Text(verbatim: DiffBox.visible(model)).fixedSize() }
                    if let context = facts.context { Text("Context \(Int(min(max(context, 0), 100)))%").fixedSize() }
                }
                .layoutPriority(1)
            }
        }
        .font(Font(Satai.font(12.5)).weight(.medium)).lineLimit(1).foregroundStyle(.white)
        .accessibilityElement(children: .combine)
    }

    /// Makes the page and the terminal clear, so the app behind Recorder can be seen changing.
    private struct GlassButton: View {
        @Binding var isOn: Bool

        var body: some View {
            Button { isOn.toggle() } label: {
                Label("Glass", systemImage: "square.on.square.dashed").font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isOn ? SwiftUI.Color(hex: Satai.band.dark) : .white)
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(isOn ? .white : SwiftUI.Color(hex: Satai.band.dark), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(SwiftUI.Color(hex: 0x93A9EE)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).fixedSize()
            .help("See the app behind Recorder")
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(isOn ? "On" : "Off")
        }
    }

    /// The engraving of the Satai page, in the space the text leaves.
    private struct Waves: View {
        var body: some View {
            Canvas { context, size in
                var lines = Path()
                for (start, rise, step) in [(CGFloat(0), CGFloat(-7), CGFloat(7)), (-60, 4.2, 14)] {
                    for y in stride(from: -7, to: size.height + 7, by: step) {
                        lines.move(to: CGPoint(x: start, y: y))
                        for (i, x) in stride(from: start, to: size.width, by: 60).enumerated() {
                            lines.addQuadCurve(to: CGPoint(x: x + 60, y: y), control: CGPoint(x: x + 30, y: y + (i % 2 == 0 ? rise : -rise)))
                        }
                    }
                }
                context.stroke(lines, with: .color(Satai.color(Satai.wave)))
            }
            .accessibilityHidden(true)
        }
    }
}
