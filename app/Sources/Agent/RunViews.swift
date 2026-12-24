import SwiftUI

/// Design 021/02–05: an item while its run is open: the title and the switch, Claude's work, and the run's cards on the right.
struct RunPage: View {
    let run: AgentRun
    let runs: AgentRuns
    let title: String
    let player: PlayerModel
    let marks: MarksModel?
    /// 047: being secured, so Claude can't go on.
    let isPaused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 16) {
                Text(title).font(.system(size: 20, weight: .bold)).lineLimit(1).truncationMode(.tail)
                    .accessibilityAddTraits(.isHeader)
                RunSwitch(run: run, runs: runs)
                if let question = runs.questions[run.item] {
                    RunQuestionCard(question: question, runs: runs)
                }
                if run.record.view == .claude {
                    ClaudePane(run: run, runs: runs, marks: marks, isPaused: isPaused)
                } else if let problem = run.problem {
                    RunProblemCard(problem: problem, run: run, runs: runs).disabled(isPaused)
                    Spacer(minLength: 0)
                } else {
                    TerminalPane(run: run, runs: runs, player: player, marks: marks, isPaused: isPaused)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    RunCard(run: run, runs: runs, isPaused: isPaused)
                    if let marks { RunMarksCard(model: marks, run: run) }
                    if let files = run.files, !files.isEmpty { ChangedFilesCard(files: files, run: run) }
                }
            }
            .scrollIndicators(.never)
            .frame(width: 320)
        }
        .padding(24)
        .background(Palette.window)
        .task(id: run.record.view) { if run.record.view == .claude { await runs.transcript(of: run) } }
        .task(id: run.state) {
            await runs.refreshFiles(run)
            while run.state.isLive, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await runs.refreshFiles(run)
            }
        }
    }
}

/// Recording / Claude / Terminal, with the run's state on the view it runs in.
struct RunSwitch: View {
    let run: AgentRun
    let runs: AgentRuns

    var body: some View {
        HStack(spacing: 0) {
            tab("Recording", isOn: !run.isOpen) { run.isOpen = false }
            ForEach([RunView.claude, .terminal], id: \.self) { view in
                tab(view.title, isOn: run.isOpen && run.record.view == view, state: run.record.view == view ? run.state : nil) { runs.show(run.item, in: view) }
            }
        }
        .padding(2)
        .background(Palette.control, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("View")
    }

    private func tab(_ title: String, isOn: Bool, state: RunState? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if let state { Text(state.title).font(.system(size: 12, weight: .medium)).foregroundStyle(state.color) }
            }
            .padding(.horizontal, 14).frame(height: 28)
            .background(isOn ? Palette.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(state?.title ?? "")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: Cards that ask or tell

/// A request's look: Claude or Recorder waits for the user. VoiceOver's focus moves to it, and no button in it is Return's.
struct RequestCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @AccessibilityFocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: "questionmark.circle").font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.yellow)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($isFocused)
            }
            content
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.yellow))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .onAppear { isFocused = true }
    }
}

/// Design 04: Recorder's own questions, before anything starts.
struct RunQuestionCard: View {
    let question: RunQuestion
    let runs: AgentRuns

    var body: some View {
        let (item, title, text, yes) = parts
        RequestCard(title: title) {
            Text(text).font(.system(size: 13)).lineSpacing(3).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(yes) { runs.answer(item, yes: true) }.buttonStyle(PrimaryButton(height: 34, fill: false))
                Button("Cancel") { runs.answer(item, yes: false) }.buttonStyle(DarkButton(clear: true))
            }
        }
    }

    private var parts: (item: String, title: String, text: String, yes: String) {
        switch question {
        case let .trust(launch):
            let path = (launch.project as NSString).abbreviatingWithTildeInPath
            return (launch.item, "Let Claude Code work in \(runs.projectName(launch.project))?",
                    "It can read this folder, and the project’s own Claude settings and tools will run. Only continue if you trust what’s in \(path).",
                    "Trust and Start")
        case let .busy(launch, other):
            return (launch.item, "Claude is already working in \(runs.projectName(launch.project))",
                    "It is on “\(other)”. Two at once can change the same files.", "Start Anyway")
        case let .switching(item, view):
            return (item, "Switch to \(view.title) while Claude works?",
                    "Claude stops for a moment and goes on in the other view, in the same session. A step it was in the middle of may be repeated, and an open request is asked again.",
                    "Switch")
        }
    }
}

