import AppKit
import os
import SwiftUI

private let log = Logger(subsystem: "io.github.vadlogan.recorder", category: "agent-run")

/// The two ways to see a run's session; one of them runs it at a time (021).
enum RunView: String, Codable, Sendable {
    case claude, terminal

    var title: String { self == .claude ? "Claude" : "Terminal" }
}

/// Where a run is, in BL-16's words.
enum RunState: String, Codable, Sendable {
    case working, needsInput, done, stopped

    /// Claude works on the item: it can't be deleted, secured or started again.
    var isLive: Bool { self == .working || self == .needsInput }

    /// The switch and the sidebar row.
    var title: String {
        switch self { case .working: "Working…"; case .needsInput: "Needs input"; case .done: "Done"; case .stopped: "Stopped" }
    }

    @MainActor var color: Color {
        switch self { case .working: Palette.blueText; case .needsInput: Palette.yellow; case .done: Palette.green; case .stopped: Palette.secondary }
    }
}

/// All Recorder keeps about an item's run. What was said and done stays in Claude Code's own session file.
struct RunRecord: Codable, Equatable {
    /// Claude Code's session id; stop, continue and switching views keep it.
    var session: String
    var project: String
    /// `/recorder:last <id> 2 3`.
    var command: String
    var view: RunView
    /// The mode the session is in, or goes on in.
    var mode = RunMode.manual
    var state = RunState.working
    /// When Claude last began to work, and the seconds it worked before that.
    var startedAt: Date
    var worked = 0.0
    var endedAt: Date?
    /// Went on in the Terminal app.
    var moved = false
    /// Claude Code made the session, so there is something to go on with.
    var began = false
    var base: RunChanges.Base?

    func elapsed(_ now: Date) -> Double { worked + (state.isLive ? max(0, now.timeIntervalSince(startedAt)) : 0) }

    /// The mark numbers in the command; empty for all of them.
    var marks: [Int] { command.split(separator: " ").dropFirst(2).compactMap { Int($0) } }

    /// "Waiting for you", "Done at 14:35": the run card's line.
    var status: String {
        if moved { return "Moved to Terminal" }
        let at = endedAt.map { " at " + $0.formatted(date: .omitted, time: .shortened) } ?? ""
        switch state {
        case .working: return "Working"
        case .needsInput: return "Waiting for you"
        case .done: return "Done" + at
        case .stopped: return "Stopped" + at
        }
    }
}

/// Why a run couldn't start or go on, other than the user's Stop.
enum RunProblem: Equatable {
    case notInstalled, folderGone, openElsewhere
    /// The Claude view's own: Claude Code ended by itself, or sent what Recorder can't read.
    case crashed, unreadable, signedOut
    case usageLimit(Date?)
    /// Claude Code went for a mode that isn't the chosen one and may do more.
    case refused(RunMode)
    case failed(String)
}

/// What `claude` has to be started for.
struct RunLaunch: Equatable {
    let item: String
    let project: String
    let view: RunView
    let command: String
    /// Nil for the project's.
    var mode: RunMode?
    /// The session to go on with; nil starts one.
    var session: String?
    /// Sent right away: the command, or `Continue.` for the user's click on that button.
    var message: String?
    /// `message` is the user's own, so the log shows it.
    var isTyped = false
}

/// Asked before anything starts.
enum RunQuestion: Equatable {
    /// The first run in a project.
    case trust(RunLaunch)
    /// Another item's run works in the project.
    case busy(RunLaunch, other: String)
    /// The other view was picked while Claude works.
    case switching(String, to: RunView)
}

/// One item's run.
@Observable @MainActor
final class AgentRun {
    let item: String
    fileprivate(set) var record: RunRecord
    /// The page shows the run rather than the recording.
    var isOpen = false
    /// The message being typed in the Claude view.
    var draft = ""
    fileprivate(set) var problem: RunProblem?
    /// Said beside the mode: Claude Code didn't take the one that was picked.
    fileprivate(set) var refusal: String?
    /// Nil without git.
    fileprivate(set) var files: [ChangedFile]?
    fileprivate(set) var terminal: AgentTerminal?
    fileprivate(set) var stream: AgentStream?
    /// Stopped since the app started, so by the user's Stop.
    fileprivate(set) var wasStoppedHere = false
    /// Counts starts and stops, so that a start still under way when the user pressed Stop goes nowhere.
    @ObservationIgnored fileprivate var attempt = 0
    /// The log being read from the session's file.
    @ObservationIgnored fileprivate var reading: Task<AgentStream, Never>?

