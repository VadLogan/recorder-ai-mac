import SwiftUI

/// Design 046: a sidebar page: a heading and cards, at most 640 pt wide.
struct Page<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(title).font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
                content()
            }
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 32, leading: 40, bottom: 32, trailing: 40))
        }
    }
}

/// A rounded card with an optional heading.
struct PageCard<Content: View>: View {
    var title: String?
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            if let title { Text(title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader) }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
    }
}

struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 13)).lineSpacing(3).foregroundStyle(Palette.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Permissions: each one with its state and a button to fix it; refreshed while the page shows.
struct PermissionsPage: View {
    let permissions: Permissions

    var body: some View {
        Page(title: "Permissions") {
            Note("Recorder needs these to record. Refreshed each time this page opens.")
            PermissionRows(permissions: permissions, card: true)
            Note("Keystrokes are never recorded, so passwords and tokens you type stay out of the package.")
        }
    }
}

/// Agent: 010's state and what it last read (opens that item), the notification toggles, and how to connect.
struct AgentPage: View {
    let agent: AgentMonitor
    let library: Library
    let nav: MainNav
    let projects: ProjectStore
    /// The sidebar's items, for each project's count.
    let items: [SidebarItem]
    @AppStorage(Prefs.notifyAgentConnect) private var notifyConnect = true
    @AppStorage(Prefs.notifyAgentRead) private var notifyRead = true

    var body: some View {
        let state = agent.state
        let last = agent.snapshot.reads.max { $0.at < $1.at }
        let lastTitle = last.flatMap { read in
            library.recordings.first { $0.id == read.id }?.manifest.title ?? library.meetings.first { $0.id == read.id }?.manifest.title
        }
        Page(title: "Agent") {
            HStack(spacing: 14) {
                AgentDotView(state: state, size: 12)
                VStack(alignment: .leading, spacing: 3) {
                    Text(state.title).font(.system(size: 15, weight: .semibold))
                    Text(Self.detail(agent.snapshot.processes, lastTitle: lastTitle, at: last?.at))
                        .font(.system(size: 13)).foregroundStyle(Palette.tertiary)
                }
                Spacer()
                if let last, lastTitle != nil {
                    Button("Open it") { nav.destination = .item(last.id) }.buttonStyle(DarkButton())
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
            .accessibilityElement(children: .combine)
            ProjectsCard(projects: projects, nav: nav, items: items)
            PageCard(title: "Notifications") {
                Toggle("Notify when an agent connects", isOn: $notifyConnect)
                Toggle("Notify when an agent reads a recording", isOn: $notifyRead)
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 14))
            if state == .none {
                HStack(spacing: 12) {
                    Note("No agent? The Recorder plugin connects Claude Code.")
                    Button("Connect Claude Code…") { NSWorkspace.shared.open(AgentMonitor.connectHelp) }.buttonStyle(DarkButton())
                }
            }
        }
    }

    /// "3 sessions in 2 projects · last read “Weekly sync” at 10:52", or what to do when there is neither.
    static func detail(_ sessions: [AgentProcess], lastTitle: String?, at: Date?) -> String {
        var read: String?
        if let lastTitle, let at { read = "last read “\(lastTitle)” at \(at.formatted(date: .omitted, time: .shortened))" }
        if sessions.isEmpty {
            return read.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "Start Claude Code with the Recorder plugin to connect."
        }
        let n = Set(sessions.compactMap(\.project)).count
        return Self.sessions(sessions.count) + (n == 0 ? "" : " in \(n) \(n == 1 ? "project" : "projects")") + " · " + (read ?? "nothing read yet")
    }

    static func sessions(_ n: Int) -> String { "\(n) \(n == 1 ? "session" : "sessions")" }
}

/// Settings: Appearance, privacy (047), recording length, transcription, storage.
struct SettingsPage: View {
    let library: Library
    let installer: ModelInstaller
    @AppStorage(Prefs.appearance) private var appearance = AppearanceChoice.system.rawValue

    var body: some View {
        Page(title: "Settings") {
            PageCard(title: "Appearance") {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppearanceChoice.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 360, alignment: .leading)
                Note("System follows the Mac’s Light or Dark appearance and switches with it.")
            }
            PrivacyCard()
            PageCard(title: "Recording length") {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow { Text("Up to 5 min"); Text("No warning").foregroundStyle(Palette.tertiary) }
                    GridRow { Text("After 5 min"); Text("Timer turns yellow").foregroundStyle(Palette.yellow) }
                    GridRow { Text("After 10 min"); Text("Timer turns red").foregroundStyle(Palette.redText) }
                }
                .font(.system(size: 13))
            }
            PageCard(title: "Transcription") { ModelPicker(installer: installer) }
            PageCard(title: "Storage", spacing: 10) {
                Text(library.root.path(percentEncoded: false)).font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(Palette.text).textSelection(.enabled)
                let n = library.recordings.count + library.meetings.count
                Text("\(MainNav.items(n)) · \(library.totalBytes.formatted(.byteCount(style: .file)))").font(.system(size: 13))
                Note("Recordings stay on this Mac until you delete them. Nothing is uploaded and there is no account.")
                Button("Show in Finder") { NSWorkspace.shared.open(library.root) }.buttonStyle(DarkButton())
            }
        }
    }
}

/// About: 012's build info.
struct AboutPage: View {
    @State private var copied = false

    var body: some View {
        let info = BuildInfo.current
        Page(title: "About Recorder AI") {
            PageCard {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    ForEach(info.rows, id: \.0) { label, value in
                        GridRow {
                            Text(label).foregroundStyle(Palette.tertiary).frame(width: 260, alignment: .leading)
                            Text(value).font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                }
                .font(.system(size: 13))
            }
            Note("Records your screen, voice and clicks on this Mac and hands them to Claude Code. No LLM runs in the app.")
            Button(copied ? "Copied" : "Copy build info") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(info.text, forType: .string)
                copied = true
            }
            .buttonStyle(DarkButton())
        }
    }
}

/// Version, build type, branch and commit (written into Info.plist at build time when the build script provides
/// them, else "unknown"), and whether the worktree was dirty.
struct BuildInfo {
    let rows: [(String, String)]
    var text: String { rows.map { "\($0.0): \($0.1)" }.joined(separator: "\n") }

    static var current: BuildInfo { BuildInfo(info: Bundle.main.infoDictionary ?? [:]) }

    init(info: [String: Any]) {
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        #if DEBUG
        let type = "Debug"
        #else
        let type = "Release"
        #endif
        let branch = info["RecorderGitBranch"] as? String
        let commit = info["RecorderGitCommit"] as? String
        let dirty = info["RecorderGitDirty"] as? String
        rows = [
            ("Version", "\(version) (\(build))"),
            ("Build", type),
            ("Branch", branch.map { b in commit.map { "\(b) @ \($0)" } ?? b } ?? "unknown"),
            ("Worktree", dirty.map { $0 == "1" || $0.lowercased() == "yes" || $0 == "true" ? "dirty" : "clean" } ?? "unknown"),
        ]
    }
}