/// An alert's look: a triangle, what is wrong and what to do.
struct AlertCard<Buttons: View>: View {
    let title: String
    let text: String
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.yellow)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Text(text).font(.system(size: 13)).lineSpacing(3).foregroundStyle(Palette.secondary).textSelection(.enabled)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) { buttons }.buttonStyle(DarkButton())
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.warning, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.yellow))
        .onAppear { AccessibilityNotification.Announcement(title).post() }
    }
}

struct RunProblemCard: View {
    let problem: RunProblem
    let run: AgentRun
    let runs: AgentRuns

    var body: some View {
        let (title, text) = Self.texts(problem, project: run.record.project)
        AlertCard(title: title, text: text) {
            switch problem {
            case .notInstalled:
                Button("How to Install") { NSWorkspace.shared.open(AgentLauncher.installHelp) }
                Button("Try Again") { runs.resume(run.item) }
            case .folderGone, .openElsewhere, .refused: Button("Try Again") { runs.resume(run.item) }
            case .signedOut:
                Button("Sign In in Terminal") { runs.resume(run.item, in: .terminal) }
                Button("Try Again") { runs.resume(run.item) }
            case .usageLimit: Button("Continue") { runs.resume(run.item) }
            case .crashed, .failed, .unreadable:
                Button("Continue") { runs.resume(run.item) }
                Button("Open in Terminal") { runs.resume(run.item, in: .terminal) }
            }
        }
    }

    static func texts(_ problem: RunProblem, project: String, now: Date = .now) -> (title: String, text: String) {
        switch problem {
        case .notInstalled: ("Claude Code isn’t installed", "Recorder runs the Claude Code on this Mac and couldn’t find it.")
        case .folderGone: ("Folder not found", "\((project as NSString).abbreviatingWithTildeInPath) was moved or deleted.")
        case .openElsewhere: ("This session is open in Terminal", "Only one Claude Code can run it at a time. Close it there, then try again here.")
        case .signedOut: ("You’re signed out of Claude Code", "Sign in once in Terminal, then try again here.")
        case let .usageLimit(resets):
            ("Usage limit reached", (resets.map { "Your plan’s limit resets \(when($0, now)). " } ?? "") + "Continue picks up where Claude stopped.")
        case let .refused(mode):
            ("Claude Code can’t use \(mode.title) here", "It went for a mode that may do more, so Recorder ended it. Pick another mode below, or try again.")
        case .crashed: ("Claude Code stopped unexpectedly", "What it changed is still in your project. Continue picks up where it stopped.")
        case let .failed(text): ("Claude stopped with an error", text.isEmpty ? "What it changed is still in your project." : text)
        case .unreadable: ("Recorder can’t follow this run", "Claude Code sent something Recorder doesn’t know, maybe after an update. The Terminal view shows its own screen.")
        }
    }

    /// "at 17:00", with the day when that isn't today.
    private static func when(_ date: Date, _ now: Date) -> String {
        let time = "at " + date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDate(date, inSameDayAs: now) ? time : "on " + date.formatted(.dateTime.weekday(.wide)) + " " + time
    }
}

// MARK: Right column

private extension View {
    func runCard(_ label: String, vertical: CGFloat = 14) -> some View {
        padding(.horizontal, 16).padding(.vertical, vertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
    }
}

/// State, elapsed time, project, and what can be done with the run now.
struct RunCard: View {
    let run: AgentRun
    let runs: AgentRuns
    let isPaused: Bool

    var body: some View {
        let record = run.record
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Claude Code").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                TimelineView(.periodic(from: record.startedAt, by: 1)) { context in
                    Text(formatDuration(record.elapsed(max(context.date, record.startedAt))))
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.tertiary)
                }
            }
            HStack(spacing: 9) {
                Circle().fill(record.moved ? Palette.secondary : record.state.color).frame(width: 10, height: 10)
                Text(record.status).font(.system(size: 13, weight: .semibold))
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                Image(systemName: "folder").font(.system(size: 12, weight: .medium))
                Text(runs.projectName(record.project)).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
            }
            .foregroundStyle(Palette.secondary)
            .help((record.project as NSString).abbreviatingWithTildeInPath)
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                Image(systemName: "hand.raised").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.secondary)
                Text(record.mode.title).font(.system(size: 13)).foregroundStyle(record.mode == .manual || record.mode == .plan ? Palette.secondary : record.mode.color)
            }
            .help(record.mode.detail)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Mode: \(record.mode.title)")
            HStack(spacing: 8) {
                if record.state.isLive {
                    Button("Stop") { runs.stop(run.item) }.buttonStyle(DarkButton(destructive: true, fill: true, padding: 8)).frame(width: 90)
                } else if record.moved {
                    Button("Continue Here") { runs.resume(run.item) }.buttonStyle(DarkButton(fill: true, padding: 8)).disabled(isPaused)
                } else if record.state == .stopped {
                    Button("Continue") { runs.resume(run.item) }.buttonStyle(DarkButton(fill: true, padding: 8)).disabled(isPaused)
                } else {
                    Button("Run Again") { runs.again(run.item) }.buttonStyle(DarkButton(fill: true, padding: 8)).disabled(isPaused)
                }
                if !record.moved {
                    Button("Open in Terminal App") { runs.openInTerminalApp(run.item) }.buttonStyle(DarkButton(fill: true, padding: 8))
                        .disabled(!record.began).frame(width: record.state.isLive ? nil : 170)
                }
            }
        }
        .runCard("Claude Code", vertical: 16)
    }
}

