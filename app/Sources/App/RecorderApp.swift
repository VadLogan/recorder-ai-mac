import SwiftUI

@main
struct RecorderApp: App {
    var body: some Scene {
        MenuBarExtra("Recorder", systemImage: "record.circle") {
            Button("Quit Recorder") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}
