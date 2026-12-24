import SwiftUI

/// What the hand-off card hands over of a recording with marks (021).
enum HandOffScope: Hashable {
    case mark(Int), left([Int]), all(Int)

    var title: String {
        switch self {
        case let .mark(n): "Mark \(n)"
        case let .left(marks): "What’s left · \(marks.count)"
        case let .all(n): "All \(n)"
        }
    }

    /// The mark numbers in the command; none for all of them.
    var marks: [Int] {
        switch self {
        case let .mark(n): [n]
        case let .left(marks): marks
        case .all: []
        }
    }

    /// The control's segments: the selected mark, what's left when some but not all are done, and all. None without marks.
    static func options(selected: Int?, left: [Int], of total: Int) -> [HandOffScope] {
        guard total > 0 else { return [] }
        return (selected.map { [.mark($0)] } ?? []) + (left.isEmpty || left.count == total ? [] : [.left(left)]) + [.all(total)]
    }

    enum Kind { case mark, left, all }
    var kind: Kind {
        switch self { case .mark: .mark; case .left: .left; case .all: .all }
    }

    /// The user's pick while it is offered, else what's left, else all.
    static func current(_ options: [HandOffScope], picked: Kind?) -> HandOffScope? {
        options.first { $0.kind == picked } ?? options.first { $0.kind == .left } ?? options.last
    }
}

/// Design 021/01 and 06: "Hand it to Claude Code": what to hand over, the project it is about, and the command to paste,
/// which always names the item so that a newer one can't take its place.
struct HandOffCard: View {
    let job: ProcessingJob
    let projects: ProjectStore
    let runs: AgentRuns
    var marks: MarksModel?
    /// 047: being secured, so Claude can't open it.
    var isPaused = false
    @State private var picked: HandOffScope.Kind?
    /// The chosen folder that isn't a project, until another one is chosen.
    @State var folder: ProjectFolder?

    private var isReady: Bool { job.isReady && !isPaused }

    /// `/recorder:last <id>`, `/recorder:last <id> 2 3` or `/recorder:meeting <id>`.
    static func command(_ job: ProcessingJob, _ scope: HandOffScope? = nil) -> String {
        job.isMeeting ? MeetingEntry.prompt(job.itemID) : Recording.prompt(job.itemID, marks: scope?.marks ?? [])
    }

    /// Under the command: what Start does, or how to use a session that is open.
    static func hint(project: String?, sessions n: Int, mode: RunMode = .manual) -> String {
        guard let project else { return "Pick a project to start Claude Code, or paste the command into it yourself." }
        switch n {
        case 0: return "Claude Code runs here, in \(project). \(mode.hint)"
        case 1: return "1 session is open in \(project). To use it, copy the command."
        default: return "\(n) sessions are open in \(project). To use one of them, copy the command."
        }
    }

    /// The line under the title; none for a ready recording.
    static func note(_ job: ProcessingJob, isPaused: Bool) -> String? {
        if isPaused { return "Paused: Claude can’t open this \(job.isMeeting ? "meeting" : "recording") until you finish or cancel." }
        if job.isReady { return job.isMeeting ? "The agent splits the meeting into bugs, features and goals, with an owner for each." : nil }
        return job.error != nil ? "Processing failed, so there is nothing to hand over. Delete it and record again."
                                : "Available when the package is ready."
    }

    var body: some View {
        let project = projects.suggested(for: job.itemID)
        let all = marks?.marks.map(\.n) ?? []
        let options = HandOffScope.options(selected: marks?.selectedItem?.n, left: all.filter { marks?.isDone($0) == false }, of: all.count)
        let scope = HandOffScope.current(options, picked: picked)
        VStack(alignment: .leading, spacing: 12) {
            Text(job.isMeeting ? "Triage it in Claude Code" : "Hand it to Claude Code").font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let note = Self.note(job, isPaused: isPaused) { small(note, Palette.secondary) }
            if !options.isEmpty { scopes(options, scope) }
            let command = Self.command(job, scope), isLive = runs.isLive(job.itemID)
            if let folder {
                FolderWarning(folder: folder, anyway: isReady ? "Start Anyway" : "Use Anyway", choose: choose) { path in
                    use(path)
                    if isReady { start(path, command) }
                }
            } else if projects.available.isEmpty {
                small("Pick the folder this \(job.isMeeting ? "meeting" : "recording") is about and Claude Code starts there. Folders you use Claude Code in show up here by themselves.", Palette.secondary)
                Button(action: choose) { Label("Choose Folder…", systemImage: "folder") }.buttonStyle(PrimaryButton())
            } else {
                popup(project)
                if let project {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Mode").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.secondary)
                        ModeMenu(mode: projects.mode(of: project.path)) { projects.setMode($0, of: project.path) }
                    }
                }
                if let question = runs.questions[job.itemID] {
                    RunQuestionCard(question: question, runs: runs)
                } else {
                    Button("Start Claude Code") { if let project { start(project.path, command) } }
                        .buttonStyle(PrimaryButton())
                        .disabled(!isReady || project == nil || isLive)
                }
            }
            PromptRow(prompt: command, id: job.itemID, enabled: isReady)
            if case .unsure = folder {
                small("Your home folder and system folders can’t be used at all.", Palette.tertiary)
            } else if isLive {
                small("Claude is working on this \(job.isMeeting ? "meeting" : "recording") now.", Palette.tertiary)
            } else if !projects.available.isEmpty, !isPaused {
                small(Self.hint(project: project?.name, sessions: project.map { projects.sessions(in: $0.path) } ?? 0,
                                mode: project.map { projects.mode(of: $0.path) } ?? .manual), Palette.tertiary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isReady ? Palette.green : Palette.line))
    }

