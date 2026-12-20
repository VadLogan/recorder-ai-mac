import Foundation

/// Spec 046: the idle menu's rows that open the main window, as data: the 3 newest ready items and the page rows.
@MainActor
enum MenuModel {
    /// A Recent row: icon, title, then length, marks and Read. One click opens the item in the main window.
    struct Recent: Equatable {
        enum Icon: Equatable {
            case meeting
            /// A recording with marks: its mark-state SF Symbol.
            case marks(String)
            case recording
        }

        let id: String
        let icon: Icon
        let title: String
        let detail: String
        var destination: Destination { .item(id) }
        /// NSMenu draws one title per item: "Login flow fixes  3:40 · 2 of 4 done".
        var text: String { "\(title)  \(detail)" }
        var symbol: String {
            switch icon { case .meeting: "waveform"; case let .marks(s): s; case .recording: "play.rectangle" }
        }
    }

    /// The 3 newest ready items, recordings and meetings mixed.
    static func recent(library: Library, agent: AgentMonitor) -> [Recent] {
        let recordings = library.recordings.filter { $0.manifest.status == .ready }.map { r in
            (r.manifest.createdAt, Recent(id: r.id, icon: r.hasMarks ? .marks(r.markState.symbol) : .recording, title: r.manifest.title,
                                          detail: detail(r.manifest.durationSec, marks: r.hasMarks ? r.markState.text : nil, id: r.id, agent: agent)))
        }
        let meetings = library.meetings.filter { $0.manifest.status == .ready }.map { m in
            (m.manifest.createdAt, Recent(id: m.id, icon: .meeting, title: m.manifest.title,
                                          detail: detail(m.manifest.durationSec, marks: nil, id: m.id, agent: agent)))
        }
        return (recordings + meetings).sorted { $0.0 > $1.0 }.prefix(3).map(\.1)
    }

    /// "3:40 · 2 of 4 done · Read" ("Reading…" while an agent reads it).
    static func detail(_ seconds: Double, marks: String?, id: String, agent: AgentMonitor) -> String {
        var parts = [formatDuration(seconds)]
        if let marks { parts.append(marks) }
        if agent.state.readingID == id { parts.append("Reading…") } else if agent.snapshot.lastRead(of: id) != nil { parts.append("Read") }
        return parts.joined(separator: " · ")
    }

    /// "Permissions · 2 of 3 allowed".
    static func permissionsText(_ permissions: Permissions) -> String {
        "Permissions · \(permissions.grantedCount) of \(Permissions.Kind.allCases.count) allowed"
    }

    /// The idle menu, top to bottom. Flat by construction: no row holds other rows, so nothing can be a submenu.
    enum Row: Equatable {
        case agent, connect, finishSetup, startRecording, caption, recentHeader
        case recent(Recent)
        case page(Page)
        case quit, divider
    }

    static func rows(library: Library, agent: AgentMonitor, onboardingDone: Bool) -> [Row] {
        var rows: [Row] = [.agent]
        if agent.state == .none { rows.append(.connect) }
        rows.append(.divider)
        if !onboardingDone { rows += [.finishSetup, .divider] }
        rows += [.startRecording, .caption, .divider]
        let recent = recent(library: library, agent: agent)
        if !recent.isEmpty { rows += [.recentHeader] + recent.map(Row.recent) }
        rows += [.page(.openRecorder), .divider, .page(.permissions), .page(.settings), .divider, .quit]
        return rows
    }

    /// The rows under Recent that open the main window, in menu order.
    enum Page: CaseIterable {
        case openRecorder, permissions, settings
        var destination: Destination {
            switch self { case .openRecorder: .list; case .permissions: .permissions; case .settings: .settings }
        }
    }
}
