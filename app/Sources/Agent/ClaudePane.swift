import SwiftUI

/// Design 021/02–05: what Claude says and does, what it asks, and the message field.
struct ClaudePane: View {
    let run: AgentRun
    let runs: AgentRuns
    let marks: MarksModel?
    let isPaused: Bool
    /// The end is in view, so new output keeps it there.
    @State private var follows = true
    @State private var position = ScrollPosition(edge: .bottom)

    private struct Place: Equatable { let height: CGFloat, room: CGFloat, end: CGFloat }

    var body: some View {
        VStack(spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(run.stream?.entries ?? []) { EntryRow(entry: $0) }
                    ending
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: Place.self) {
                Place(height: $0.contentSize.height, room: $0.containerSize.height, end: $0.visibleRect.maxY)
            } action: { old, new in
                // Only the user moves it while the text and the room for it stay the same.
                if old.height == new.height, old.room == new.room { follows = new.end >= new.height - 24 } else if follows { position.scrollTo(edge: .bottom) }
            }
            .frame(maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("What Claude is doing")
            MessageField(run: run, runs: runs).disabled(isPaused || run.record.moved)
        }
    }

    /// What stands below the log: a request, why it stopped, or what Claude does now.
    @ViewBuilder private var ending: some View {
        if let stream = run.stream, let request = stream.requests.first {
            RunRequestCard(request: request, stream: stream, project: runs.projectName(run.record.project), mode: run.record.mode)
                .id("\(request.id) \(stream.answers.count)")
        } else if let problem = run.problem {
            RunProblemCard(problem: problem, run: run, runs: runs).disabled(isPaused)
        } else if run.state == .stopped, !run.record.moved {
            stopped
        } else if run.state == .working {
            HStack(spacing: 9) {
                RunSpinner().frame(width: 14)
                Text(run.stream?.activity ?? "Starting Claude Code…").font(.system(size: 13)).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var stopped: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(run.wasStoppedHere ? "You stopped Claude" : "Claude was stopped").font(.system(size: 14, weight: .semibold))
                Text(Self.left(done: handed,
                               files: run.files?.map(\.name) ?? run.stream?.editedFiles ?? []))
                    .font(.system(size: 13)).lineSpacing(3).foregroundStyle(Palette.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                Button("Continue") { runs.resume(run.item) }
                Button("Open in Terminal") { runs.resume(run.item, in: .terminal) }
            }
            .buttonStyle(DarkButton()).disabled(isPaused)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
    }

    /// Of the marks handed over, how many are done.
    private var handed: (Int, Int)? {
        guard let marks else { return nil }
        let numbers = marks.marks.map(\.n).filter { run.record.marks.isEmpty || run.record.marks.contains($0) }
        return numbers.isEmpty ? nil : (numbers.count(where: marks.isDone), numbers.count)
    }

    /// "1 of 2 marks done. The change to LoginForm.tsx is still in your project."
    static func left(done: (Int, Int)?, files: [String]) -> String {
        let marks = done.map { $1 == 1 ? ($0 == 1 ? "The mark is done." : "The mark isn’t done.") : "\($0) of \($1) marks done." }
        let changes = switch files.count {
        case 0: "Nothing was changed in your project."
        case 1: "The change to \(files[0]) is still in your project."
        default: "The changes to \(files.count) files are still in your project."
        }
        return [marks, changes].compactMap { $0 }.joined(separator: " ")
    }
}

private struct EntryRow: View {
    let entry: AgentStream.Entry

    var body: some View {
        switch entry.kind {
        case let .claude(text): ClaudeText(text: text)
        case let .user(text):
            Text(text).font(.system(size: 14)).lineSpacing(4).textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Palette.selection, in: RoundedRectangle(cornerRadius: 10))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 60)
                // Not on the text itself: with a label, one that can be selected asks itself for it without end.
                .accessibilityElement(children: .contain).accessibilityLabel("You")
        case let .step(step): if !step.isRunning { StepRow(step: step) }
        }
    }
}