    fileprivate init(item: String, record: RunRecord) {
        self.item = item
        self.record = record
    }

    var state: RunState { record.state }
    var isRunning: Bool { terminal?.isRunning == true || stream?.isRunning == true }

    fileprivate func ended() async {
        await terminal?.ended()
        await stream?.ended()
    }
}

/// Spec 021: every item's run, one each. Starts, stops and continues the user's own Claude Code, and keeps session ids, states
/// and times in `runs.json`.
@Observable @MainActor
final class AgentRuns {
    private(set) var runs: [String: AgentRun] = [:]
    private(set) var questions: [String: RunQuestion] = [:]
    let projects: ProjectStore

    @ObservationIgnored private let file: URL
    @ObservationIgnored private let defaults: UserDefaults
    /// Tests pass a `claude` of their own; they never start the real one.
    @ObservationIgnored var find: @Sendable () async -> ClaudeCode? = { await AgentLauncher.find() }
    @ObservationIgnored var openScript: @MainActor (URL) -> Void = AgentLauncher.openInTerminal
    /// Where a session's own file is; tests never look into `~/.claude`.
    @ObservationIgnored var sessionFile: @Sendable (String) -> URL? = AgentStream.file
    /// An item's title, for the questions and notifications. Set by the controller.
    @ObservationIgnored var title: (String) -> String = { _ in "" }
    /// A run needs the user or is done.
    @ObservationIgnored var onAttention: (AgentRun) -> Void = { _ in }
    /// Seconds between two looks at `claude agents` while a run is live.
    @ObservationIgnored var pollEvery = 1.5
    @ObservationIgnored private var polling: Task<Void, Never>?

