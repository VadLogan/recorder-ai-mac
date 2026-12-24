import Foundation
import os

private let log = Logger(subsystem: "io.github.vadlogan.recorder", category: "agent-stream")

/// Spec 021, the Claude view: `claude -p` speaking JSON lines. Turns what it says into text and steps, and what it asks into
/// requests that only the user's click answers.
@Observable @MainActor
final class AgentStream {
    /// One thing Claude did.
    struct Step: Equatable {
        var icon: String
        var title: String
        var note = ""
        /// While it goes on: "Editing LoginForm.tsx…".
        var activity = ""
        var isRunning = true
        /// The file of an edit, and what changed in it.
        var path: String?
        var diff: [DiffLine] = []
        var output = ""
        /// Files read, when steps that only look around share a line.
        var reads: Int?
        var searched = false
        var added: Int { diff.count { $0.kind == .added } }
        var removed: Int { diff.count { $0.kind == .removed } }
    }

    struct Entry: Identifiable, Equatable {
        enum Kind: Equatable { case claude(String), user(String), step(Step) }
        let id: Int
        var kind: Kind
    }

    struct Question: Equatable {
        struct Option: Equatable { let label: String, description: String }
        let text: String
        let options: [Option]
        let takesSeveral: Bool
    }

    /// Something Claude waits for.
    struct Request: Identifiable {
        enum Kind: Equatable {
            /// `inProject`: Allow All Edits covers it. `everywhere`: replaces every match.
            case edit(path: String, diff: [DiffLine], inProject: Bool, everywhere: Bool)
            /// `notes`: how it runs, when that isn't the usual way.
            case command(String, why: String, notes: [String])
            case tool(name: String, input: String)
            case question([Question])
            /// Plan mode's finished plan.
            case plan(String)
        }
        let id: String
        let kind: Kind
        /// The rules Always Allow would keep, as Claude Code writes them.
        let rules: [String]
        fileprivate let input: [String: Any]
        fileprivate let always: [[String: Any]]
    }

    enum Answer { case once, wholeRun, always, goOn(RunMode) }

    enum Event: Equatable {
        case state(RunState)
        /// Claude Code took the session up, so it can be resumed.
        case began
        case problem(RunProblem)
        /// The mode the session is in now; `picked` when that is what the user asked for.
        case mode(RunMode, picked: Bool)
        /// Claude Code didn't take the mode, and why.
        case refused(RunMode, String)
    }

    private(set) var entries: [Entry] = []
    private(set) var requests: [Request] = []
    /// The answers so far to the questions of the first request.
    private(set) var answers: [String] = []
    private(set) var isRunning = false
    @ObservationIgnored var onEvent: (Event) -> Void = { _ in }

    @ObservationIgnored private var project = ""
    @ObservationIgnored private var process: ClaudeProcess?
    @ObservationIgnored private var places: [String: Int] = [:]
    @ObservationIgnored private var denied = false
    @ObservationIgnored private var limit: (reached: Bool, resets: Date?) = (false, nil)
    @ObservationIgnored private var error = ""
    /// The mode the process was started in, until it says which one it is in.
    @ObservationIgnored private var asked: RunMode?
    /// Changes of the mode Claude Code hasn't answered yet, by request.
    @ObservationIgnored private var changes: [String: RunMode] = [:]
    @ObservationIgnored private var changeCount = 0

    /// What `deny` tells Claude; a session read again knows the step by it.
    static let denial = "The user said no to this in Recorder. Don’t try it again in the same way; find another way or ask."

    static let keepPlanning = "The user wants to keep planning and hasn’t approved this plan. Stay in plan mode."

    // MARK: The process