    private func small(_ text: String, _ color: Color) -> some View {
        Text(text).font(.system(size: 12)).lineSpacing(3).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    private func scopes(_ options: [HandOffScope], _ current: HandOffScope?) -> some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.kind) { option in
                let on = option == current
                Button { picked = option.kind } label: {
                    Text(option.title).font(.system(size: 12, weight: on ? .semibold : .medium)).fixedSize()
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background(on ? Palette.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Palette.control, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What to hand over")
    }

    private func popup(_ project: Project?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Project").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.secondary)
            Menu {
                ForEach(projects.available) { p in
                    let n = projects.sessions(in: p.path)
                    Toggle(isOn: Binding(get: { p == project }, set: { _ in projects.link(job.itemID, to: p.path) })) {
                        Text(p.name)
                        Text(p.shortPath)
                    }
                    .badge(n == 0 ? nil : Text("\(n) open"))
                }
                Divider()
                Toggle("No project", isOn: Binding(get: { project == nil }, set: { _ in projects.link(job.itemID, to: nil) }))
                Button("Choose Folder…", action: choose)
            } label: {
                PopupLabel(title: project?.name ?? "No project", size: 13, height: 36)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("Project: \(project?.name ?? "No project")")
        }
    }

    /// Start is a manual link too.
    private func start(_ path: String, _ command: String) {
        projects.link(job.itemID, to: path)
        runs.start(job.itemID, in: path, command: command)
    }

    private func choose() {
        folder = nil
        guard let url = projects.pickFolder() else { return }
        let check = ProjectFolder.check(url.path)
        if case let .project(path) = check { use(path) } else { folder = check }
    }

    private func use(_ path: String) {
        projects.add(path)
        projects.link(job.itemID, to: path)
        folder = nil
    }
}

/// Design 021: a card's one main action.
struct PrimaryButton: ButtonStyle {
    var height: CGFloat = 38
    var fill = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.titleBar)
            .padding(.horizontal, 16).frame(maxWidth: fill ? .infinity : nil).frame(height: height)
            .background(Palette.cream, in: RoundedRectangle(cornerRadius: 8))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}

/// Design 021: a popup button's face: an icon, the choice and a chevron.
struct PopupLabel: View {
    let title: String
    let size: CGFloat
    let height: CGFloat
    var icon: String? = "folder"
    var color = Palette.cream

    var body: some View {
        HStack(spacing: 9) {
            if let icon { Image(systemName: icon).font(.system(size: size, weight: .medium)).foregroundStyle(Palette.secondary) }
            Text(title).font(.system(size: size, weight: .medium)).foregroundStyle(color).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Image(systemName: "chevron.down").font(.system(size: size - 3, weight: .bold)).foregroundStyle(Palette.secondary)
        }
        .padding(.horizontal, 12).frame(height: height)
        .background(Palette.control, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.controlBorder))
        .contentShape(Rectangle())
    }
}

/// Design 021/06: the chosen folder doesn't look like a project (`anyway` is the way past), or can't be one.
struct FolderWarning: View {
    let folder: ProjectFolder
    let anyway: String
    let choose: () -> Void
    let use: (String) -> Void

    static func texts(_ folder: ProjectFolder) -> (title: String, detail: String) {
        switch folder {
        case let .project(path), let .unsure(path):
            ("“\(Project.defaultName(path))” doesn’t look like a project",
             "It has no git repository, CLAUDE.md or .claude folder, so Claude Code would start without your code.")
        case let .refused(path):
            ("“\(Project.defaultName(path))” can’t be used", "Your home folder and system folders can’t be used at all.")
        }
    }

    var body: some View {
        let (title, detail) = Self.texts(folder)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.yellow)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(detail).font(.system(size: 12)).lineSpacing(3).foregroundStyle(Palette.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                Button("Choose Another…", action: choose)
                if case let .unsure(path) = folder { Button(anyway) { use(path) } }
            }
            .buttonStyle(DarkButton(fill: true, padding: 8))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.warning, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.yellow))
        .onAppear { AccessibilityNotification.Announcement(title).post() }
    }
}