/// The marks, ticking off as Claude reports them done.
struct RunMarksCard: View {
    let model: MarksModel
    let run: AgentRun

    /// The one Claude is on: the first of those handed over that isn't done.
    static func current(_ marks: [Int], handed: [Int], isDone: (Int) -> Bool, state: RunState) -> Int? {
        state.isLive ? marks.first { (handed.isEmpty || handed.contains($0)) && !isDone($0) } : nil
    }

    var body: some View {
        let done = model.marks.filter { model.isDone($0.n) }.count
        let current = Self.current(model.marks.map(\.n), handed: run.record.marks, isDone: model.isDone, state: run.state)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Marks").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(done) of \(model.marks.count) done").font(.system(size: 12)).foregroundStyle(Palette.tertiary)
            }
            ForEach(model.marks, id: \.n) { mark in row(mark, isCurrent: mark.n == current) }
        }
        .runCard("Marks")
        .task {
            while !Task.isCancelled {
                model.reloadProgress()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func row(_ mark: RecordingMark, isCurrent: Bool) -> some View {
        let done = model.isDone(mark.n)
        return HStack(alignment: .top, spacing: 9) {
            Group {
                if done {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(Palette.card)
                        .frame(width: 16, height: 16).background(Palette.green, in: RoundedRectangle(cornerRadius: 4))
                } else if isCurrent {
                    RunSpinner().frame(width: 16, height: 16)
                } else {
                    RoundedRectangle(cornerRadius: 4).fill(Palette.field).strokeBorder(Palette.controlBorder, lineWidth: 1.5).frame(width: 16, height: 16)
                }
            }
            .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text("Mark \(mark.n)" + (mark.fix.isEmpty ? "" : " · \(MarksCard.short(mark.fix))")).font(.system(size: 13))
                Text(isCurrent ? "Claude is on it" : model.progress.status(of: mark.n)).font(.system(size: 12))
                    .foregroundStyle(done ? Palette.green : isCurrent ? Palette.secondary : Palette.tertiary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The design's ring; it stands still with Reduce Motion.
struct RunSpinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let turn = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
            ZStack {
                Circle().stroke(Palette.track, lineWidth: 2)
                Circle().trim(from: 0, to: 0.25).stroke(Palette.blueText, lineWidth: 2).rotationEffect(.degrees(turn * 360 - 135))
            }
            .frame(width: 10, height: 10)
        }
        .accessibilityHidden(true)
    }
}

/// Files that differ from Start, each opening to its diff.
struct ChangedFilesCard: View {
    let files: [ChangedFile]
    let run: AgentRun
    @State private var open: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Changed files").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            ForEach(files) { file in
                let isOpen = open.contains(file.id)
                Button { if isOpen { open.remove(file.id) } else { open.insert(file.id) } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.secondary)
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                        Text(file.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        LineCounts(added: file.added, removed: file.removed)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(file.path)
                .accessibilityLabel("Show changes in \(file.name)")
                .accessibilityValue(LineCounts.spoken(file.added, file.removed) + (isOpen ? ", expanded" : ", collapsed"))
                if isOpen { FileDiff(file: file, run: run) }
            }
        }
        .runCard("Changed files")
    }
}

private struct FileDiff: View {
    let file: ChangedFile
    let run: AgentRun
    @State private var lines: [DiffLine]?

    var body: some View {
        DiffBox(path: file.path, lines: lines ?? [])
            // Read again when its counts change.
            .task(id: file) {
                if let base = run.record.base { lines = await RunChanges.diff(run.record.project, file, since: base) }
            }
    }
}

