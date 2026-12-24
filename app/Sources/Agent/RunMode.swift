import Foundation
import SwiftUI

/// Claude Code's own permission mode for a run (021). `bypassPermissions` isn't one of them: Recorder never skips the checks.
enum RunMode: String, Codable, CaseIterable, Sendable {
    case manual, acceptEdits, plan, auto, dontAsk

    /// As Claude Code reports it; nil for one Recorder doesn't offer.
    init?(reported name: String) { self.init(rawValue: name == "default" ? "manual" : name) }

    /// A name this version doesn't know asks for everything.
    init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .manual
    }

    /// Its name to a running session, which knows `manual` only as `default`.
    var name: String { self == .manual ? "default" : rawValue }

    var title: String {
        switch self {
        case .manual: "Manual"
        case .acceptEdits: "Accept Edits"
        case .plan: "Plan"
        case .auto: "Auto"
        case .dontAsk: "Don’t Ask"
        }
    }

    /// The menu's line.
    var detail: String {
        switch self {
        case .manual: "Asks before every edit and command"
        case .acceptEdits: "Edits files in the project without asking"
        case .plan: "Reads and proposes; changes nothing until you approve the plan"
        case .auto: "Claude Code decides what is safe and asks about the rest"
        case .dontAsk: "Refuses whatever isn’t already allowed"
        }
    }

    /// The hand-off card's second sentence.
    var hint: String {
        switch self {
        case .manual: "It asks before it changes anything."
        case .acceptEdits: "It edits files in the project without asking."
        case .plan: "It changes nothing until you approve its plan."
        case .auto: "It decides what is safe and asks about the rest."
        case .dontAsk: "It refuses whatever isn’t already allowed, without asking."
        }
    }

    /// Amber where Claude does things, or refuses them, without asking.
    @MainActor var color: Color { self == .manual || self == .plan ? Palette.cream : Palette.yellow }

    /// The mode a session's file ends with, looking only at what was written after `start`: a terminal notes it at each turn
    /// and at its end, ⇧Tab's changes included.
    static func last(in file: URL, after start: Int) -> RunMode? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.count > start else { return nil }
        // ponytail: the last 256 KB are enough, as every turn ends with the note; read it all if a mode is ever missed.
        let name = data[max(start, data.count - 262_144)...].split(separator: 10).reversed().lazy
            .filter { $0.range(of: Data(#""permission-mode""#.utf8)) != nil }
            .compactMap { ClaudeProcess.parse($0).json }
            .first { $0["type"] as? String == "permission-mode" }?["permissionMode"] as? String
        return name.flatMap(RunMode.init(reported:))
    }
}

/// Files from before there were modes have none.
extension KeyedDecodingContainer {
    func decode(_ type: RunMode.Type, forKey key: Key) throws -> RunMode { try decodeIfPresent(type, forKey: key) ?? .manual }
}

/// The mode's popup, on the hand-off card and beside the message field.
struct ModeMenu: View {
    let mode: RunMode
    var size: CGFloat = 13
    var height: CGFloat = 36
    let pick: (RunMode) -> Void

    var body: some View {
        Menu {
            ForEach(RunMode.allCases, id: \.self) { m in
                Toggle(isOn: Binding(get: { m == mode }, set: { _ in pick(m) })) {
                    Text(m.title)
                    Text(m.detail)
                }
            }
        } label: {
            PopupLabel(title: mode.title, size: size, height: height, icon: nil, color: mode.color)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel("Mode: \(mode.title)")
        .help(mode.detail)
    }
}
