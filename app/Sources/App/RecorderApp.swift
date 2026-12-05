import SwiftUI

@main
struct RecorderApp: App {
    @State private var library = Library()
    @State private var permissions = Permissions()
    @AppStorage(Prefs.onboardingDone) private var onboardingDone = false

    var body: some Scene {
        MenuBarExtra("Recorder", systemImage: "record.circle") {
            MenuContent(library: library, onboardingDone: onboardingDone)
        }

        Window("Welcome to Recorder", id: "onboarding") {
            OnboardingView(permissions: permissions)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(onboardingDone ? .suppressed : .presented)

        Settings {
            SettingsView(permissions: permissions, library: library)
        }
    }
}

/// Canvas 2.2. The recording state (2.3) comes with capture in A2.
struct MenuContent: View {
    let library: Library
    let onboardingDone: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if !onboardingDone {
            Button("Finish Setup…") { openWindow(id: "onboarding"); NSApp.activate() }
            Divider()
        }
        Button("Start Recording") {}  // A2: opens the area picker
            .disabled(true)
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
