import SwiftUI
import XCTest
@testable import Recorder

/// Spec 021, task 11: Claude Code's permission modes, with a fake `claude` that replays what the real one said.
@MainActor
final class RunModeTests: XCTestCase {
    var base: URL!
    var fake: FakeClaude!
    var runs: AgentRuns { fake.runs }

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        fake = try FakeClaude(base, projects: ["it's a shop", "other"])
        fake.store.trust(fake.path())
        fake.store.trust(fake.path(1))
    }

    override func tearDown() async throws {
        await fake.runs.stopAll()
        try? FileManager.default.removeItem(at: base)
    }

    func start(_ mode: RunMode, _ replay: [String]) async throws -> AgentRun {
        fake.store.setMode(mode, of: fake.path())
        try fake.replay(replay)
        let n = fake.calls.count
        runs.start("A", in: fake.path(), command: "/recorder:last A")
        try await waitUntil("started") { self.fake.calls.count > n && self.runs.run(of: "A") != nil }
        return try XCTUnwrap(runs.run(of: "A"))
    }

    func request(_ run: AgentRun, line: UInt = #line) async throws -> AgentStream.Request {
        try await waitUntil("a request", line: line) { run.stream?.requests.isEmpty == false && run.state == .needsInput }
        return run.stream!.requests[0]
    }

    /// The mode in the arguments of a start.
    func mode(_ call: Int) -> String? {
        let call = fake.calls[call]
        return call.firstIndex(of: "--permission-mode").map { call[$0 + 1] }
    }

    /// The modes a running session was asked to take.
    var asked: [String] {
        fake.sent.compactMap { $0["request"] as? [String: Any] }.filter { $0["subtype"] as? String == "set_permission_mode" }.compactMap { $0["mode"] as? String }
    }

    /// What an approval set, if it did.
    func set(_ i: Int) -> [String: String]? { (fake.replies[i]["updatedPermissions"] as? [[String: String]])?.first }

    // MARK: What is kept

    func testTheFiveModesAndNoneThatSkipsTheChecks() throws {
        XCTAssertEqual(RunMode.allCases.map(\.rawValue), ["manual", "acceptEdits", "plan", "auto", "dontAsk"])
        XCTAssertNil(RunMode(reported: "bypassPermissions"))
        XCTAssertEqual(RunMode(reported: "default"), .manual)
        for mode in RunMode.allCases {
            XCTAssertEqual(RunMode(reported: mode.name), mode)
            let all = AgentStream.arguments(resuming: false, session: "s", mode: mode) + AgentTerminal.arguments(resuming: true, session: "s", mode: mode, message: nil)
            XCTAssertFalse(all.contains { $0.contains("dangerously") || $0.contains("bypass") })
        }
    }

    func testAModeIsRememberedPerProjectAndManualIsTheDefault() throws {
        let path = fake.path(), other = fake.path(1)
        XCTAssertEqual(fake.store.mode(of: path), .manual)
        fake.store.setMode(.plan, of: path)
        let file = base.appendingPathComponent("projects.json")
        func reopened() -> ProjectStore { ProjectStore(file: file, agent: AgentMonitor(dir: base.appendingPathComponent("agent"))) }
        XCTAssertEqual(reopened().mode(of: path), .plan)
        XCTAssertEqual(reopened().mode(of: other), .manual)
        try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: #""plan""#, with: #""bypassPermissions""#).write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(reopened().mode(of: path), .manual, "a mode Recorder doesn't offer")
        XCTAssertEqual(reopened().projects.count, 2, "and the rest of the file still loads")
        fake.store.remove(path)
        XCTAssertEqual(reopened().mode(of: path), .manual)
    }

    func testAnOldRunHasNoModeAndIsManual() throws {
        try """
        {"A":{"session":"s","project":"/w","command":"/recorder:last A","view":"claude","state":"done","startedAt":"2026-12-20T10:00:00Z",
              "worked":3,"moved":false,"began":true}}
        """.write(to: base.appendingPathComponent("runs.json"), atomically: true, encoding: .utf8)
        let run = try XCTUnwrap(FakeClaude.runs(base, fake.store).run(of: "A"))
        XCTAssertEqual(run.record.mode, .manual)
        XCTAssertEqual(run.record.worked, 3)
    }

    // MARK: Both views

    func testStopContinueAndSwitchingKeepTheMode() async throws {
        for mode in RunMode.allCases {
            let n = fake.calls.count
            let hello = ["<", #"{"type":"system","subtype":"init","permissionMode":"\#(mode.name)"}"#, AgentStreamTests.said("Hm")]
            let run = try await start(mode, hello)
            try await waitUntil("began") { run.record.began }
            XCTAssertEqual(self.mode(n), mode.rawValue)
            runs.stop("A")
            // The project's choice for the next run doesn't move this one.
            fake.store.setMode(mode == .auto ? .manual : .auto, of: fake.path())
            runs.resume("A")
            try await waitUntil("continued") { self.fake.calls.count == n + 2 && run.stream?.isRunning == true }
            XCTAssertEqual(self.mode(n + 1), mode.rawValue)
            runs.show("A", in: .terminal)
            runs.answer("A", yes: true)
            try await waitUntil("in the terminal") { self.fake.calls.count == n + 3 }
            XCTAssertEqual(self.mode(n + 2), mode.rawValue)
            try fake.say([(run.record.session, "busy")])
            try await waitUntil("listed") { run.terminal?.wasListed == true }
            try fake.say([])
            runs.show("A", in: .claude)
            runs.answer("A", yes: true)
            try await waitUntil("and back") { self.fake.calls.count == n + 4 }
            XCTAssertEqual(self.mode(n + 3), mode.rawValue)
            XCTAssertEqual(run.record.mode, mode)
            runs.stop("A")
            await run.stream?.ended()
        }
    }

    func testShiftTabInTheTerminalIsFollowed() async throws {
        let file = base.appendingPathComponent("session.jsonl")
        func note(_ mode: String) -> String { #"{"type":"permission-mode","permissionMode":"\#(mode)","sessionId":"s"}"# + "\n" }
        func add(_ text: String) throws {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
        }
        try note("auto").write(to: file, atomically: true, encoding: .utf8)
        runs.sessionFile = { _ in file }
        FakeClaude.defaults(base).set("terminal", forKey: AgentRuns.viewKey)
        let run = try await start(.plan, [])
        try fake.say([(run.record.session, "busy")])
        try await waitUntil("listed") { run.record.began }
        try add(#"{"type":"user"}"# + "\n")
        try await settle(0.4)
        XCTAssertEqual(run.record.mode, .plan, "not what an earlier process noted")
        try add(note("acceptEdits"))
        try await waitUntil("followed") { run.record.mode == .acceptEdits }
        try add(note("bypassPermissions"))
        try await settle(0.4)
        XCTAssertEqual(run.record.mode, .acceptEdits)
        XCTAssertEqual(fake.store.mode(of: fake.path()), .plan, "the project's is what was picked in Recorder")

        // The last word is written as it ends.
        run.terminal?.onExit = {}
        try add(note("default"))
        runs.stop("A")
        try await waitUntil("its last word") { run.record.mode == .manual }
        runs.choose(.dontAsk, for: "A")
        try fake.replay(["<"])
        try fake.say([])
        runs.resume("A", in: .claude)
        try await waitUntil("continued") { self.fake.calls.count == 2 }
        XCTAssertEqual(mode(1), "dontAsk", "the user's pick after it")
    }

    // MARK: While it runs

    func testTheModeChangesWithoutARestartAndAnswersNothing() async throws {
        let run = try await start(.manual, FakeClaude.recorded("mode-change"))
        _ = try await request(run)
        runs.choose(.acceptEdits, for: "A")
        XCTAssertEqual(run.record.mode, .manual, "until Claude Code says so")
        try await waitUntil("changed") { run.record.mode == .acceptEdits }
        XCTAssertEqual(asked, ["acceptEdits"])
        XCTAssertEqual(fake.store.mode(of: fake.path()), .acceptEdits)
        try await settle(0.4)
        XCTAssertTrue(fake.replies.isEmpty, "the open request still waits for the user")
        XCTAssertEqual(run.state, .needsInput)
        run.stream!.allow(run.stream!.requests[0].id)
        try await waitUntil("done") { run.state == .done }
        runs.send("A", "And z")
        try await waitUntil("done again") { run.state == .done && run.stream!.editedFiles == ["a.txt"] && self.fake.messages.count == 2 }
        XCTAssertEqual(fake.calls.count, 1)
        XCTAssertNil(run.refusal)
    }

    func testARefusedModeIsSaidAndNothingChanges() async throws {
        let run = try await start(.manual, ["<", #"{"type":"system","subtype":"init","permissionMode":"default"}"#] + FakeClaude.recorded("mode-refused").dropFirst())
        runs.choose(.auto, for: "A")
        try await waitUntil("said") { run.refusal != nil }
        XCTAssertEqual(run.refusal, "Claude Code refused Auto: auto mode disabled by settings. The run stays in Manual.")
        XCTAssertEqual(run.record.mode, .manual)
        XCTAssertEqual(fake.store.mode(of: fake.path()), .manual, "not remembered")
        XCTAssertNil(run.problem)
    }

    func testAModeRefusedAtTheStart() async throws {
        let run = try await start(.auto, FakeClaude.recorded("mode-refused-start"))
        XCTAssertEqual(mode(0), "auto")
        try await waitUntil("done") { run.state == .done }
        XCTAssertEqual(run.record.mode, .manual, "Manual asks about more")
        XCTAssertEqual(run.refusal, "Claude Code refused Auto. The run stays in Manual.")

        // Manual isn't stricter than Plan, and nothing may stand in for Manual.
        for (chosen, got) in [(RunMode.plan, "default"), (.dontAsk, "default"), (.manual, "acceptEdits"), (.acceptEdits, "auto")] {
            let run = try await start(chosen, ["<", #"{"type":"system","subtype":"init","permissionMode":"\#(got)"}"#])
            try await waitUntil("ended") { run.problem == .refused(chosen) }
            XCTAssertEqual(run.state, .stopped)
            XCTAssertEqual(run.record.mode, chosen)
        }
        let skipping = try await start(.manual, ["<", #"{"type":"system","subtype":"init","permissionMode":"bypassPermissions"}"#])
        try await waitUntil("ended") { skipping.problem == .unreadable }
    }

    func testAStoppedRunTakesTheModeForContinue() async throws {
        let run = try await start(.manual, ["<", AgentStreamTests.said("Hm")])
        try await waitUntil("began") { run.record.began }
        runs.stop("A")
        runs.choose(.plan, for: "A")
        XCTAssertEqual(run.record.mode, .plan)
        XCTAssertEqual(fake.store.mode(of: fake.path()), .plan)
        runs.resume("A")
        try await waitUntil("continued") { self.fake.calls.count == 2 }
        XCTAssertEqual(mode(1), "plan")
        XCTAssertEqual(asked, [])
    }

    // MARK: Plan

    func testAPlanApprovedIntoManual() async throws {
        let run = try await start(.plan, FakeClaude.recorded("plan-manual"))
        let plan = try await request(run)
        guard case let .plan(text) = plan.kind else { return XCTFail("\(plan.kind)") }
        XCTAssertTrue(text.hasPrefix("Context: add the line `x`"))
        XCTAssertTrue(text.hasSuffix("verify by the Edit succeeding.\n"), "the whole plan")
        try await settle(0.4)
        XCTAssertTrue(fake.replies.isEmpty)
        run.stream!.allow(plan.id, .goOn(.manual))
        try await waitUntil("an edit") { if case .edit? = run.stream?.requests.first?.kind { true } else { false } }
        XCTAssertEqual(set(0), ["type": "setMode", "mode": "default", "destination": "session"])
        XCTAssertEqual(run.record.mode, .manual)
        XCTAssertEqual(fake.store.mode(of: fake.path()), .plan, "the next run plans again")
        let titles = run.stream!.entries.compactMap { if case let .step(s) = $0.kind { s } else { nil } }
        XCTAssertEqual(titles.map(\.title), ["Read a.txt", "You approved the plan", "Edited a.txt"], "the plan's own file isn't a change")
        XCTAssertEqual(titles[1].output, text)
        run.stream!.allow(run.stream!.requests[0].id)
        try await waitUntil("done") { run.state == .done }
        XCTAssertEqual(run.stream!.editedFiles, ["a.txt"])
    }

    func testAPlanApprovedIntoAcceptEdits() async throws {
        let run = try await start(.plan, FakeClaude.recorded("plan-accept"))
        run.stream!.allow(try await request(run).id, .goOn(.acceptEdits))
        try await waitUntil("done") { run.state == .done }
        XCTAssertEqual(set(0)?["mode"], "acceptEdits")
        XCTAssertEqual(run.record.mode, .acceptEdits)
        XCTAssertEqual(run.stream!.editedFiles, ["a.txt"])
    }

    func testKeepPlanning() async throws {
        let run = try await start(.plan, FakeClaude.recorded("plan-keep"))
        run.stream!.keepPlanning(try await request(run).id)
        try await waitUntil("a new plan") { self.fake.replies.count == 1 && run.state == .needsInput }
        XCTAssertEqual(fake.replies[0]["behavior"] as? String, "deny")
        XCTAssertEqual(run.record.mode, .plan)
        // Typed words say what to change.
        runs.send("A", "Shorter")
        try await waitUntil("done") { run.state == .done }
        XCTAssertEqual(fake.replies[1]["behavior"] as? String, "deny")
        XCTAssertTrue((fake.replies[1]["message"] as? String)?.hasSuffix("They say: Shorter") == true)
        XCTAssertTrue(run.stream!.entries.contains { $0.kind == .user("Shorter") })
        XCTAssertEqual(run.record.mode, .plan)
        XCTAssertEqual(run.stream!.editedFiles, [])
    }

    func testDontAskSaysWhatItRefused() async throws {
        let run = try await start(.dontAsk, FakeClaude.recorded("dont-ask"))
        try await waitUntil("done") { run.state == .done }
        XCTAssertTrue(run.stream!.entries.contains { if case let .step(s) = $0.kind { s.title == "Not allowed: a.txt" } else { false } })
        XCTAssertEqual(run.stream!.editedFiles, [])
    }

    // MARK: On the page

    func testThePlanCardAndTheMenu() async throws {
        let run = try await start(.plan, FakeClaude.recorded("plan-accept"))
        _ = try await request(run)
        assistive(true)
        defer { assistive(false) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ClaudePane(run: run, runs: runs, marks: nil, isPaused: false).frame(width: 700, height: 600))
        defer { window.close() }
        try await settle(0.6)
        XCTAssertTrue(shows(window, "Claude has a plan"))
        XCTAssertTrue(shows(window, "Mode: Plan"))
        for label in ["Approve in Manual", "Approve in Accept Edits", "Keep Planning"] { XCTAssertTrue(try element(window, label).enabled) }
        XCTAssertNil(window.defaultButtonCell)
        XCTAssertTrue(fake.replies.isEmpty)
        try await press(window, "Approve in Accept Edits")
        try await waitUntil("done") { run.state == .done }
        try await waitUntil("shown") { self.shows(window, "Mode: Accept Edits") }
    }

    func testAllowAllEditsIsOnlyForManual() async throws {
        let run = try await start(.manual, FakeClaude.recorded("mode-change"))
        let ask = try await request(run)
        assistive(true)
        defer { assistive(false) }
        for mode in RunMode.allCases {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: RunRequestCard(request: ask, stream: run.stream!, project: "shop", mode: mode))
            defer { window.close() }
            try await settle()
            XCTAssertEqual(shows(window, "Allow All Edits in This Run"), mode == .manual, mode.rawValue)
            XCTAssertTrue(shows(window, "Deny"))
        }
    }
}
