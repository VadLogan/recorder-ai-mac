import SwiftUI

/// Canvas 1.1–1.4: welcome → permissions → transcription model → connect Claude Code.
struct OnboardingView: View {
    let permissions: Permissions
    let installer: ModelInstaller
    @State private var step = 0
    @AppStorage(Prefs.onboardingDone) private var onboardingDone = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(0..<4) { i in
                    Circle().fill(i == step ? Color.primary : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Step \(step + 1) of 4")
            .padding(.top, 12)

            Group {
                switch step {
                case 0: Welcome { step = 1 }
                case 1: PermissionsStep(permissions: permissions) { step = 2 }
                case 2: ModelStep(installer: installer) { step = 3 }
                default: PluginStep { onboardingDone = true; dismiss() }
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 20)
        }
        .frame(width: 580)
        .onAppear { NSApp.activate() }
    }
}

private struct Welcome: View {
    let next: () -> Void
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "record.circle")
                .font(.system(size: 40))
                .foregroundStyle(.white, .red)
                .frame(width: 72, height: 72)
                .background(.black, in: RoundedRectangle(cornerRadius: 18))
            Text("Show the bug. Say what to fix.").font(.title2.bold())
            Text("Recorder captures your screen, your voice and your clicks, then hands Claude Code a package it can work from: a timestamped transcript, key frames and click events.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 440)
            HStack(alignment: .top, spacing: 10) {
                Point(title: "Local", text: "Recording and transcription run on this Mac")
                Point(title: "No account", text: "No cloud, no sign-in, no servers")
                Point(title: "Open source", text: "The app, the MCP server and the skill")
            }
            Button("Get Started", action: next).buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        }
    }

    struct Point: View {
        let title: String, text: String
        var body: some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

private struct PermissionsStep: View {
    let permissions: Permissions
    let next: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Allow three permissions").font(.title3.bold())
            Text("macOS asks for each one separately. Recorder never records keystrokes.").foregroundStyle(.secondary)
            PermissionRows(permissions: permissions)
            HStack {
                Text("\(permissions.grantedCount) of 3 allowed").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Continue", action: next).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!permissions.allGranted)
            }
        }
    }
}

/// One row per permission with live status. Used by onboarding and, as a card (`card`), the main window's
/// Permissions page (046).
struct PermissionRows: View {
    let permissions: Permissions
    var card = false

    var body: some View {
        Group {
            if card {
                VStack(spacing: 0) {
                    ForEach(Array(Permissions.Kind.allCases.enumerated()), id: \.element) { i, kind in
                        cardRow(kind).overlay(alignment: .top) { if i > 0 { Palette.line.frame(height: 1) } }
                    }
                }
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
            } else {
                VStack(spacing: 8) { ForEach(Permissions.Kind.allCases) { row($0) } }
            }
        }
        .task {
            while !Task.isCancelled {
                permissions.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func row(_ kind: Permissions.Kind) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title).fontWeight(.semibold)
                Text(kind.reason).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if permissions.granted[kind] == true {
                Label("Allowed", systemImage: "checkmark").fontWeight(.semibold).foregroundStyle(.green)
            } else {
                Button("Open System Settings") { permissions.request(kind) }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    /// Design 046 Permissions: title and reason, then a green "Allowed", or "Not allowed" and the button.
    private func cardRow(_ kind: Permissions.Kind) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.title).font(.system(size: 14, weight: .medium))
                Text(kind.reason).font(.system(size: 12)).foregroundStyle(Palette.tertiary)
            }
            Spacer()
            if permissions.granted[kind] == true {
                Label("Allowed", systemImage: "checkmark").font(.system(size: 13)).foregroundStyle(Palette.green)
            } else {
                Text("Not allowed").font(.system(size: 13)).foregroundStyle(Palette.yellow)
                Button("Open System Settings") { permissions.request(kind) }.buttonStyle(DarkButton())
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }
}

private struct ModelStep: View {
    let installer: ModelInstaller
    let next: () -> Void
    @AppStorage(Prefs.model) private var model = ModelCatalog.baseEn

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pick a transcription model").font(.title3.bold())
            Text("Your voice is transcribed on this Mac. English is the default; pick a multilingual model to explain in your own language.")
                .foregroundStyle(.secondary)
            ModelPicker(installer: installer)
            HStack {
                Text("Models download once and run offline.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                // No automatic download: switching between models shouldn't start a 1.6 GB transfer.
                if installer.installed.contains(model) {
                    Button("Continue", action: next).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                } else {
                    Button("Download") { installer.install(model) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(installer.progress[model] != nil)
                }
            }
        }
    }
}

/// Language picker plus one radio row per model. Changing the language selects the recommended model;
/// English-only models are disabled for other languages. Used by onboarding and Settings › Transcription.
struct ModelPicker: View {
    let installer: ModelInstaller
    @AppStorage(Prefs.language) private var language = "en"
    @AppStorage(Prefs.model) private var model = ModelCatalog.baseEn

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("I'll speak in", selection: $language) {
                ForEach(ModelCatalog.languages, id: \.code) { Text($0.name).tag($0.code) }
            }
            .onChange(of: language) { _, code in model = ModelCatalog.recommended(forLanguage: code) }

            ForEach(ModelCatalog.all) { m in
                let supported = ModelCatalog.supports(m.id, language: language)
                Button { model = m.id } label: {
                    HStack(spacing: 12) {
                        Image(systemName: model == m.id ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(model == m.id ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.name).fontWeight(.semibold) + Text(" · \(m.size)").foregroundStyle(.secondary)
                            Text(m.languages).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            if m.id == ModelCatalog.recommended(forLanguage: language) {
                                Text("Recommended").font(.caption.bold()).foregroundStyle(.green)
                            }
                            if let p = installer.progress[m.id] {
                                ProgressView(value: p).frame(width: 90)
                                    .accessibilityLabel("Downloading \(m.name)")
                            } else if installer.installed.contains(m.id) {
                                Text("Installed").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Button("Install") { installer.install(m.id) }.controlSize(.small)
                            }
                            if let error = installer.errors[m.id] {
                                Text(error).font(.caption2).foregroundStyle(.red).lineLimit(2).frame(maxWidth: 160, alignment: .trailing)
                            }
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .contentShape(Rectangle())
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(model == m.id ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: model == m.id ? 2 : 1))
                }
                .buttonStyle(.plain)
                .disabled(!supported)
                .accessibilityAddTraits(model == m.id ? .isSelected : [])
            }
        }
    }
}

private struct PluginStep: View {
    let done: () -> Void
    static let commands = """
    /plugin marketplace add VadLogan/recorder-ai
    /plugin install recorder@recorder-ai
    """

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect Claude Code").font(.title3.bold())
            Text("Add the marketplace and install the plugin once. It holds the MCP server and the skill; Claude Code starts the server itself when it needs it.")
                .foregroundStyle(.secondary)
            HStack(alignment: .top) {
                Text(Self.commands).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.commands, forType: .string)
                }
            }
            .padding(14)
            .foregroundStyle(.white)
            .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 10))

            Text("Then, after a recording").fontWeight(.semibold)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow { Text("/recorder:last").monospaced(); Text("hands over the latest recording").foregroundStyle(.secondary) }
                GridRow { Text("/recorder:list").monospaced(); Text("lists every recording so you can pick one").foregroundStyle(.secondary) }
            }
            Text("Claude asks when something in the recording is unclear. In lazy mode it decides on its own and lists its assumptions in the final report. It checks its work with unit tests; if the project has none, it stops and recommends how to set them up.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Done", action: done).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
    }
}
