import SwiftUI

/// Canvas 6.1–6.3.
struct SettingsView: View {
    let permissions: Permissions
    let library: Library
    let installer: ModelInstaller
    let agent: AgentMonitor

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { General(permissions: permissions, library: library, agent: agent) }
            Tab("Transcription", systemImage: "waveform") { ScrollView { ModelPicker(installer: installer).padding(20) } }
            Tab("Storage", systemImage: "internaldrive") { Storage(library: library) }
        }
        .frame(width: 560, height: 480)
        .onAppear { NSApp.activate() }
    }
}

private struct General: View {
    let permissions: Permissions
    let library: Library
    let agent: AgentMonitor
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Permissions").font(.headline)
            PermissionRows(permissions: permissions)
            AgentSettings(agent: agent, library: library)
            Text("Recording length").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow { Text("Up to 5 min"); Text("No warning").foregroundStyle(.secondary) }
                GridRow { Text("After 5 min"); Text("Timer turns yellow").foregroundStyle(.secondary) }
                GridRow { Text("After 10 min"); Text("Timer turns red").foregroundStyle(.secondary) }
            }
            Text("Keystrokes are never recorded, so passwords and tokens you type stay out of the package.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(20)
    }
}

private struct Storage: View {
    let library: Library
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Location").font(.headline)
            Text(library.root.path(percentEncoded: false)).monospaced().textSelection(.enabled)
            Text("One folder per recording. The Claude Code plugin reads finished packages from here.")
                .font(.caption).foregroundStyle(.secondary)
            Text("\(library.recordings.count) recordings · \(library.totalBytes.formatted(.byteCount(style: .file)))")
            Text("Recordings stay on this Mac until you delete them. Nothing is uploaded and there is no account.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Show in Finder") { NSWorkspace.shared.open(library.root) }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }
}
