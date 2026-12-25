import SwiftUI

@main
struct RecorderApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var library: Library
    @State private var capture: CaptureController
    @State private var installer: ModelInstaller
    @State private var permissions: Permissions
    @State private var agent: AgentMonitor
    @AppStorage(Prefs.onboardingDone) private var onboardingDone = false

    init() {
        SecureFolder.recover(in: Library.defaultRoot) // 047: before the first look at the folder
        let library = Library()
        let installer = ModelInstaller()
        _library = State(initialValue: library)
        let agent = AgentMonitor(dir: library.agentDir)
        let permissions = Permissions()
        _permissions = State(initialValue: permissions)
        let capture = CaptureController(library: library, installer: installer, agent: agent, permissions: permissions)
        _capture = State(initialValue: capture)
        AppDelegate.capture = capture
        let notifier = capture.notifier
        agent.onConnect = { notifier.connected($0) }
        agent.onRead = { read in
            // Reads of recordings that no longer exist are ignored.
            if let m = library.recordings.first(where: { $0.id == read.id })?.manifest { notifier.read(read, title: m.title) }
        }
        _agent = State(initialValue: agent)
        _installer = State(initialValue: installer)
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
    }
}

/// 021: quitting ends what Claude does in Recorder, so it asks first.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var capture: CaptureController?

    func applicationDidFinishLaunching(_ notification: Notification) { Self.capture?.notifier.listen() }

    static func question(_ titles: [String]) -> String {
        titles.count == 1 ? "Claude is still working on “\(titles[0])”" : "Claude is still working on \(titles.count) items"
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let runs = Self.capture?.runs, runs.hasProcess else { return .terminateNow }
        let live = runs.live
        if !live.isEmpty {
            let alert = NSAlert()
            alert.messageText = Self.question(live.map { runs.title($0.item) })
            alert.informativeText = "Quitting stops it. You can continue the run next time."
            alert.addButton(withTitle: "Keep Working")
            alert.addButton(withTitle: "Quit and Stop")
            sender.activate()
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        Task {
            await runs.stopAll()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// Design 011/03: the bot with the recording status in its eyes, and the timer. Design 010/01: agent dot.
private struct MenuBarLabel: View {
    let library: Library
    let capture: CaptureController
    let agent: AgentMonitor

    var body: some View {
        let icon = Image(nsImage: Bot.menuBarIcon(capture.session?.status, agent: agent.state))
        Group {
            if let session = capture.session {
                Label { Text(formatDuration(session.elapsed)) } icon: { icon }.labelStyle(.titleAndIcon)
            } else {
                icon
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

    private var idle: some View {
        ForEach(Array(MenuModel.rows(library: library, agent: agent, onboardingDone: onboardingDone).enumerated()), id: \.offset) { _, row in
            self.row(row)
        }
        .onAppear { permissions.refresh() }
    }

    @ViewBuilder private func row(_ row: MenuModel.Row) -> some View {
        switch row {
        case .agent: agentRow
        case .connect: Button("Connect Claude Code…") { NSWorkspace.shared.open(AgentMonitor.connectHelp) }
        case .finishSetup: Button("Finish Setup…") { openWindow(id: "onboarding"); NSApp.activate() }
        case .startRecording:
            Button("Start Recording") { capture.start() }
                .keyboardShortcut(KeyEquivalent(HotKey.key), modifiers: [.control, .option])
                .disabled(!capture.isIdle)
        case .caption: Text("Screen and microphone · clicks and cursor · no keystrokes")
        case .recentHeader: Text("Recent")
        case let .recent(item):
            Button { capture.showMain(item.destination) } label: {
                Label(item.text, systemImage: item.symbol).labelStyle(.titleAndIcon)
            }
        case .page(.openRecorder): Button("Open Recorder…") { capture.showMain(.list) }
        case .page(.permissions):
            Button { capture.showMain(.permissions) } label: {
                if permissions.allGranted {
                    Text(MenuModel.permissionsText(permissions))
                } else {
                    Label(MenuModel.permissionsText(permissions), systemImage: "exclamationmark.triangle.fill").labelStyle(.titleAndIcon)
                }
            }
        case .page(.settings): Button("Settings…") { capture.showMain(.settings) }.keyboardShortcut(",")
        case .quit: Button("Quit Recorder") { capture.quit() }.keyboardShortcut("q")
        case .divider: Divider()
        }
    }

    /// Design 010/01: is an agent connected, and what did it last read.
    @ViewBuilder private var agentRow: some View {
        let row = AgentMenuRow(agent: agent, library: library)
        Button {
            // 010: the item it reads or last read; with none, the Agent page.
            if row.state == .none { NSWorkspace.shared.open(AgentMonitor.connectHelp) } else { capture.showMain(row.recordingID.map { .item($0) } ?? .agent) }
        } label: {
            Label {
                Text(row.title)
                if let detail = row.detail { Text(detail) }
            } icon: { Image(nsImage: AgentDot.image(row.state)) }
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
