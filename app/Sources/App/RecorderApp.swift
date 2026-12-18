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
                library.select(id, meetings: library.meetings.contains { $0.id == id })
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
            // 037: a meeting's rows say Meeting.
            let noun = session.meeting == nil ? "Recording" : "Meeting"
            Button("Stop \(noun) · \(formatDuration(session.elapsed))") { capture.stop() }
                .keyboardShortcut(KeyEquivalent(HotKey.key), modifiers: [.control, .option])
            Button("Discard \(noun)") { capture.discard() }
            Divider()
            // Spec 011: every active problem, highest first.
            ForEach(session.status.reasons, id: \.text) { Text($0.text) }
            if session.meeting != nil {
                Text("≈ \(TokenEstimator.format(session.tokens)) tokens to hand over")
            } else {
                Text("≈ \(TokenEstimator.format(session.tokens)) tokens to hand over · \(session.input.clicks.count) clicks")
            }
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
                if recording.hasMarks {
                    MarksMenu(recording: recording, library: library, open: { showRecordings(recording.id) })
                } else {
                    Button("\(recording.manifest.title)  \(formatDuration(recording.manifest.durationSec))\(agent.menuMark(recording.id))") {
                        showRecordings(recording.id)
                    }
                }
            }
        }
        Button("Show All Recordings…") { showRecordings(nil) }
        Divider()
        // 039: hidden until there is a ready meeting.
        let meetings = library.menuMeetings
        if !meetings.isEmpty {
            Text("Meetings")
            ForEach(meetings) { meeting in
                MeetingMenu(meeting: meeting, mark: agent.menuMark(meeting.id), open: { showRecordings(meeting.id, meetings: true) })
            }
            Button("Show All Meetings…") { showRecordings(nil, meetings: true) }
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

    private func showRecordings(_ id: String?, meetings: Bool = false) {
        library.select(id, meetings: meetings)
        openWindow(id: "recordings")
        NSApp.activate()
    }
}

/// Design 034/5 (from 018): a recording with marks, its progress, and a submenu with its marks and prompts.
private struct MarksMenu: View {
    let recording: Recording
    let library: Library
    let open: () -> Void

    var body: some View {
        let state = recording.markState
        let m = recording.manifest
        Menu {
            Text(m.title)
            Text("\(RecordingRow.date(m.createdAt)) · \(recording.marks.count) marks · \(state == .done ? "all done" : state.text)")
            Divider()
            // A checkmark item per mark (menuitemcheckbox): clicking ticks or unticks it.
            ForEach(recording.marks, id: \.n) { mark in
                Toggle(isOn: Binding(get: { recording.progress.isDone(mark.n) }, set: { set([mark.n], done: $0) })) {
                    Text("Mark \(mark.n) · \(Self.short(mark.fix))")
                    Text(recording.status(of: mark.n))
                }
            }
            Divider()
            Button { copy(recording.promptForLeft) } label: {
                Text("Copy Prompt for What’s Left")
                Text(recording.promptForLeft ?? "Nothing left to do")
            }
            .disabled(recording.promptForLeft == nil)
            Button { copy(recording.promptForAll) } label: {
                Text("Copy Prompt for All Marks")
                Text(recording.promptForAll)
            }
            Divider()
            Button("Open Recording…", action: open)
        } label: {
            // A submenu's label shows one text and an SF Symbol only (an NSImage icon isn't drawn there).
            Label("\(m.title)  \(state.text)", systemImage: state.symbol).labelStyle(.titleAndIcon)
        }
    }

    private func set(_ marks: [Int], done: Bool) {
        try? recording.set(marks, done: done)
        library.refreshProgress()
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

/// Design 039/01: a meeting's row (waveform, title, length, Read) and its submenu.
private struct MeetingMenu: View {
    let meeting: MeetingEntry
    let mark: String
    let open: () -> Void

    var body: some View {
        Menu {
            Text(meeting.manifest.title)
            Text(meeting.manifest.menuMeta)
            Divider()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(meeting.prompt, forType: .string)
            } label: {
                Text("Copy prompt")
                Text(meeting.prompt)
            }
            Button("Open Meeting…", action: open)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([meeting.url]) }
        } label: {
            Label(meeting.menuTitle(mark: mark), systemImage: "waveform").labelStyle(.titleAndIcon)
        }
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
