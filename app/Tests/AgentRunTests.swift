import SwiftUI
import XCTest
@testable import Recorder

/// A `claude` of the tests' own: it writes down how it was called and what it was sent, and says what the test tells it to.
/// The real one never starts.
@MainActor
final class FakeClaude {
    let dir: URL
    let store: ProjectStore
    let runs: AgentRuns
    private(set) var opened: [URL] = []
    private(set) var attention: [String] = []

    /// `projects` are folder names; spaces and `'` are fine.
    init(_ base: URL, projects names: [String] = ["it's a shop"]) throws {
        dir = base.appendingPathComponent("fake")
        try FileManager.default.createDirectory(at: base.appendingPathComponent("agent"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        dir=$(dirname "$0")
        if [ "$1" = agents ]; then cat "$dir/agents.json"; exit; fi
        { echo "cwd=$(pwd -P)"; echo "path=$PATH"; for a in "$@"; do echo "arg=$a"; done; } >> "$dir/calls"
        if [ "$1" = -p ]; then
          # The replay: "<" waits for a line from Recorder, "exit" ends the program, anything else is said.
          while IFS= read -r line <&3; do
            case "$line" in
              "<") IFS= read -r got || exit 0; printf '%s\\n' "$got" >> "$dir/sent" ;;
              exit) exit 1 ;;
              *) printf '%s\\n' "$line" ;;
            esac
          done 3< "$dir/replay"
          while IFS= read -r got; do printf '%s\\n' "$got" >> "$dir/sent"; done
          exit
        fi
        [ -e "$dir/exit" ] && exit 0
        echo "Hello from Claude Code"
        exec cat > "$dir/typed"
        """
        try script.write(to: dir.appendingPathComponent("claude"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.appendingPathComponent("claude").path)
        try "[]".write(to: dir.appendingPathComponent("agents.json"), atomically: true, encoding: .utf8)
        store = ProjectStore(file: base.appendingPathComponent("projects.json"),
                             agent: AgentMonitor(dir: base.appendingPathComponent("agent"), isAlive: { _ in true }))
        for name in names {
            let url = base.appendingPathComponent("work/" + name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            store.add(url.path)
        }
        runs = Self.runs(base, store)
        set(runs)
    }

    static func runs(_ base: URL, _ store: ProjectStore) -> AgentRuns {
        let runs = AgentRuns(file: base.appendingPathComponent("runs.json"), projects: store, defaults: defaults(base))
        runs.sessionFile = { _ in nil } // never the user's own sessions
        return runs
    }

    static func defaults(_ base: URL) -> UserDefaults { UserDefaults(suiteName: base.appendingPathComponent("preferences").path)! }

    /// What `claude -p` says from its next start on; "/work/it's a shop" in it becomes the first project.
    func replay(_ lines: [String]) throws {
        let text = lines.joined(separator: "\n").replacingOccurrences(of: "/work/it's a shop", with: path())
        try (text + "\n").write(to: dir.appendingPathComponent("replay"), atomically: true, encoding: .utf8)
    }

    /// A recording of the real `claude -p`, without what is private in it.
    static func recorded(_ name: String) throws -> [String] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/claude-\(name).jsonl")
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    /// What Recorder wrote to it.
    var sent: [[String: Any]] {
        file("sent").split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    /// The replies to its requests.
    var replies: [[String: Any]] { sent.compactMap { ($0["response"] as? [String: Any])?["response"] as? [String: Any] } }
    var messages: [String] { sent.compactMap { ($0["message"] as? [String: Any])?["content"] as? String } }

    func set(_ runs: AgentRuns) {
        let claude = ClaudeCode(path: dir.appendingPathComponent("claude").path, searchPath: "/usr/bin:/bin:/opt/test path")
        runs.find = { claude }
        runs.pollEvery = 0.1
        runs.title = { "Title of \($0)" }
        runs.openScript = { [weak self] in self?.opened.append($0) }
        runs.onAttention = { [weak self] in self?.attention.append("\($0.item) \($0.state.rawValue)") }
    }

    func path(_ i: Int = 0) -> String { store.projects.sorted { $0.name < $1.name }[i].path }
    func file(_ name: String) -> String { (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    /// Each start: folder, PATH and arguments.
    var calls: [[String]] {
        file("calls").components(separatedBy: "cwd=").dropFirst().map { call in
            var lines = call.split(separator: "\n").map(String.init)
            lines[1] = String(lines[1].dropFirst(5))
            return lines.enumerated().map { $0.offset < 2 ? $0.element : String($0.element.dropFirst(4)) }
        }
    }

    /// What `claude agents --json` says from now on.
    func say(_ states: [(session: String, status: String?)]) throws {
        let entries = states.map { ["pid": 1, "sessionId": $0.session, "status": $0.status as Any? ?? NSNull()] as [String: Any] }
        try JSONSerialization.data(withJSONObject: entries).write(to: dir.appendingPathComponent("agents.json"), options: .atomic)
    }
}

@MainActor
func waitUntil(_ what: String, seconds: Double = 8, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
    let end = Date.now.addingTimeInterval(seconds)
    while !condition() {
        if Date.now > end { XCTFail("timed out: \(what)", file: file, line: line); throw CancellationError() }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// Spec 021, tasks 7 and 8: starting, stopping and continuing Claude Code, its states, and what is kept.
@MainActor
final class AgentRunTests: XCTestCase {
    var base: URL!
    var fake: FakeClaude!
    var runs: AgentRuns { fake.runs }

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        fake = try FakeClaude(base, projects: ["it's a shop", "other"])
        FakeClaude.defaults(base).set("terminal", forKey: AgentRuns.viewKey)
    }

    override func tearDown() async throws {
        await fake.runs.stopAll()
        try? FileManager.default.removeItem(at: base)
    }

    /// As `pwd` says it.
    func real(_ path: String) -> String { path.hasPrefix("/var/") ? "/private" + path : path }

    /// Item "A" started in the first project and working.
    @discardableResult
    func started(_ item: String = "A", in i: Int = 0) async throws -> AgentRun {
        let n = fake.calls.count
        runs.start(item, in: fake.path(i), command: "/recorder:last \(item) 2 3")
        let run = try XCTUnwrap(runs.run(of: item))
        try await waitUntil("claude started") { self.fake.calls.count > n }
        try fake.say([(run.record.session, "busy")])
        try await waitUntil("listed") { run.record.began }
        return run
    }

    func testStartRunsClaudeInTheProjectWithTheCommandAndAsksForEverything() async throws {
        let run = try await started()
        let call = fake.calls[0]
        XCTAssertEqual(call[0], real(fake.path()))
        XCTAssertEqual(call[1], "/usr/bin:/bin:/opt/test path", "the login shell's PATH")
        XCTAssertEqual(Array(call[2...]), ["--session-id", run.record.session, "--permission-mode", "manual", "--settings", #"{"theme":"auto"}"#,
                                           "/recorder:last A 2 3"])
        XCTAssertEqual(run.state, .working)
        XCTAssertTrue(run.isOpen)
        XCTAssertEqual(fake.file("typed"), "", "Recorder types nothing by itself")
        XCTAssertFalse(call.contains { $0.contains("dangerously") || $0.contains("bypass") })
    }

    func testStatesFollowClaudeCodeAndAskForAttention() async throws {
        let run = try await started()
        XCTAssertEqual(runs.headline, "Claude is working in it's a shop")
        try fake.say([(run.record.session, "waiting")])
        try await waitUntil("needs input") { run.state == .needsInput }
        XCTAssertEqual(runs.headline, "Claude needs your input")
        XCTAssertTrue(runs.isLive("A"))
        try fake.say([(run.record.session, "busy")])
        try await waitUntil("working again") { run.state == .working }
        try fake.say([(run.record.session, "idle")])
        try await waitUntil("done") { run.state == .done }
        XCTAssertNil(runs.headline)
        XCTAssertNotNil(run.record.endedAt)
        XCTAssertEqual(fake.attention, ["A needsInput", "A done"])
        XCTAssertTrue(run.terminal?.isRunning == true, "it can be asked for more")
    }

    func testWhatClaudeAgentsMeans() throws {
        let list = try XCTUnwrap(ClaudeSession.parse(Data(#"""
        [{"pid":1,"cwd":"/w","kind":"interactive","startedAt":1798106926000,"sessionId":"a","name":"x","status":"busy"},
         {"pid":2,"cwd":"/w","kind":"interactive","startedAt":1798106926000,"sessionId":"b","name":"x","status":"waiting","waitingFor":"permission prompt"},
         {"pid":3,"cwd":"/w","kind":"interactive","startedAt":1798106926000,"sessionId":"c","name":"x","status":"idle"},
         {"pid":4,"cwd":"/w","kind":"interactive","startedAt":1798106926000,"sessionId":"d"}]
        """#.utf8)))
        func state(_ i: Int?, listed: Bool = true, busy: Bool = true, _ seconds: Double = 10) -> RunState? {
            AgentTerminal.state(i.map { list[$0] }, wasListed: listed, wasBusy: busy, seconds: seconds)
        }
        XCTAssertEqual(state(0), .working)
        XCTAssertEqual(state(1), .needsInput)
        XCTAssertEqual(state(2), .done)
        XCTAssertNil(state(2, busy: false), "idle before it took its command isn't done")
        XCTAssertEqual(state(2, busy: false, 30), .done)
        XCTAssertNil(state(3), "no status yet")
        XCTAssertNil(state(nil), "gone from the list for a moment")
        XCTAssertNil(state(nil, listed: false, busy: false, 1))
        XCTAssertEqual(state(nil, listed: false, busy: false, 6), .needsInput, "its trust or sign-in question")
        XCTAssertNil(ClaudeSession.parse(Data("Error".utf8)))
    }

    func testStopAndContinueKeepTheSession() async throws {
        let run = try await started(), session = run.record.session
        runs.stop("A")
        XCTAssertEqual(run.state, .stopped)
        try await waitUntil("ended") { run.terminal?.isRunning == false }
        try fake.say([])
        runs.resume("A")
        try await waitUntil("continued") { self.fake.calls.count == 2 }
        XCTAssertEqual(Array(fake.calls[1][2...]), ["--resume", session, "--permission-mode", "manual", "--settings", #"{"theme":"auto"}"#, "Continue."])
        XCTAssertEqual(run.state, .working)
        XCTAssertTrue(runs.run(of: "A") === run, "the text stays")
    }

    func testARunThatEndsByItselfIsStopped() async throws {
        let run = try await started()
        kill(run.terminal!.view.process.shellPid, SIGTERM)
        try await waitUntil("stopped") { run.state == .stopped }
        XCTAssertEqual(fake.attention, [])
    }

    func testAStopWhileItIsStartingStartsNothing() async throws {
        runs.start("A", in: fake.path(), command: "/recorder:last A")
        runs.stop("A")
        try await settle(1)
        XCTAssertEqual(fake.calls.count, 0)
        XCTAssertEqual(runs.run(of: "A")?.state, .stopped)
        runs.resume("A")
        try await waitUntil("started over") { self.fake.calls.count == 1 }
        XCTAssertEqual(fake.calls[0][2], "--session-id", "there is no session to resume")
        XCTAssertEqual(fake.calls[0].last, "/recorder:last A")
    }

    func testOneRunPerItemAndTwoInOneProjectAsk() async throws {
        let run = try await started()
        runs.start("A", in: fake.path(), command: "/recorder:last A")
        XCTAssertTrue(runs.run(of: "A") === run, "it is already working")
        try await started("C", in: 1)
        XCTAssertNil(runs.questions["C"], "another project")

        runs.start("B", in: fake.path(), command: "/recorder:last B")
        guard case let .busy(_, other)? = runs.questions["B"] else { return XCTFail("didn't ask") }
        XCTAssertEqual(other, "Title of A")
        XCTAssertNil(runs.run(of: "B"))
        runs.answer("B", yes: false)
        XCTAssertNil(runs.questions["B"])
        try await settle(0.3)
        XCTAssertEqual(fake.calls.count, 2, "Cancel starts nothing")
        runs.start("B", in: fake.path(), command: "/recorder:last B")
        runs.answer("B", yes: true)
        try await waitUntil("B started") { self.fake.calls.count == 3 }
    }

    func testAfterARelaunchALiveRunIsStoppedAndCanContinue() async throws {
        let session = try await started().record.session
        let kept = FakeClaude.runs(base, fake.store)
        XCTAssertEqual(kept.run(of: "A")?.state, .stopped)
        XCTAssertEqual(kept.run(of: "A")?.record.session, session)
        XCTAssertEqual(kept.run(of: "A")?.record.project, fake.path())
        await runs.stopAll()
        try fake.say([])
        fake.set(kept)
        kept.resume("A")
        try await waitUntil("continued") { self.fake.calls.count == 2 }
        XCTAssertEqual(Array(fake.calls[1][2...3]), ["--resume", session])
        await kept.stopAll()
    }

    func testRunsFileHoldsNoTranscript() async throws {
        try await started()
        let text = try String(contentsOf: base.appendingPathComponent("runs.json"), encoding: .utf8)
        XCTAssertTrue(text.contains("/recorder:last A 2 3"))
        XCTAssertFalse(text.contains("Hello from Claude Code"))
    }

    func testOpenInTerminalAppEndsOursAndCarriesTheSessionOn() async throws {
        let run = try await started()
        runs.openInTerminalApp("A")
        try await waitUntil("script opened") { self.fake.opened.count == 1 }
        XCTAssertFalse(run.terminal!.isRunning, "only one can run a session")
        XCTAssertEqual(run.record.status, "Moved to Terminal")
        let script = try String(contentsOf: fake.opened[0], encoding: .utf8)
        XCTAssertEqual(script, "#!/bin/zsh -li\ncd '\(fake.path().replacingOccurrences(of: "'", with: #"'\''"#))' && exec claude --resume '\(run.record.session)' --permission-mode manual\n")
        let mode = try FileManager.default.attributesOfItem(atPath: fake.opened[0].path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700)
        try? FileManager.default.removeItem(at: fake.opened[0])

        // Still open over there: two processes would both write the session.
        runs.resume("A")
        try await waitUntil("refused") { run.problem == .openElsewhere }
        XCTAssertEqual(fake.calls.count, 1)
        try fake.say([])
        runs.resume("A")
        try await waitUntil("continued here") { self.fake.calls.count == 2 }
        XCTAssertFalse(run.record.moved)
    }

    /// The script really runs, in a folder with a space and a `'`.
    func testTheScriptRunsInItsFolder() async throws {
        let script = try AgentLauncher.writeScript(project: fake.path(), session: "s'1", mode: .plan, to: base)
        let text = try String(contentsOf: script, encoding: .utf8).replacingOccurrences(of: "#!/bin/zsh -li", with: "#!/bin/zsh -f")
        try text.write(to: script, atomically: false, encoding: .utf8)
        _ = await Command.run(script.path, [], env: ["PATH": fake.dir.path + ":/usr/bin:/bin"])
        XCTAssertEqual(fake.calls.first?[0], real(fake.path()))
        XCTAssertEqual(fake.calls.first.map { Array($0[2...]) }, ["--resume", "s'1", "--permission-mode", "plan"], "B-065: it stays in its mode")
    }

    func testFindingClaudeReadsOnlyItsOwnLines() {
        XCTAssertEqual(AgentLauncher.parse("Welcome!\n\n__recorder_path__/a b:/usr/bin\n__recorder_claude__/Users/x/.local/bin/claude\nbye\n"),
                       ClaudeCode(path: "/Users/x/.local/bin/claude", searchPath: "/a b:/usr/bin"))
        XCTAssertNil(AgentLauncher.parse("\n__recorder_path__/usr/bin\n__recorder_claude__\n"), "not installed")
        XCTAssertNil(AgentLauncher.parse(""))
    }

    func testNotInstalledAndFolderGone() async throws {
        runs.find = { nil }
        runs.start("A", in: fake.path(), command: "/recorder:last A")
        try await waitUntil("told") { self.runs.run(of: "A")?.problem == .notInstalled }
        XCTAssertEqual(runs.run(of: "A")?.state, .stopped)
        try FileManager.default.removeItem(atPath: fake.path())
        fake.set(runs)
        runs.resume("A")
        try await waitUntil("told") { self.runs.run(of: "A")?.problem == .folderGone }
        XCTAssertEqual(fake.calls.count, 0)
    }

    func testInsertTypesAtTheCursorAndNeverReturn() async throws {
        let run = try await started(), terminal = run.terminal!
        try await waitUntil("may insert") { terminal.canInsert }
        terminal.insert("mark 2")
        terminal.insert("the frame at 1:12")
        // `cat` gets its line only with a Return, so look at what the terminal echoed.
        try await waitUntil("echoed") { String(decoding: terminal.view.getBufferAsData(), as: UTF8.self).contains("mark 2 the frame at 1:12") }
        XCTAssertEqual(fake.file("typed"), "", "no Return")

        try fake.say([(run.record.session, "waiting")])
        try await waitUntil("a choice shows") { run.state == .needsInput }
        XCTAssertFalse(terminal.canInsert)
        terminal.insert("mark 3")
        try await settle(0.3)
        XCTAssertFalse(String(decoding: terminal.view.getBufferAsData(), as: UTF8.self).contains("mark 3"))
    }

    func testDeletingAndSecuringWaitForClaudeAndUndoBringsTheRunBack() async throws {
        let run = try await started()
        func item() -> SidebarItem {
            SidebarItem(id: "A", kind: .recording, title: "A", createdAt: .now, durationSec: 1, state: .ready, sizeBytes: 1, marks: nil,
                        url: base.appendingPathComponent("A"), run: runs.states["A"])
        }
        XCTAssertFalse(item().canDelete)
        XCTAssertEqual(item().lock, "Claude is working on it, can’t delete yet")
        try fake.say([(run.record.session, "idle")])
        try await waitUntil("done") { run.state == .done }
        XCTAssertTrue(item().canDelete)

        let nav = MainNav(defaults: UserDefaults(suiteName: base.appendingPathComponent("preferences").path)!)
        nav.runs = runs
        nav.trashItem = { $0 }
        nav.restoreItem = { _, _ in }
        nav.trash([item()], list: [item()])
        XCTAssertNil(runs.run(of: "A"))
        try await waitUntil("its process ended") { run.terminal?.isRunning == false }
        nav.undoTrash()
        XCTAssertEqual(runs.run(of: "A")?.record.session, run.record.session)
        XCTAssertEqual(runs.run(of: "A")?.state, .done)
    }

    func testElapsedTimeCountsOnlyWork() {
        let t = Date(timeIntervalSince1970: 1000)
        var record = RunRecord(session: "s", project: "/w", command: "/recorder:last A", view: .terminal, startedAt: t)
        XCTAssertEqual(record.elapsed(t + 84), 84)
        record.worked = 84
        record.state = .done
        XCTAssertEqual(record.elapsed(t + 500), 84)
        XCTAssertEqual(record.marks, [])
    }

    func testTheQuitQuestion() {
        XCTAssertEqual(AppDelegate.question(["Login flow fixes"]), "Claude is still working on “Login flow fixes”")
        XCTAssertEqual(AppDelegate.question(["A", "B"]), "Claude is still working on 2 items")
    }

    func testTrustIsKeptWithTheProjects() throws {
        let path = fake.path()
        XCTAssertFalse(fake.store.isTrusted(path))
        fake.store.trust(path)
        func reopened() -> ProjectStore {
            ProjectStore(file: base.appendingPathComponent("projects.json"), agent: AgentMonitor(dir: base.appendingPathComponent("agent")))
        }
        XCTAssertTrue(reopened().isTrusted(path))
        XCTAssertEqual(reopened().projects.count, 2)
        fake.store.remove(path)
        XCTAssertFalse(reopened().isTrusted(path), "removed and added again, it is asked again")
    }

    // MARK: Changed files

    func testChangedFilesSinceStart() async throws {
        let repo = fake.path()
        func git(_ args: String...) async { _ = await Command.run("/usr/bin/git", ["-C", repo, "-c", "user.name=t", "-c", "user.email=t@t"] + args) }
        func write(_ name: String, _ text: String) throws { try text.write(toFile: repo + "/" + name, atomically: true, encoding: .utf8) }
        let none = await RunChanges.base(repo)
        XCTAssertNil(none, "no git, no card")
        await git("init", "-q")
        try write("a b's.txt", "one\ntwo\n")
        try write("mine.txt", "old\n")
        await git("add", ".")
        await git("commit", "-qm", "x")
        try write("mine.txt", "changed before Start\n")
        try write("notes.txt", "untracked before Start\n")
        let start = await RunChanges.base(repo), base = try XCTUnwrap(start)
        let nothing = await RunChanges.files(repo, since: base)
        XCTAssertEqual(nothing, [], "only what changed since Start")

        try write("a b's.txt", "one\n2\n3\n")
        try write("new.txt", "x\ny\n")
        try Data([0, 1, 2, 0]).write(to: URL(fileURLWithPath: repo + "/pic.bin"))
        let found = await RunChanges.files(repo, since: base), files = try XCTUnwrap(found)
        XCTAssertEqual(files.map(\.name), ["a b's.txt", "new.txt", "pic.bin"])
        XCTAssertEqual(files[0], ChangedFile(path: "a b's.txt", added: 2, removed: 1))
        XCTAssertEqual(files[1].added, 2)
        let diff = await RunChanges.diff(repo, files[0], since: base)
        XCTAssertEqual(diff, [.init(kind: .same, text: "one"), .init(kind: .removed, text: "two"), .init(kind: .added, text: "2"), .init(kind: .added, text: "3")])
        let new = await RunChanges.diff(repo, files[1], since: base)
        XCTAssertEqual(new.map(\.text), ["x", "y"])
    }

    func testTheMarkClaudeIsOn() {
        func current(_ handed: [Int], done: Set<Int>, _ state: RunState = .working) -> Int? {
            RunMarksCard.current([1, 2, 3], handed: handed, isDone: done.contains, state: state)
        }
        XCTAssertEqual(current([2, 3], done: [1]), 2)
        XCTAssertEqual(current([2, 3], done: [1, 2]), 3)
        XCTAssertEqual(current([3], done: []), 3)
        XCTAssertEqual(current([], done: []), 1, "all marks were handed over")
        XCTAssertNil(current([2], done: [2]))
        XCTAssertNil(current([], done: [], .done))
    }

    func testTheTerminalFollowsTheAppearance() async throws {
        let view = RunTerminalView(defaults: UserDefaults(suiteName: base.appendingPathComponent("preferences").path)!)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        for (name, hex) in [(NSAppearance.Name.aqua, UInt32(0xFFFFFF)), (.darkAqua, 0x0B0C0E), (.aqua, 0xFFFFFF)] {
            window.appearance = NSAppearance(named: name)
            try await settle(0.3)
            XCTAssertEqual(view.nativeBackgroundColor, NSColor(hex: hex))
            XCTAssertEqual(view.layer?.backgroundColor, NSColor(hex: hex).cgColor)
        }
        // Shown again in another window, as when the user comes back to the page after the appearance changed.
        let other = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.appearance = NSAppearance(named: .darkAqua)
        window.contentView = nil
        other.contentView = view
        other.orderBack(nil)
        defer { other.close() }
        try await settle(0.5)
        XCTAssertEqual(view.layer?.backgroundColor, NSColor(hex: 0x0B0C0E).cgColor)
    }

    func testTerminalShortcutsOnlyWithTheFocusInIt() async throws {
        let defaults = UserDefaults(suiteName: base.appendingPathComponent("preferences").path)!
        let restore = ownClipboard()
        defer { restore() }
        let view = RunTerminalView(defaults: defaults), field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.frame = NSRect(x: 0, y: 40, width: 800, height: 560)
        content.addSubview(view)
        content.addSubview(field)
        let window = MainWindow(nav: MainNav(defaults: defaults), agent: fake.store.agent, runs: runs, content: Color.clear)
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.makeFirstResponder(field)
        window.orderBack(nil)
        defer { window.close() }
        func press(_ key: String, _ flags: NSEvent.ModifierFlags = .command) -> Bool {
            window.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                                               context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!)
        }
        XCTAssertNil(RunTerminalView.around(window.firstResponder))
        _ = press("+")
        XCTAssertEqual(view.font.pointSize, 12.5)

        window.makeFirstResponder(view)
        XCTAssertTrue(press("+", [.command, .shift]))
        XCTAssertTrue(press("="))
        XCTAssertEqual(view.font.pointSize, 14.5)
        XCTAssertTrue(press("-"))
        XCTAssertEqual(RunTerminalView(defaults: defaults).font.pointSize, 13.5, "remembered")

        view.feed(text: "copy me")
        view.selectAll(nil)
        XCTAssertTrue(press("c"))
        XCTAssertTrue(NSPasteboard.general.string(forType: .string)?.contains("copy me") == true)

        let views = view.subviews.count
        XCTAssertTrue(press("f"))
        try await settle()
        XCTAssertGreaterThan(view.subviews.count, views, "its find bar")
        XCTAssertTrue(RunTerminalView.around(window.firstResponder) === view, "typing goes to the find bar")
    }

    /// B-061: what a program prints can ask for the clipboard (OSC 52, and Kitty's OSC 5522). Only the user's ⌘V gives it.
    func testPrintedTextNeverGetsTheClipboard() async throws {
        let restore = ownClipboard()
        defer { restore() }
        let secret = "secret-from-the-clipboard"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(secret, forType: .string)
        let out = base.appendingPathComponent("typed"), view = RunTerminalView(defaults: FakeClaude.defaults(base))
        func typed() -> String { (try? String(contentsOf: out, encoding: .utf8)) ?? "" }
        // `ESC [ c` is a question the terminal does answer, so the test knows its answers get through.
        let ask = #"stty raw -echo; printf '\033]52;c;?\033\\\033]52;;?\007\033]5522;type=read;dGV4dC9wbGFpbg==\033\\\033[?5522h\033[c'; exec cat > "$0""#
        view.startProcess(executable: "/bin/zsh", args: ["-fc", ask, out.path])
        defer { view.terminate() }
        try await waitUntil("an answer") { typed().contains("\u{1b}[?") }
        try await settle(0.6)
        XCTAssertFalse(typed().contains("]52;"), typed())
        XCTAssertFalse(typed().contains(Data(secret.utf8).base64EncodedString()))
        XCTAssertFalse(typed().contains(secret))

        let paste = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                                     characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
        XCTAssertTrue(view.handleShortcut(paste, isFocused: true))
        try await waitUntil("the user's paste") { typed().contains(secret) }
    }
}

/// Puts a clipboard of the tests' own in place of the user's, which is neither read nor written, until the result is called.
@MainActor
func ownClipboard() -> () -> Void {
    let method = class_getClassMethod(NSPasteboard.self, NSSelectorFromString("generalPasteboard"))!
    let own = NSPasteboard.withUniqueName()
    let block: @convention(block) (AnyObject) -> NSPasteboard = { _ in own }
    let real = method_setImplementation(method, imp_implementationWithBlock(block))
    precondition(NSPasteboard.general === own)
    return {
        method_setImplementation(method, real)
        own.releaseGlobally()
    }
}