/// "+1 −1".
struct LineCounts: View {
    let added: Int?
    let removed: Int?

    static func spoken(_ added: Int?, _ removed: Int?) -> String {
        added == nil && removed == nil ? "Binary" : "\(added ?? 0) added, \(removed ?? 0) removed"
    }

    var body: some View {
        Group {
            if added == nil && removed == nil {
                Text("Binary").foregroundStyle(Palette.tertiary)
            } else {
                HStack(spacing: 6) {
                    Text("+\(added ?? 0)").foregroundStyle(Palette.green)
                    Text("−\(removed ?? 0)").foregroundStyle(Palette.redText)
                }
            }
        }
        .font(.system(size: 12, design: .monospaced)).fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(added, removed))
    }
}

/// A diff under its file's path; long lines scroll sideways, long diffs up and down.
struct DiffBox: View {
    let path: String
    let lines: [DiffLine]
    /// More than this many are cut: the project has the file itself. Nil in a request, which has to show everything.
    var limit: Int? = 400

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(AgentStream.visible(path)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.secondary).lineLimit(limit == nil ? nil : 1).truncationMode(.head)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) { Palette.line.frame(height: 1) }
                .help(path)
            if !lines.isEmpty {
                if limit == nil {
                    rows
                } else {
                    ViewThatFits(in: .vertical) {
                        rows
                        ScrollView(.vertical) { rows }
                    }
                    .frame(maxHeight: 320)
                }
            }
        }
        .background(Palette.field)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
    }

    private var rows: some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.prefix(limit ?? lines.count).enumerated()), id: \.offset) { _, line in
                    Text(verbatim: (line.kind == .added ? "+ " : line.kind == .removed ? "− " : "  ") + AgentStream.visible(line.text))
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.text).lineLimit(1).fixedSize()
                        .padding(.horizontal, 12).frame(height: 20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(line.kind == .added ? Palette.added : line.kind == .removed ? Palette.removed : .clear)
                        .accessibilityLabel((line.kind == .added ? "Added: " : line.kind == .removed ? "Removed: " : "") + line.text)
                }
                if let limit, lines.count > limit {
                    Text("\(lines.count - limit) more lines").font(.system(size: 12)).foregroundStyle(Palette.tertiary).padding(.horizontal, 12).padding(.top, 4)
                }
            }
            .padding(.vertical, 6)
            .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in width }
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

// MARK: Terminal view

/// Design 02T–05T: the terminal, and below it Insert, or Continue once it ended.
struct TerminalPane: View {
    let run: AgentRun
    let runs: AgentRuns
    let player: PlayerModel
    let marks: MarksModel?
    let isPaused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let terminal = run.terminal { TerminalHost(view: terminal.view) } else { Color.clear }
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if run.state.isLive || run.terminal?.isRunning == true { insertBar } else { endedBar }
        }
        .background(Palette.field)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Terminal")
    }

    private func bar(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 6, content: content)
            .padding(EdgeInsets(top: 5, leading: 14, bottom: 5, trailing: 10))
            .frame(minHeight: 40)
            .background(Palette.card)
            .overlay(alignment: .top) { Palette.line.frame(height: 1) }
    }

    /// Text for the cursor: what to call a mark or the picture the video stands at.
    private var insertBar: some View {
        let numbers = run.record.marks.isEmpty ? marks?.marks.map(\.n) ?? [] : run.record.marks
        let time = formatDuration(player.time)
        return bar {
            Text("Insert").font(.system(size: 12)).foregroundStyle(Palette.tertiary).padding(.trailing, 4)
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(numbers, id: \.self) { n in Button("Mark \(n)") { run.terminal?.insert("mark \(n)") } }
                    Button("Frame at \(time)") { run.terminal?.insert("the frame at \(time)") }
                }
                .buttonStyle(InsertButton())
            }
            .scrollIndicators(.never)
            .disabled(run.terminal?.canInsert != true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Insert into the terminal")
    }

    private var endedBar: some View {
        bar {
            Text(run.record.status).font(.system(size: 13)).foregroundStyle(Palette.secondary)
            Spacer()
            Button(run.record.moved ? "Continue Here" : "Continue") { runs.resume(run.item) }
                .buttonStyle(DarkButton(height: 30)).disabled(isPaused)
        }
    }
}

private struct InsertButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium)).monospacedDigit()
            .padding(.horizontal, 10).frame(height: 28)
            .background(Palette.control, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.controlBorder))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}
