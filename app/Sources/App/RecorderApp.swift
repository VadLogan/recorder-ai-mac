import SwiftUI

@main
struct RecorderApp: App {
    @State private var library: Library
    @State private var capture: CaptureController
    @State private var installer: ModelInstaller
    @State private var permissions = Permissions()
    @State private var agent: AgentMonitor
    @AppStorage(Prefs.onboardingDone) private var onboardingDone = false

    init() {
        let library = Library()
        let installer = ModelInstaller()
        _library = State(initialValue: library)
        _agent = State(initialValue: AgentMonitor(dir: library.agentDir))
        _installer = State(initialValue: installer)
        _capture = State(initialValue: CaptureController(library: library, installer: installer))
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(library: library, capture: capture, permissions: permissions, agent: agent, onboardingDone: onboardingDone)
        } label: {
            // Canvas 2.3: red dot and timer while recording. Design 010/01: agent status dot on the icon.
            let symbol = capture.session == nil ? "record.circle" : "record.circle.fill"
            let icon = AgentDot.menuBarIcon(agent.state, symbol: symbol).map { Image(nsImage: $0) } ?? Image(systemName: symbol)
            if let session = capture.session {
                Label { Text(formatDuration(session.elapsed)) } icon: { icon }.labelStyle(.titleAndIcon)
            } else {
                icon
            }
        }

        Window("Welcome to Recorder", id: "onboarding") {
            OnboardingView(permissions: permissions, installer: installer)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(onboardingDone ? .suppressed : .presented)

        Window("Recordings", id: "recordings") {
            RecordingsView(library: library)
        }
        .defaultSize(width: 1100, height: 760)

        Settings {
            SettingsView(permissions: permissions, library: library, installer: installer)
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
            if let warning = session.level.warning { Text(warning) }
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
                Button("\(recording.manifest.title)  \(formatDuration(recording.manifest.durationSec))\(readMark(recording.id))") {
                    showRecordings(recording.id)
                }
            }
        }
        Button("Show All Recordings…") { showRecordings(nil) }
        Divider()
        permissionsMenu
        SettingsLink { Text("Settings…") }.keyboardShortcut(",")
        Button("Quit Recorder") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
    }

    /// Design 010/01: is an agent connected, and what did it last read.
    @ViewBuilder private var agentRow: some View {
        let state = agent.state
        let dot = Image(nsImage: AgentDot.image(state))
        switch state {
        case .none:
            Button { NSWorkspace.shared.open(AgentMonitor.connectHelp) } label: {
                Label {
                    Text(state.title)
                    Text("Recordings are saved. Claude Code sees them once the plugin is installed.")
                } icon: { dot }
            }
            Button("Connect Claude Code…") { NSWorkspace.shared.open(AgentMonitor.connectHelp) }
        case let .reading(_, _, id):
            let recording = library.recordings.first { $0.id == id }
            Button { showRecordings(id) } label: {
                Label {
                    Text(state.title)
                    if let m = recording?.manifest { Text("“\(m.title)” · \(m.counts.frames) key frames") }
                } icon: { dot }
            }
        case .connected:
            // Reads of deleted recordings are ignored.
            let last = agent.snapshot.reads.last { read in library.recordings.contains { $0.id == read.id } }
            Button { showRecordings(last?.id) } label: {
                Label {
                    Text(state.title)
                    if let last, let m = library.recordings.first(where: { $0.id == last.id })?.manifest {
                        Text("Last read “\(m.title)” · \(last.at.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))")
                    }
                } icon: { dot }
            }
        }
    }

    /// In the title, not a badge: NSMenu always shows the title, and the state reads as text.
    private func readMark(_ id: String) -> String {
        if agent.state.readingID == id { return "  ·  Reading…" }
        return agent.snapshot.lastRead(of: id) == nil ? "" : "  ·  ✓ Read"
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
        library.selectedID = id
        openWindow(id: "recordings")
        NSApp.activate()
    }
}