/// Claude's words, with their bold, code and links.
// ponytail: headings, lists and code blocks keep their marks; a Markdown view when that reads badly.
private struct ClaudeText: View {
    let text: String

    var body: some View {
        let styled = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        Text(styled ?? AttributedString(text)).font(.system(size: 14)).lineSpacing(5).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            // Only web pages: a link can name any app's scheme or a file.
            .environment(\.openURL, OpenURLAction { ["https", "http"].contains($0.scheme?.lowercased()) ? .systemAction : .discarded })
    }
}

/// One line for what Claude did, which opens to its diff or output.
private struct StepRow: View {
    let step: AgentStream.Step
    @State private var isOpen = false

    private var opens: Bool { !step.diff.isEmpty || !step.output.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if opens {
                Button { isOpen.toggle() } label: { line }.buttonStyle(.plain)
                    .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            } else {
                line.accessibilityElement(children: .combine)
            }
            if isOpen {
                if step.diff.isEmpty { MonoBox(text: step.output, limit: 280) } else { DiffBox(path: step.path ?? "", lines: step.diff) }
            }
        }
    }

    private var line: some View {
        HStack(spacing: 9) {
            Image(systemName: step.icon).font(.system(size: 12, weight: .medium)).frame(width: 14).accessibilityHidden(true)
            Text(step.title).font(.system(size: 13)).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            if !step.diff.isEmpty { LineCounts(added: step.added, removed: step.removed) }
            if !step.note.isEmpty { Text(step.note).font(.system(size: 12)).foregroundStyle(Palette.tertiary).lineLimit(1) }
            if opens {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.tertiary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0)).accessibilityHidden(true)
            }
        }
        .foregroundStyle(Palette.secondary)
        .contentShape(Rectangle())
    }
}

/// A command or its output, whole; with a `limit` it scrolls.
private struct MonoBox: View {
    let text: String
    var limit: CGFloat?