    init(file: URL, projects: ProjectStore, defaults: UserDefaults = .standard) {
        self.file = file
        self.projects = projects
        self.defaults = defaults
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: file) else { return }
        do {
            // Whatever was running when the app went is stopped now.
            runs = try decoder.decode([String: RunRecord].self, from: data).reduce(into: [:]) { out, entry in
                var record = entry.value
                if record.state.isLive { record.state = .stopped }
                out[entry.key] = AgentRun(item: entry.key, record: record)
            }
        } catch { log.error("runs.json can't be read: \(error, privacy: .public)") }
    }

    func run(of item: String) -> AgentRun? { runs[item] }
    func isLive(_ item: String) -> Bool { runs[item]?.state.isLive == true }
    var live: [AgentRun] { runs.values.filter(\.state.isLive).sorted { $0.record.startedAt < $1.record.startedAt } }
    var states: [String: RunState] { runs.mapValues(\.state) }
    func projectName(_ path: String) -> String { projects.project(at: path)?.name ?? Project.defaultName(path) }

    /// The title bar while something runs.
    var headline: String? {
        if live.contains(where: { $0.state == .needsInput }) { return "Claude needs your input" }
        return live.last.map { "Claude is working in \(projectName($0.record.project))" }
    }

    // MARK: What the user does

    /// Start Claude Code: a new session, which takes the place of the item's last run.
    func start(_ item: String, in project: String, command: String) {
        launch(RunLaunch(item: item, project: project, view: view, command: command, message: command))
    }

    /// Run Again: the same command in a new session.
    func again(_ item: String) {
        guard let record = runs[item]?.record else { return }
        start(item, in: record.project, command: record.command)
    }

    /// Continue: the same session, told to go on when it was stopped. One that never began starts over.
    func resume(_ item: String, in view: RunView? = nil, message: String? = nil) {
        guard let record = runs[item]?.record else { return }
        let view = view ?? record.view
        guard record.began else {
            return launch(RunLaunch(item: item, project: record.project, view: view, command: record.command, mode: record.mode,
                                    message: record.command))
        }
        launch(RunLaunch(item: item, project: record.project, view: view, command: record.command, session: record.session,
                         message: message ?? (record.state == .stopped ? "Continue." : nil), isTyped: message != nil))
    }

    /// The message field: an answer to Claude's question, or a message, to a session that is taken up again when it has ended.
    func send(_ item: String, _ text: String) {
        guard let run = runs[item] else { return }
        if let stream = run.stream, stream.isRunning, run.state != .stopped {
            switch stream.requests.first?.kind {
            case .question: stream.answer(text)
            case .plan: stream.keepPlanning(stream.requests[0].id, text)
            default: stream.send(text)
            }
        } else { resume(item, message: text) }
    }

    /// The mode menu beside the message field. A running session goes on without a restart; it says itself when it is there.
    func choose(_ mode: RunMode, for item: String) {
        guard let run = runs[item] else { return }
        run.refusal = nil
        run.terminal?.logStart = nil
        if run.state != .stopped, let stream = run.stream, stream.isRunning { return stream.change(to: mode) }
        projects.setMode(mode, of: run.record.project)
        change(run) { $0.mode = mode }
    }

    /// Shows the session in the other view. Only one can run it, so its process ends first; while Claude works, this asks.
    func show(_ item: String, in view: RunView) {
        guard let run = runs[item] else { return }
        run.isOpen = true
        guard view != run.record.view else { return }
        if run.state.isLive {
            questions[item] = .switching(item, to: view)
        } else if view == .terminal, run.record.began, !run.record.moved {
            // Nothing to go on with: only the session's screen.
            launch(RunLaunch(item: item, project: run.record.project, view: view, command: run.record.command, session: run.record.session))
        } else {
            questions[item] = nil
            end(run)
            run.problem = nil
            self.view = view
            change(run) { $0.view = view }
        }
    }

    /// The Claude view's log, read from the session's file when it isn't there yet.
    @discardableResult
    func transcript(of run: AgentRun) async -> AgentStream {
        if let stream = run.stream, run.reading == nil { return stream }
        if run.reading == nil {
            let record = run.record, find = sessionFile, stream = AgentStream()
            run.reading = Task {
                if record.began {
                    let lines = await Task.detached { find(record.session).map(AgentStream.read) ?? [] }.value
                    stream.replay(lines, command: record.command, project: record.project)
                }
                return stream
            }
        }
        let reading = run.reading!, stream = await reading.value
        if run.reading == reading {
            run.stream = stream
            run.reading = nil
        }
        return run.stream ?? stream
    }

    /// Whether a message would get to the session now: not while it starts, nor before there is one.
    func canSend(_ item: String) -> Bool {
        guard let run = runs[item], questions[item] == nil else { return false }
        return run.state.isLive ? run.stream?.isRunning == true : run.record.began
    }

    func stop(_ item: String) {
        questions[item] = nil
        guard let run = runs[item] else { return }
        end(run)
    }

    /// Ends Recorder's process and carries the session on in the Terminal app.
    func openInTerminalApp(_ item: String) {
        guard let run = runs[item] else { return }
        stop(item)
        run.problem = nil
        change(run) { $0.moved = true }
        Task {
            await run.ended()
            await followMode(run, isOver: true)
            do { openScript(try AgentLauncher.writeScript(project: run.record.project, session: run.record.session, mode: run.record.mode)) } catch {
                log.error("The Terminal script can't be written: \(error, privacy: .public)")
                change(run) { $0.moved = false }
            }
        }
    }

    /// The answer to the item's question.
    func answer(_ item: String, yes: Bool) {
        guard let question = questions.removeValue(forKey: item), yes else { return }
        switch question {
        case let .trust(launch):
            projects.trust(launch.project)
            self.launch(launch)
        case let .busy(launch, _): self.launch(launch, together: true)
        case let .switching(item, view):
            guard let run = runs[item] else { return }
            end(run)
            resume(item, in: view)
        }
    }

    /// A deleted item's run goes, and comes back with Undo.
    func drop(_ item: String) -> RunRecord? {
        stop(item)
        let record = runs.removeValue(forKey: item)?.record
        if record != nil { save() }
        return record
    }

    func restore(_ record: RunRecord, of item: String) {
        runs[item] = AgentRun(item: item, record: record)
        save()
    }

    /// Quit: ends every process Recorder started, and waits for them.
    func stopAll() async {
        for run in runs.values { end(run) }
        for run in runs.values { await run.ended() }
    }

    /// Whether there is anything to end at quit.
    var hasProcess: Bool { runs.values.contains { $0.state.isLive || $0.isRunning } }

    // MARK: Running it

    /// The view a run opens in.
    private var view: RunView {
        get { defaults.string(forKey: Self.viewKey).flatMap(RunView.init) ?? .claude }
        set { defaults.set(newValue.rawValue, forKey: Self.viewKey) }
    }
    static let viewKey = "agentRun.view"

    /// Asks what has to be asked, then starts. Nothing runs before the answers.
    private func launch(_ launch: RunLaunch, together: Bool = false) {
        guard !isLive(launch.item) else { return }
        // In a terminal Claude Code asks this itself.
        if launch.view == .claude, !projects.isTrusted(launch.project) {
            questions[launch.item] = .trust(launch)
        } else if !together, let other = live.first(where: { $0.item != launch.item && $0.record.project == launch.project }) {
            questions[launch.item] = .busy(launch, other: title(other.item))
        } else {
            questions[launch.item] = nil
            begin(launch)
        }
    }

    private func begin(_ launch: RunLaunch) {
        let run: AgentRun
        if launch.session != nil, let old = runs[launch.item] {
            run = old
            // A terminal may still be open on a session that is done or stopped.
            end(run)
        } else {
            if let old = runs[launch.item] { end(old) }
            run = AgentRun(item: launch.item, record: RunRecord(session: UUID().uuidString.lowercased(), project: launch.project,
                                                                command: launch.command, view: launch.view,
                                                                mode: launch.mode ?? projects.mode(of: launch.project), startedAt: .now))
            runs[launch.item] = run
        }
        run.isOpen = true
        // Signing in is not a choice of view.
        if run.problem != .signedOut { view = launch.view }
        run.problem = nil
        run.refusal = nil
        run.attempt += 1
        // What happens in a terminal, ours or the Terminal app's, is only in the session's file.
        let isLogOld = launch.view == .terminal || run.record.moved
        let attempt = run.attempt
        change(run) {
            $0.view = launch.view
            $0.moved = false
        }
        if launch.message != nil { set(run, .working) }
        Task { await open(run, launch, attempt, isLogOld: isLogOld) }
    }

    private func open(_ run: AgentRun, _ launch: RunLaunch, _ attempt: Int, isLogOld: Bool) async {
        func fail(_ problem: RunProblem) {
            guard run.attempt == attempt else { return }
            end(run)
            run.problem = problem
        }
        await run.ended() // this session's last process
        await followMode(run, isOver: true)
        guard run.attempt == attempt else { return }
        if isLogOld {
            run.stream = nil
            run.reading = nil
        }
        guard FileManager.default.fileExists(atPath: launch.project) else { return fail(.folderGone) }
        guard let claude = await find() else { return fail(.notInstalled) }
        if let session = launch.session {
            if await sessions(claude)?.contains(where: { $0.sessionId == session }) == true { return fail(.openElsewhere) }
        } else {
            let base = await RunChanges.base(launch.project)
            guard run.attempt == attempt else { return }
            change(run) { $0.base = base }
        }
        guard run.attempt == attempt else { return }
        switch launch.view {
        case .claude:
            let stream = await transcript(of: run)
            guard run.attempt == attempt else { return }
            stream.onEvent = { [weak self, weak run] event in
                guard let self, let run else { return }
                switch event {
                case .began: change(run) { $0.began = true }
                case let .state(state): set(run, state)
                case let .mode(mode, picked):
                    if picked { projects.setMode(mode, of: run.record.project) }
                    change(run) { $0.mode = mode }
                case let .refused(mode, why):
                    run.refusal = "Claude Code refused \(mode.title)" + (why.isEmpty ? "" : ": \(why)") + ". The run stays in \(run.record.mode.title)."
                case let .problem(problem):
                    // One that ended after it was done is only started again by the next message.
                    if problem == .crashed, !run.state.isLive { return }
                    end(run)
                    run.problem = problem
                }
            }
            if launch.isTyped, let message = launch.message { stream.show(message) }
            if !stream.start(claude, resuming: launch.session != nil, session: run.record.session, mode: run.record.mode,
                             message: launch.message, in: launch.project) {
                fail(.notInstalled)
            }
            return
        case .terminal:
            let session = run.record.session, find = sessionFile
            let size = await Task.detached { find(session).flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0 }.value
            guard run.attempt == attempt else { return }
            let terminal = run.terminal ?? AgentTerminal(defaults: defaults)
            run.terminal = terminal
            terminal.onExit = { [weak self, weak run] in
                guard let self, let run else { return }
                if run.state.isLive { set(run, .stopped) }
                Task { await self.followMode(run, isOver: true) }
            }
            terminal.logStart = size
            terminal.start(claude, resuming: launch.session != nil, session: session, mode: run.record.mode, message: launch.message, in: launch.project)
        }
        poll(claude)
    }

    /// Ends the run's own process, if it has one; a live run is stopped.
    private func end(_ run: AgentRun) {
        run.attempt += 1
        if let terminal = run.terminal, terminal.isRunning {
            terminal.stop()
            Task {
                await terminal.ended()
                await followMode(run, isOver: true)
            }
        }
        run.stream?.stop()
        run.wasStoppedHere = true
        if run.state.isLive { set(run, .stopped) }
    }

    private func set(_ run: AgentRun, _ state: RunState, now: Date = .now) {
        guard state != run.state else { return }
        change(run) {
            if $0.state.isLive, !state.isLive {
                $0.worked = $0.elapsed(now)
                $0.endedAt = now
            } else if !$0.state.isLive, state.isLive {
                $0.startedAt = now
                $0.endedAt = nil
            }
            $0.state = state
        }
        if state == .needsInput || state == .done { onAttention(run) }
        if !state.isLive { Task { await refreshFiles(run) } }
    }

    private func change(_ run: AgentRun, _ body: (inout RunRecord) -> Void) {
        var record = run.record
        body(&record)
        guard record != run.record else { return }
        run.record = record
        save()
    }

    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(runs.mapValues(\.record)).write(to: file, options: .atomic)
        } catch { log.error("runs.json can't be written: \(error, privacy: .public)") }
    }

    /// What the run changed so far, from git.
    func refreshFiles(_ run: AgentRun) async {
        guard let base = run.record.base else { return }
        let files = await RunChanges.files(run.record.project, since: base)
        if files != run.files { run.files = files }
    }

    // MARK: A terminal's state

    private func sessions(_ claude: ClaudeCode) async -> [ClaudeSession]? {
        guard let out = await Command.run(claude.path, ["agents", "--json"], env: claude.environment())?.out else { return nil }
        return ClaudeSession.parse(out)
    }

    /// The mode a terminal is in, which only the session's file tells. `isOver`: its last word, looked at once, so that it
    /// can't undo what the user picks later.
    private func followMode(_ run: AgentRun, isOver: Bool = false) async {
        guard let terminal = run.terminal, let start = terminal.logStart else { return }
        let session = run.record.session, find = sessionFile
        let mode = await Task.detached { find(session).flatMap { RunMode.last(in: $0, after: start) } }.value
        guard terminal.logStart == start else { return }
        if isOver { terminal.logStart = nil }
        if let mode { change(run) { $0.mode = mode } }
    }

    /// Asks Claude Code what its sessions are doing, while one of them runs in a terminal here.
    private func poll(_ claude: ClaudeCode) {
        guard polling == nil else { return }
        polling = Task { [weak self] in
            while let self {
                let open = runs.values.filter { $0.terminal?.isRunning == true }
                if open.isEmpty { break }
                if let sessions = await sessions(claude) {
                    for run in open {
                        guard let state = run.terminal?.state(in: sessions, session: run.record.session) else { continue }
                        // One opened only to look at stays as it was.
                        if state == .done, !run.state.isLive { continue }
                        set(run, state)
                    }
                    for run in open where run.terminal?.wasListed == true { change(run) { $0.began = true } }
                }
                for run in open { await followMode(run) }
                // One that is done only has to be asked often after the user typed something.
                let isQuiet = !open.contains { $0.state.isLive || $0.terminal?.wasUsedLately == true }
                try? await Task.sleep(for: .seconds(isQuiet ? pollEvery * 4 : pollEvery))
            }
            self?.polling = nil
        }
    }
}

extension Library {
    /// `<recordings>/../runs.json`, beside `projects.json`.
    var runsFile: URL { root.deletingLastPathComponent().appending(path: "runs.json", directoryHint: .notDirectory) }
}