    static func arguments(resuming: Bool, session: String, mode: RunMode) -> [String] {
        ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--permission-mode", mode.rawValue,
         "--permission-prompt-tool", "stdio", resuming ? "--resume" : "--session-id", session]
    }

    /// Starts Claude Code; `message` is sent right away. False when it can't start.
    func start(_ claude: ClaudeCode, resuming: Bool, session: String, mode: RunMode, message: String?, in project: String) -> Bool {
        guard !isRunning else { return false }
        self.project = project
        denied = false
        error = ""
        limit = (false, nil)
        asked = mode
        changes = [:]
        let process = ClaudeProcess()
        do { try process.run(claude, Self.arguments(resuming: resuming, session: session, mode: mode), in: project) } catch { return false }
        self.process = process
        isRunning = true
        Task { [weak self] in
            for await line in process.lines {
                guard let self, self.process === process else { continue }
                if !process.isStopping { consume(line) }
            }
            self?.ended(process)
        }
        if let message { write(message) }
        return true
    }

    func stop() {
        requests = []
        answers = []
        places = [:]
        process?.stop()
    }

    /// Returns once the process is gone.
    func ended() async {
        while isRunning { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func ended(_ process: ClaudeProcess) {
        guard self.process === process else { return }
        self.process = nil
        isRunning = false
        places = [:]
        requests = []
        answers = []
        if !process.isStopping { onEvent(.problem(.crashed)) }
    }

    // MARK: What the user does

    /// A message the user typed.
    func send(_ text: String) {
        add(.user(text))
        write(text)
    }

    /// Shown, but sent by the start of a process.
    func show(_ text: String) { add(.user(text)) }

    private func write(_ text: String) {
        denied = false
        process?.write(["type": "user", "message": ["role": "user", "content": text]])
        if requests.isEmpty { onEvent(.state(.working)) }
    }

    func allow(_ id: String, _ answer: Answer = .once) {
        guard let request = requests.first(where: { $0.id == id }) else { return }
        var reply: [String: Any] = ["behavior": "allow", "updatedInput": request.input]
        switch answer {
        case .once: break
        // Edits inside the project, until this process ends. Not `acceptEdits`, which lets some commands through as well.
        case .wholeRun:
            reply["updatedPermissions"] = [["type": "addRules", "rules": [["toolName": "Edit", "ruleContent": "./**"]], "behavior": "allow",
                                            "destination": "session"]]
        case .always: reply["updatedPermissions"] = request.always
        case let .goOn(mode): reply["updatedPermissions"] = [["type": "setMode", "mode": mode.name, "destination": "session"]]
        }
        respond(request, reply)
    }

    func deny(_ id: String) {
        guard let request = requests.first(where: { $0.id == id }) else { return }
        denied = true
        respond(request, ["behavior": "deny", "message": Self.denial])
    }

    /// The plan stays a plan; `words` are what the user typed about it.
    func keepPlanning(_ id: String, _ words: String = "") {
        guard let request = requests.first(where: { $0.id == id }) else { return }
        if !words.isEmpty { add(.user(words)) }
        respond(request, ["behavior": "deny", "message": Self.keepPlanning + (words.isEmpty ? " Ask what they would like to change." : " They say: " + words)])
    }

    /// Asks Claude Code to go on in another mode; `onEvent` hears whether it does.
    func change(to mode: RunMode) {
        changeCount += 1
        let id = "mode-\(changeCount)"
        changes[id] = mode
        process?.write(["type": "control_request", "request_id": id, "request": ["subtype": "set_permission_mode", "mode": mode.name]])
    }

    /// The next answer to the first request's questions; the last one sends them all.
    func answer(_ text: String) {
        guard let request = requests.first, case let .question(questions) = request.kind, answers.count < questions.count else { return }
        answers.append(text)
        guard answers.count == questions.count else { return }
        var input = request.input
        input["answers"] = Dictionary(zip(questions.map(\.text), answers), uniquingKeysWith: { $1 })
        respond(request, ["behavior": "allow", "updatedInput": input])
    }

    private func respond(_ request: Request, _ reply: [String: Any]) {
        requests.removeAll { $0.id == request.id }
        answers = []
        process?.write(["type": "control_response", "response": ["subtype": "success", "request_id": request.id, "response": reply]])
        if requests.isEmpty { onEvent(.state(.working)) }
    }

    /// The line with the spinner.
    var activity: String {
        if let place = places.values.max(), case let .step(step) = entries[place].kind { return step.activity }
        return denied ? "Claude is looking for another way…" : "Claude is thinking…"
    }

    /// Files Claude edited, by name, each once.
    var editedFiles: [String] {
        var names: [String] = []
        for case let .step(step) in entries.map(\.kind) where !step.isRunning && !step.diff.isEmpty {
            if let path = step.path, case let name = (path as NSString).lastPathComponent, !names.contains(name) { names.append(name) }
        }
        return names
    }

    // MARK: Read again

    /// Claude Code's own file of a session. Recorder keeps no copy of what was said.
    nonisolated static func file(of session: String) -> URL? {
        let folder = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        // The project's folder in there has a name of Claude Code's making, so look for the session in each.
        let projects = try? FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("projects"), includingPropertiesForKeys: nil)
        return projects?.map { $0.appendingPathComponent(session + ".jsonl") }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    nonisolated static func read(_ file: URL) -> [ClaudeProcess.Line] {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return [] }
        return data.split(separator: 10).map(ClaudeProcess.parse)
    }

    /// The log of a session that ran elsewhere: in the Terminal view, or before the app was started again. `command` began it.
    func replay(_ lines: [ClaudeProcess.Line], command: String, project: String) {
        self.project = project
        for json in lines.compactMap(\.json) where !Self.isAside(json) && json["isMeta"] as? Bool != true && json["isCompactSummary"] as? Bool != true {
            switch json["type"] as? String {
            case "assistant":
                // "<synthetic>" is Claude Code filling in for Claude after an interruption or an error.
                if (json["message"] as? [String: Any])?["model"] as? String != "<synthetic>", json["error"] == nil { Self.blocks(json).forEach(show) }
            case "user":
                results(json)
                let content = (json["message"] as? [String: Any])?["content"]
                for text in (content as? String).map({ [$0] }) ?? Self.blocks(json).compactMap({ $0["text"] as? String }) {
                    // Tags are what Claude Code puts in itself, a slash command among it.
                    if !text.hasPrefix("<"), !text.hasPrefix("[Request interrupted"), text != command, text != "Continue." { add(.user(text)) }
                }
            default: break
            }
        }
        places = [:]
    }

    // MARK: What Claude Code says

    /// One line of the stream; nil for one that isn't JSON.
    func consume(_ line: ClaudeProcess.Line) {
        guard let json = line.json, let type = json["type"] as? String else { return unreadable("not JSON") }
        switch type {
        case "assistant": assistant(json)
        case "user": results(json)
        case "rate_limit_event":
            let info = json["rate_limit_info"] as? [String: Any]
            limit = (info?["status"] as? String == "rejected", (info?["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) })
        case "control_request": ask(json)
        case "control_cancel_request":
            requests.removeAll { $0.id == json["request_id"] as? String }
            answers = []
        case "result": result(json)
        case "system": if let name = json["permissionMode"] as? String { reported(name, atStart: json["subtype"] as? String == "init") }
        case "control_response":
            let response = json["response"] as? [String: Any]
            guard let mode = (response?["request_id"] as? String).flatMap({ changes.removeValue(forKey: $0) }) else { break }
            if response?["subtype"] as? String == "success" {
                asked = nil
                onEvent(.mode(mode, picked: true))
            } else {
                // "Cannot set permission mode to auto: auto mode disabled by settings"
                let why = response?["error"] as? String ?? ""
                onEvent(.refused(mode, why.range(of: ": ").map { String(why[$0.upperBound...]) } ?? why))
            }
        default: break // kinds added later
        }
    }

    /// The mode Claude Code is in. One it was started in and can't use, it replaces with another without a word.
    private func reported(_ name: String, atStart: Bool) {
        guard let mode = RunMode(reported: name) else { return unreadable("the mode \(name)") }
        let wanted = asked
        asked = nil
        guard atStart, let wanted, wanted != mode else { return onEvent(.mode(mode, picked: false)) }
        // Manual asks about all that these two wouldn't; anything else could do more than the user chose.
        guard mode == .manual, wanted == .acceptEdits || wanted == .auto else { return onEvent(.problem(.refused(wanted))) }
        onEvent(.mode(mode, picked: false))
        onEvent(.refused(wanted, ""))
    }

    private func unreadable(_ why: String) {
        log.error("Claude Code's stream can't be read: \(why, privacy: .public)")
        onEvent(.problem(.unreadable))
    }

    private func assistant(_ json: [String: Any]) {
        guard !Self.isAside(json) else { return }
        let blocks = Self.blocks(json)
        // An answer from the API that is an error; the result that follows ends the turn.
        if let kind = json["error"] as? String {
            error = kind
            return
        }
        onEvent(.began)
        if requests.isEmpty { onEvent(.state(.working)) }
        for block in blocks { show(block) }
    }

    private func show(_ block: [String: Any]) {
        switch block["type"] as? String {
        case "text":
            let text = (block["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { add(.claude(text)) }
        case "tool_use":
            if let id = block["id"] as? String, let name = block["name"] as? String { use(id, name, block["input"] as? [String: Any] ?? [:]) }
        default: break
        }
    }

    private func results(_ json: [String: Any]) {
        guard !Self.isAside(json) else { return }
        for block in Self.blocks(json) where block["type"] as? String == "tool_result" {
            if let id = block["tool_use_id"] as? String { finish(id, block, json["tool_use_result"] ?? json["toolUseResult"]) }
        }
    }

    private func result(_ json: [String: Any]) {
        requests = []
        answers = []
        guard json["is_error"] as? Bool == true else { return onEvent(.state(.done)) }
        if error == "authentication_failed" {
            onEvent(.problem(.signedOut))
        } else if error == "rate_limit" || limit.reached {
            onEvent(.problem(.usageLimit(limit.resets)))
        } else {
            onEvent(.problem(.failed(json["result"] as? String ?? "")))
        }
    }

    private func ask(_ json: [String: Any]) {
        guard let id = json["request_id"] as? String, let request = json["request"] as? [String: Any],
              request["subtype"] as? String == "can_use_tool", let name = request["tool_name"] as? String,
              let input = request["input"] as? [String: Any], let kind = Self.kind(name, input, request["description"] as? String, project: project)
        else { return unreadable("an unknown request") } // it would wait forever
        // Only rules kept with the project; the others it suggests would allow more than the button says.
        let always = (request["permission_suggestions"] as? [[String: Any]] ?? []).filter {
            $0["type"] as? String == "addRules" && $0["behavior"] as? String == "allow"
                && ["localSettings", "projectSettings"].contains($0["destination"] as? String)
        }
        let rules = always.flatMap { $0["rules"] as? [[String: Any]] ?? [] }.map { rule in
            (rule["toolName"] as? String ?? "") + ((rule["ruleContent"] as? String).map { "(\($0))" } ?? "")
        }
        requests.append(Request(id: id, kind: kind, rules: rules, input: input, always: always))
        onEvent(.state(.needsInput))
    }

    static func kind(_ name: String, _ input: [String: Any], _ why: String?, project: String) -> Request.Kind? {
        switch name {
        case "AskUserQuestion":
            let questions = (input["questions"] as? [[String: Any]] ?? []).compactMap { q -> Question? in
                guard let text = q["question"] as? String else { return nil }
                let options = (q["options"] as? [[String: Any]] ?? []).compactMap { o in
                    (o["label"] as? String).map { Question.Option(label: $0, description: o["description"] as? String ?? "") }
                }
                return Question(text: text, options: options, takesSeveral: q["multiSelect"] as? Bool == true)
            }
            return questions.isEmpty ? nil : .question(questions)
        case "Bash":
            return (input["command"] as? String).map {
                .command($0, why: input["description"] as? String ?? why ?? "", notes: [
                    input["dangerouslyDisableSandbox"] as? Bool == true ? "It runs outside Claude Code’s sandbox." : nil,
                    input["run_in_background"] as? Bool == true ? "It keeps running in the background." : nil,
                ].compactMap(\.self))
            }
        case "ExitPlanMode": return (input["plan"] as? String).map { .plan($0) }
        case "Edit", "MultiEdit", "Write":
            guard let path = input["file_path"] as? String else { return nil }
            return .edit(path: relative(path, to: project), diff: preview(name, input), inProject: isInside(path, project),
                         everywhere: input["replace_all"] as? Bool == true)
        default:
            let data = try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            return .tool(name: toolName(name), input: String(decoding: data ?? Data(), as: UTF8.self))
        }
    }

    // MARK: Steps

    /// "mcp__plugin_recorder_recorder__get_recording" → "get_recording".
    private static func toolName(_ name: String) -> String { name.hasPrefix("mcp__") ? name.components(separatedBy: "__").last! : name }

    private func use(_ id: String, _ tool: String, _ input: [String: Any]) {
        let path = (input["file_path"] ?? input["notebook_path"] ?? input["path"]) as? String
        let file = path.map { ($0 as NSString).lastPathComponent } ?? ""
        let marks = (input["marks"] as? [Int] ?? []).map(String.init)
        var step: Step
        switch Self.toolName(tool) {
        case "ToolSearch": return // Claude Code looking up its own tools
        // The plan's own file, among Claude Code's; the plan itself is asked about.
        case "Write" where Self.isPlan(path, project), "Edit" where Self.isPlan(path, project), "MultiEdit" where Self.isPlan(path, project): return
        case "ExitPlanMode": step = Step(icon: "list.bullet.clipboard", title: "You approved the plan", activity: "Claude has a plan…")
        case "Read", "Grep", "Glob", "LS": return look(id, tool, path, input)
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            step = Step(icon: "pencil", title: "Edited \(file)", activity: "Editing \(file)…", path: path.map { Self.relative($0, to: project) })
        case "Bash":
            let command = (input["command"] as? String ?? "").split(separator: "\n").first.map(String.init) ?? ""
            step = Step(icon: "terminal", title: "Ran \(command)", activity: "Running \(command)…")
        case "get_recording":
            step = Step(icon: "play.rectangle", title: "Watched the recording", activity: "Watching the recording…")
            if !marks.isEmpty { step.note = (marks.count == 1 ? "mark " : "marks ") + marks.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))) }
        case "get_meeting": step = Step(icon: "person.2", title: "Read the meeting", activity: "Reading the meeting…")
        case "mark_recording_done":
            let undone = input["done"] as? Bool == false
            step = Step(icon: "checkmark", title: "Mark" + (marks.count == 1 ? " " : "s ") + marks.joined(separator: ", ") + (undone ? " not done" : " done"),
                        activity: "Marking what is done…")
        case "AskUserQuestion":
            let question = (input["questions"] as? [[String: Any]])?.first?["question"] as? String ?? ""
            step = Step(icon: "questionmark.circle", title: "You answered", note: question, activity: "Claude has a question…")
        case "Skill": step = Step(icon: "book", title: "Read its instructions", note: input["skill"] as? String ?? "", activity: "Reading its instructions…")
        case "WebSearch": step = Step(icon: "globe", title: "Searched the web", note: input["query"] as? String ?? "", activity: "Searching the web…")
        case "WebFetch": step = Step(icon: "globe", title: "Read a web page", note: input["url"] as? String ?? "", activity: "Reading a web page…")
        case let name:
            step = Step(icon: "wrench.and.screwdriver", title: "Used \(name)", note: input["description"] as? String ?? "", activity: "Using \(name)…")
        }
        places[id] = add(.step(step))
    }

    /// Reading and searching share a line as long as nothing else comes between.
    private func look(_ id: String, _ tool: String, _ path: String?, _ input: [String: Any]) {
        let isRead = tool == "Read", what = isRead ? path.map { Self.relative($0, to: project) } ?? "" : "“\(input["pattern"] as? String ?? "")”"
        if let last = entries.indices.last, case var .step(step) = entries[last].kind, step.reads != nil {
            step.reads! += isRead ? 1 : 0
            step.searched = step.searched || !isRead
            step.output += "\n" + what
            step.isRunning = true
            title(&step)
            entries[last].kind = .step(step)
            places[id] = last
        } else {
            var step = Step(icon: "magnifyingglass", title: "", output: what, reads: isRead ? 1 : 0, searched: !isRead)
            title(&step)
            places[id] = add(.step(step))
        }
    }

    private func title(_ step: inout Step) {
        let n = step.reads ?? 0, files = n == 1 ? "1 file" : "\(n) files"
        step.activity = step.searched ? "Searching the project…" : "Reading…"
        step.title = step.searched ? "Searched the project" : n == 1 ? "Read \((step.output as NSString).lastPathComponent)" : "Read \(files)"
        step.note = step.searched && n > 0 ? "read \(files)" : ""
    }

    private func finish(_ id: String, _ block: [String: Any], _ extra: Any?) {
        guard let place = places.removeValue(forKey: id), case var .step(step) = entries[place].kind else { return }
        let content = block["content"] as? [[String: Any]] ?? []
        let text = block["content"] as? String ?? content.compactMap { $0["text"] as? String }.joined(separator: "\n")
        let more = extra as? [String: Any] ?? [:], failed = block["is_error"] as? Bool == true
        step.isRunning = places.values.contains(place)
        if step.icon == "list.bullet.clipboard" {
            if failed { step.title = "You kept planning" } else { step.output = more["plan"] as? String ?? "" }
        } else if failed, text.contains("denied because Claude Code is running in don't ask mode") {
            step.title = "Not allowed: " + (step.path ?? step.title.replacingOccurrences(of: "Ran ", with: ""))
            step.icon = "xmark.circle"
        } else if text.contains(Self.denial) || extra as? String == "User rejected tool use" {
            step.title = step.path != nil ? "You denied the edit to \((step.path! as NSString).lastPathComponent)"
                : step.icon == "questionmark.circle" ? "You didn’t answer" : "You denied: " + step.title.replacingOccurrences(of: "Ran ", with: "")
            step.icon = "xmark.circle"
        } else if step.path != nil {
            if failed {
                step.title = "Couldn’t edit \((step.path! as NSString).lastPathComponent)"
                step.output = text
            } else { step.diff = Self.diff(more) }
        } else if step.icon == "terminal" {
            step.output = text == "(Bash completed with no output)" ? "" : text
            step.note = Self.tests(text) ?? (failed ? "failed" : "")
        } else if step.title == "Watched the recording" {
            let frames = content.count { $0["type"] as? String == "image" }
            step.note = [frames == 0 ? "" : frames == 1 ? "1 frame" : "\(frames) frames", step.note].filter { !$0.isEmpty }.joined(separator: " · ")
        } else if step.icon == "questionmark.circle" {
            let given = more["answers"] as? [String: Any] ?? [:]
            let texts = (more["questions"] as? [[String: Any]] ?? []).compactMap { ($0["question"] as? String).flatMap { given[$0] as? String } }
            step.title = "You answered: " + texts.joined(separator: ", ")
        } else if step.reads == nil, step.icon != "checkmark", step.icon != "book" {
            step.output = text
        }
        if failed, step.note.isEmpty, !["xmark.circle", "list.bullet.clipboard"].contains(step.icon), step.path == nil { step.note = "failed" }
        step.output = String(step.output.prefix(20_000))
        entries[place].kind = .step(step)
    }

    @discardableResult
    private func add(_ kind: Entry.Kind) -> Int {
        entries.append(Entry(id: entries.count, kind: kind))
        return entries.count - 1
    }

    // MARK: Parts

    /// A helper agent's own messages; only what it asks is shown.
    private static func isAside(_ json: [String: Any]) -> Bool { json["parent_tool_use_id"] is String || json["isSidechain"] as? Bool == true }

    private static func blocks(_ json: [String: Any]) -> [[String: Any]] {
        (json["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
    }

    /// "1 failed, 41 passed", as test runners sum up.
    static func tests(_ output: String) -> String? {
        let found = ["failed", "passed"].compactMap { word in
            output.matches(of: try! Regex(#"\b[1-9][0-9]* "# + word)).last.map { String(output[$0.range]) }
        }
        return found.isEmpty ? nil : found.joined(separator: ", ")
    }

    /// Where `path` leads, links followed: what of it exists, then the rest. Nil when that can't be told: a link to nothing,
    /// or a way back up, which leads elsewhere when it follows a link.
    private static func real(_ path: String) -> String? {
        var parts = path.split(separator: "/"), rest: [Substring] = []
        guard path.hasPrefix("/"), !parts.contains("..") else { return nil }
        while true {
            let known = "/" + parts.joined(separator: "/")
            if let found = realpath(known, nil) {
                defer { free(found) }
                return ([String(cString: found)] + rest.map(String.init)).joined(separator: "/")
            }
            var info = stat()
            guard errno == ENOENT, lstat(known, &info) != 0, let last = parts.popLast() else { return nil }
            rest.insert(last, at: 0)
        }
    }

    /// The plan's own file, which plan mode keeps with Claude Code's.
    private static func isPlan(_ path: String?, _ project: String) -> Bool {
        path?.contains("/.claude/plans/") == true && !isInside(path!, project)
    }

    private static func isInside(_ path: String, _ project: String) -> Bool {
        guard let path = real(path), let project = real(project) else { return false }
        return path.hasPrefix(project + "/")
    }

    static func relative(_ path: String, to project: String) -> String {
        for root in [project, "/private" + project] where path.hasPrefix(root + "/") { return String(path.dropFirst(root.count + 1)) }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    /// What an edit did, from its result.
    private static func diff(_ result: [String: Any]) -> [DiffLine] {
        let hunks = result["structuredPatch"] as? [[String: Any]] ?? []
        if hunks.isEmpty { return lines(result["content"] as? String ?? "").map { DiffLine(kind: .added, text: $0) } }
        return hunks.flatMap { RunChanges.hunks("@@\n" + ($0["lines"] as? [String] ?? []).joined(separator: "\n")) }
    }

    /// What an edit would do, from its request.
    static func preview(_ tool: String, _ input: [String: Any]) -> [DiffLine] {
        if tool == "Write" {
            let old = (input["file_path"] as? String).flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
            return compare(old, input["content"] as? String ?? "")
        }
        return (input["edits"] as? [[String: Any]] ?? [input]).flatMap {
            compare($0["old_string"] as? String ?? "", $0["new_string"] as? String ?? "")
        }
    }

    static func compare(_ old: String, _ new: String) -> [DiffLine] {
        let a = lines(old), b = lines(new)
        // ponytail: Swift's difference slows down with the number of changes, so two big texts are shown whole, one after the other.
        guard a.count + b.count < 3000 else { return a.map { DiffLine(kind: .removed, text: $0) } + b.map { DiffLine(kind: .added, text: $0) } }
        var gone = Set<Int>(), came = Set<Int>()
        for change in b.difference(from: a) {
            switch change {
            case let .remove(i, _, _): gone.insert(i)
            case let .insert(i, _, _): came.insert(i)
            }
        }
        var out: [DiffLine] = [], i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, gone.contains(i) { out.append(.init(kind: .removed, text: a[i])); i += 1 }
            else if j < b.count, came.contains(j) { out.append(.init(kind: .added, text: b[j])); j += 1 }
            else { out.append(.init(kind: .same, text: a[i])); i += 1; j += 1 }
        }
        return out
    }

    private static func lines(_ text: String) -> [String] {
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// Characters that don't show, or turn the text around them, written out: a request has to look like what it does.
    nonisolated static func visible(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for c in text.unicodeScalars {
            switch c.properties.generalCategory {
            case .control where c != "\n" && c != "\t", .format, .lineSeparator, .paragraphSeparator, .privateUse:
                out.append(contentsOf: "\\u{\(String(c.value, radix: 16, uppercase: true))}".unicodeScalars)
            default: out.append(c)
            }
        }
        return String(out)
    }
}

/// `claude -p` with JSON lines in and out.
final class ClaudeProcess: @unchecked Sendable { // `process` and `input` are set once, before anything else runs
    /// A parsed line; nil when it isn't JSON.
    struct Line: @unchecked Sendable { let json: [String: Any]? }

    let lines: AsyncStream<Line>
    private let out: AsyncStream<Line>.Continuation
    private let process = Process()
    private let input = Pipe()
    private let writing = DispatchQueue(label: "recorder.claude.input")
    @MainActor private(set) var isStopping = false

    init() { (lines, out) = AsyncStream.makeStream() }

    static func parse(_ data: Data) -> Line { Line(json: (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) }

    @MainActor
    func run(_ claude: ClaudeCode, _ args: [String], in project: String) throws {
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: claude.path)
        process.arguments = args
        process.environment = claude.environment()
        process.currentDirectoryURL = URL(fileURLWithPath: project, isDirectory: true)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Writing to one that is gone is an error, not the end of the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        nonisolated(unsafe) var rest = Data() // only the handler touches it
        let out = out
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { return handle.readabilityHandler = nil }
            var chunk = data[...]
            while let end = chunk.firstIndex(of: 10) {
                rest.append(chunk[..<end])
                if !rest.isEmpty { out.yield(Self.parse(rest)) }
                rest = Data()
                chunk = chunk[(end + 1)...]
            }
            rest.append(chunk)
        }
        process.terminationHandler = { _ in
            // What it said last may still be in the pipe; something it started may keep that open for good.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
                output.fileHandleForReading.readabilityHandler = nil
                out.finish()
            }
        }
        try process.run()
    }

    func write(_ json: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: json, options: .withoutEscapingSlashes) else { return }
        data.append(10)
        writing.async { [input, data] in
            do { try input.fileHandleForWriting.write(contentsOf: data) } catch { log.error("Claude Code takes no more input") }
        }
    }

    /// SIGTERM, and SIGKILL when that isn't enough.
    @MainActor
    func stop() {
        guard !isStopping, process.isRunning else { return }
        isStopping = true
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [process] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}
