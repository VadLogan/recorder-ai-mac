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
            MenuContent(library: library, capture: capture, onboardingDone: onboardingDone)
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

        Settings {
            SettingsView(permissions: permissions, library: library, installer: installer)
        }
    }
}

/// Canvas 2.2 (idle) and 2.3 (recording).
struct MenuContent: View {
    let library: Library
    let capture: CaptureController
    let onboardingDone: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let session = capture.session {
            Button("Stop Recording · \(formatDuration(session.elapsed))") { capture.stop() }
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
            .disabled(!capture.isIdle)
        Text("Screen and microphone · clicks and cursor · no keystrokes")
        Divider()

        if !library.recordings.isEmpty {
            Text("Recent")
            ForEach(library.recordings.prefix(3)) { recording in
                // ponytail: reveals the package in Finder until the Recordings window lands in A4.
                Button("\(recording.manifest.title)  \(formatDuration(recording.manifest.durationSec))") {
                    NSWorkspace.shared.activateFileViewerSelecting([recording.url])
                }
            }
        }
        Button("Show All Recordings…") { NSWorkspace.shared.open(library.root) }
        Divider()
        SettingsLink { Text("Settings…") }.keyboardShortcut(",")
        Button("Quit Recorder") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
    }
}
