import SwiftUI

@main
struct RecorderApp: App {
    @State private var library: Library
    @State private var capture: CaptureController
    @State private var installer: ModelInstaller
    @State private var permissions = Permissions()
    @AppStorage(Prefs.onboardingDone) private var onboardingDone = false

    init() {
        let library = Library()
        let installer = ModelInstaller()
        _library = State(initialValue: library)
        _installer = State(initialValue: installer)
        _capture = State(initialValue: CaptureController(library: library, installer: installer))
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(library: library, capture: capture, permissions: permissions, onboardingDone: onboardingDone)
        } label: {
            // Canvas 2.3: red dot and timer while recording.
            if let session = capture.session {
                Label(formatDuration(session.elapsed), systemImage: "record.circle.fill").labelStyle(.titleAndIcon)
            } else {
                Image(systemName: "record.circle")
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
                Button("\(recording.manifest.title)  \(formatDuration(recording.manifest.durationSec))") {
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
