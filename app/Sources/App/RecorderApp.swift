import SwiftUI

@main
struct RecorderApp: App {
    @State private var library: Library
    @State private var capture: CaptureController
    @State private var installer: ModelInstaller
    @State private var permissions = Permissions()
    @State private var agent: AgentMonitor
    private let notifier = AgentNotifier()
    @AppStorage(Prefs.onboardingDone) private var onboardingDone = false

    init() {
        let library = Library()
        let installer = ModelInstaller()
        _library = State(initialValue: library)
        let agent = AgentMonitor(dir: library.agentDir)
        let notifier = notifier
        agent.onConnect = { notifier.connected($0) }
        agent.onRead = { read in
            // Reads of recordings that no longer exist are ignored.
            if let m = library.recordings.first(where: { $0.id == read.id })?.manifest { notifier.read(read, title: m.title) }
        }
        _agent = State(initialValue: agent)
        _installer = State(initialValue: installer)
        _capture = State(initialValue: CaptureController(library: library, installer: installer, agent: agent))
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(library: library, capture: capture, permissions: permissions, agent: agent, onboardingDone: onboardingDone)
        } label: {
            MenuBarLabel(library: library, capture: capture, agent: agent)
        }

        Window("Welcome to Recorder", id: "onboarding") {
            OnboardingView(permissions: permissions, installer: installer)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(onboardingDone ? .suppressed : .presented)

        Window("Recordings", id: "recordings") {
            RecordingsView(library: library, agent: agent)
        }
        .defaultSize(width: 1100, height: 760)

        Settings {
            SettingsView(permissions: permissions, library: library, installer: installer, agent: agent)
        }
    }
}

/// Design 011/03: the bot with the recording status on its antenna, and the timer. Design 010/01: agent dot.
/// Always rendered, so it also hands the capture controller a way to open the Recordings window.
private struct MenuBarLabel: View {
    let library: Library
    let capture: CaptureController
    let agent: AgentMonitor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let icon = Image(nsImage: Bot.menuBarIcon(capture.session?.status, agent: agent.state))
        Group {
            if let session = capture.session {
                Label { Text(formatDuration(session.elapsed)) } icon: { icon }.labelStyle(.titleAndIcon)
            } else {
                icon
            }
        }
        .onAppear {
            capture.showRecordings = { [openWindow] id in
                library.showingGuides = false
                library.selectedID = id
                openWindow(id: "recordings")
                NSApp.activate()
            }
            capture.showGuides = { [openWindow] id in
                library.showingGuides = true
                library.selectedID = id
                openWindow(id: "recordings")
                NSApp.activate()
            }
        }
    }
}

/// Canvas 2.2 (idle) and 2.3 (recording).
struct MenuContent: View {
    let library: Library
    let capture: CaptureController
    let permissions: Permissions
    let agent: AgentMonitor
    let onboardingDone: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let session = capture.session {
            Button("Stop Recording · \(formatDuration(session.elapsed))") { capture.stop() }
                .keyboardShortcut(KeyEquivalent(HotKey.key), modifiers: [.control, .option])
            Button("Discard Recording") { capture.discard() }
            Divider()
            // Spec 011: every active problem, highest first.
            ForEach(session.status.reasons, id: \.text) { Text($0.text) }
            Text("≈ \(TokenEstimator.format(session.tokens)) tokens to hand over · \(session.input.clicks.count) clicks")
        } else {
            idle
        }
    }

    @ViewBuilder private var idle: some View {
        agentRow
        Divider()
        if !onboardingDone {
            Button("Finish Setup…") { openWindow(id: "onboarding"); NSApp.activate() }
            Divider()
        }
        Button("Start Recording") { capture.start() }
            .keyboardShortcut(KeyEquivalent(HotKey.key), modifiers: [.control, .option])
            .disabled(!capture.isIdle)
        Text("Screen and microphone · clicks and cursor · no keystrokes")
        Divider()

        if !library.ready.isEmpty {
            Text("Recent")
            ForEach(library.ready.prefix(3)) { recording in
                Button("\(recording.manifest.title)  \(formatDuration(recording.manifest.durationSec))\(agent.menuMark(recording.id))") {
                    showRecordings(recording.id)
                }
            }
        }
        Button("Show All Recordings…") { showRecordings(nil) }
        Divider()
        if !library.guides.isEmpty {
            Text("Guides")
            ForEach(library.guides.prefix(3)) { GuideMenu(guide: $0, library: library) }
            Button("Show All Guides…") { showGuides(nil) }
            Divider()
        }
        permissionsMenu
        SettingsLink { Text("Settings…") }.keyboardShortcut(",")
        Button("Quit Recorder") { capture.quit() }.keyboardShortcut("q")
    }

    /// Design 010/01: is an agent connected, and what did it last read.
    @ViewBuilder private var agentRow: some View {
        let row = AgentMenuRow(agent: agent, library: library)
        Button {
            if row.state == .none { NSWorkspace.shared.open(AgentMonitor.connectHelp) } else { showRecordings(row.recordingID) }
        } label: {
            Label {
                Text(row.title)
                if let detail = row.detail { Text(detail) }
            } icon: { Image(nsImage: AgentDot.image(row.state)) }
        }
        if row.state == .none {
            Button("Connect Claude Code…") { NSWorkspace.shared.open(AgentMonitor.connectHelp) }
        }
    }

    /// Status of each permission, with a way to fix it. Refreshed every time the menu opens.
    private var permissionsMenu: some View {
        Menu("Permissions · \(permissions.grantedCount) of \(Permissions.Kind.allCases.count) allowed") {
            ForEach(Permissions.Kind.allCases) { kind in
                let granted = permissions.granted[kind] == true
                Menu {
                    Text(kind.reason)
                    Divider()
                    Button(granted ? "Open System Settings…" : "Allow…") { permissions.request(kind) }
                } label: {
                    Label("\(kind.title) — \(granted ? "Allowed" : "Not allowed")",
                          systemImage: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                }
            }
        }
        .onAppear { permissions.refresh() }
    }

    private func showRecordings(_ id: String?) {
        library.showingGuides = false
        library.selectedID = id
        openWindow(id: "recordings")
        NSApp.activate()
    }

    /// The Recordings window filtered to guides, with `id` selected.
    private func showGuides(_ id: String?) {
        library.showingGuides = true
        library.selectedID = id
        openWindow(id: "recordings")
        NSApp.activate()
    }
}