    var body: some View {
        Group {
            if let limit {
                ViewThatFits(in: .vertical) {
                    words
                    ScrollView { words }
                }
                .frame(maxHeight: limit)
            } else { words }
        }
        .background(Palette.field, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
    }

    private var words: some View {
        Text(verbatim: AgentStream.visible(text)).font(.system(size: 12, design: .monospaced)).lineSpacing(4).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Claude waits for a permission or an answer. Nothing here is the Return key's.
struct RunRequestCard: View {
    let request: AgentStream.Request
    let stream: AgentStream
    let project: String
    let mode: RunMode
    /// Picked so far, for a question that takes several.
    @State private var picked: [String] = []

    var body: some View {
        switch request.kind {
        case let .edit(path, diff, inProject, everywhere):
            RequestCard(title: "Allow this edit?") {
                DiffBox(path: path, lines: diff, limit: nil)
                if diff.isEmpty { note("The file’s text stays the same or becomes empty.") }
                if everywhere { note("It replaces every match in the file.") }
                if !inProject { note("This file is outside \(project).") }
                buttons {
                    // The other modes don't ask about these edits, or go by more than a rule.
                    if inProject, mode == .manual { Button("Allow All Edits in This Run") { stream.allow(request.id, .wholeRun) }.buttonStyle(DarkButton()) }
                }
            }
        case let .command(command, why, notes):
            RequestCard(title: "Allow this command?") {
                MonoBox(text: command)
                if !why.isEmpty { note(why) }
                // Recorder's words, so they stand apart from Claude's.
                ForEach(notes, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(Palette.yellow) }
                buttons { always }
            }
        case let .tool(name, input):
            RequestCard(title: "Allow Claude to use \(name)?") {
                MonoBox(text: input)
                buttons { always }
            }
        case let .plan(plan):
            RequestCard(title: "Claude has a plan") {
                MonoBox(text: plan, limit: 360)
                note("Approve it and choose how Claude goes on, or say below what to change.")
                HStack(spacing: 8) {
                    Button("Approve in Manual") { stream.allow(request.id, .goOn(.manual)) }.buttonStyle(PrimaryButton(height: 34, fill: false))
                    Button("Approve in Accept Edits") { stream.allow(request.id, .goOn(.acceptEdits)) }.buttonStyle(DarkButton())
                    Button("Keep Planning") { stream.keepPlanning(request.id) }.buttonStyle(DarkButton(clear: true))
                }
            }
        case let .question(questions):
            let question = questions[min(stream.answers.count, questions.count - 1)]
            RequestCard(title: questions.count == 1 ? "Claude has a question" : "Claude has a question · \(stream.answers.count + 1) of \(questions.count)") {
                Text(question.text).font(.system(size: 14)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 8) {
                    ForEach(question.options, id: \.label) { option(question, $0) }
                }
                HStack(spacing: 8) {
                    if question.takesSeveral {
                        Button("Answer") { stream.answer(picked.joined(separator: ", ")) }.buttonStyle(PrimaryButton(height: 34, fill: false)).disabled(picked.isEmpty)
                    }
                    Text("Or type another answer below.").font(.system(size: 12)).foregroundStyle(Palette.tertiary)
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).lineSpacing(3).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func buttons(@ViewBuilder _ more: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("Allow") { stream.allow(request.id) }.buttonStyle(PrimaryButton(height: 34, fill: false))
                more()
                Button("Deny") { stream.deny(request.id) }.buttonStyle(DarkButton(clear: true))
            }
            if !request.rules.isEmpty {
                Text("Always allows: \(AgentStream.visible(request.rules.joined(separator: ", ")))").font(.system(size: 12)).foregroundStyle(Palette.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var always: some View {
        if !request.rules.isEmpty { Button("Always Allow in \(project)") { stream.allow(request.id, .always) }.buttonStyle(DarkButton()).lineLimit(1) }
    }

    private func option(_ question: AgentStream.Question, _ option: AgentStream.Question.Option) -> some View {
        let isOn = picked.contains(option.label)
        return Button {
            if !question.takesSeveral { stream.answer(option.label) } else if isOn { picked.removeAll { $0 == option.label } } else { picked.append(option.label) }
        } label: {
            HStack(spacing: 10) {
                if question.takesSeveral { Image(systemName: isOn ? "checkmark.square.fill" : "square").foregroundStyle(isOn ? Palette.cream : Palette.secondary) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label).font(.system(size: 13, weight: .semibold))
                    if !option.description.isEmpty { Text(option.description).font(.system(size: 12)).lineSpacing(2).foregroundStyle(Palette.secondary) }
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 48)
            .background(Palette.control, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isOn ? Palette.cream : Palette.controlBorder))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// "Message Claude…": goes to a session that works, and takes up one that is done or stopped.
private struct MessageField: View {
    @Bindable var run: AgentRun
    let runs: AgentRuns

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let refusal = run.refusal {
                Label(refusal, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Palette.yellow)
                    .fixedSize(horizontal: false, vertical: true)
                    .onAppear { AccessibilityNotification.Announcement(refusal).post() }
                    .id(refusal)
            }
            HStack(alignment: .bottom, spacing: 8) {
                ModeMenu(mode: run.record.mode, height: 42) { runs.choose($0, for: run.item) }.fixedSize()
                field
            }
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            TextField(run.state == .done ? "Ask for a change…" : "Message Claude…", text: $run.draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...6)
                .onSubmit(send)
                .accessibilityLabel("Message Claude")
            Button("Send", action: send).buttonStyle(DarkButton(height: 32)).disabled(!canSend)
        }
        .padding(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 5))
        .background(Palette.field, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.controlBorder))
    }

    private var trimmed: String { run.draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canSend: Bool { !trimmed.isEmpty && runs.canSend(run.item) }

    private func send() {
        let text = trimmed
        guard canSend else { return }
        run.draft = ""
        runs.send(run.item, text)
    }
}