/// Design 018/15–16: a guide with its progress, and a submenu with its marks and hand-off prompts.
private struct GuideMenu: View {
    let guide: GuideItem
    let library: Library

    var body: some View {
        let state = guide.state
        Menu {
            Text(guide.title)
            Text("\(RecordingRow.date(guide.package.manifest.createdAt)) · \(guide.marks.count) marks · \(state == .done ? "all done" : state.text)")
            Divider()
            Text("Marks · click to tick done")
            ForEach(guide.marks, id: \.n) { mark in
                let done = guide.progress.isDone(mark.n)
                Button { set([mark.n], done: !done) } label: {
                    Label {
                        Text("\(mark.n) · \(Self.short(mark.desiredFix))")
                        Text(guide.status(of: mark.n))
                    } icon: { Image(nsImage: (done ? GuideState.done : .notStarted(of: 1)).menuImage) }
                }
            }
            Divider()
            Button { copy(guide.promptForLeft) } label: {
                Text("Copy prompt for what’s left")
                Text(guide.promptForLeft ?? "Nothing left to do")
            }
            .disabled(guide.promptForLeft == nil)
            Button { copy(guide.promptForAll) } label: {
                Text("Copy prompt for all marks")
                Text(guide.promptForAll)
            }
            Divider()
            Button("Open Guide…") { library.openGuide(guide.id) }
            Button("Mark Guide as Done") { set(guide.left, done: true) }
                .disabled(guide.left.isEmpty)
        } label: {
            Label {
                Text(guide.title)
                Text(state.text)
            } icon: { Image(nsImage: state.menuImage) }
        }
    }

    private func set(_ marks: [Int], done: Bool) {
        try? guide.set(marks, done: done)
        library.refreshGuides()
    }

    private func copy(_ text: String?) {
        guard let text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Keeps the menu narrow: a mark's fix, cut to 60 characters.
    static func short(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > 60 ? line.prefix(59) + "…" : line
    }
}

/// The first menu row's text (design 010/01).
@MainActor
struct AgentMenuRow {
    let state: AgentState
    let detail: String?
    /// The recording the row opens: the one being read, or the last one read.
    let recordingID: String?
    var title: String { state.title }

    init(agent: AgentMonitor, library: Library) {
        state = agent.state
        func manifest(_ id: String) -> Manifest? { library.recordings.first { $0.id == id }?.manifest }
        switch state {
        case .none:
            detail = "Recordings are saved. Claude Code sees them once the plugin is installed."
            recordingID = nil
        case let .reading(_, _, id):
            detail = manifest(id).map { "“\($0.title)” · \($0.counts.frames) key frames" }
            recordingID = id
        case .connected:
            // Reads of deleted recordings are ignored.
            let last = agent.snapshot.reads.last { manifest($0.id) != nil }
            detail = last.flatMap { read in
                manifest(read.id).map { "Last read “\($0.title)” · \(read.at.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))" }
            }
            recordingID = last?.id
        }
    }
}
