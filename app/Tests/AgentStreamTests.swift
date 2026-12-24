import SwiftUI
import XCTest
@testable import Recorder

/// Spec 021, task 9: the Claude view, with a fake `claude` that replays what the real one said.
@MainActor
final class AgentStreamTests: XCTestCase {
    var base: URL!
    var fake: FakeClaude!
    var runs: AgentRuns { fake.runs }

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        fake = try FakeClaude(base, projects: ["it's a shop", "other"])
        fake.store.trust(fake.path())
    }

    override func tearDown() async throws {
        await fake.runs.stopAll()
        try? FileManager.default.removeItem(at: base)
    }

    func start(_ replay: [String]) async throws -> AgentRun {
        try fake.replay(replay)
        runs.start("A", in: fake.path(), command: "/recorder:last A 2 3")
        return try XCTUnwrap(runs.run(of: "A"))
    }

    func request(_ run: AgentRun, line: UInt = #line) async throws -> AgentStream.Request {
        try await waitUntil("a request", line: line) { run.stream?.requests.isEmpty == false && run.state == .needsInput }
        return run.stream!.requests[0]
    }

    func steps(_ run: AgentRun) -> [AgentStream.Step] {
        run.stream!.entries.compactMap { if case let .step(step) = $0.kind { step } else { nil } }
    }

    static func said(_ text: String) -> String { #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"# }
    static let done = #"{"type":"result","subtype":"success","is_error":false,"result":"done"}"#

    func testNothingStartsBeforeTheProjectIsTrusted() async throws {
        try fake.replay(["<", Self.done])
        runs.start("A", in: fake.path(1), command: "/recorder:last A")
        guard case .trust? = runs.questions["A"] else { return XCTFail("didn't ask") }
        try await settle(0.4)
        XCTAssertEqual(fake.calls.count, 0)
        runs.answer("A", yes: false)
        XCTAssertNil(runs.run(of: "A"))
        XCTAssertFalse(fake.store.isTrusted(fake.path(1)))
        runs.start("A", in: fake.path(1), command: "/recorder:last A")
        runs.answer("A", yes: true)
        try await waitUntil("done") { self.runs.run(of: "A")?.state == .done }
        XCTAssertTrue(fake.store.isTrusted(fake.path(1)))
        runs.start("A", in: fake.path(1), command: "/recorder:last A")
        XCTAssertNil(runs.questions["A"], "asked once")
    }

    func testEditsCommandsAndAllowAllEdits() async throws {
        let run = try await start(FakeClaude.recorded("edits"))
        let first = try await request(run)
        XCTAssertEqual(Array(fake.calls[0][2...]), ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--permission-mode",
                                                    "manual", "--permission-prompt-tool", "stdio", "--session-id", run.record.session])
        XCTAssertEqual(fake.messages, ["/recorder:last A 2 3"])
        guard case let .edit(path, diff, inProject, _) = first.kind else { return XCTFail("\(first.kind)") }
        XCTAssertEqual(path, "a.txt")
        XCTAssertTrue(inProject)
        XCTAssertEqual(diff, [.init(kind: .removed, text: "hello"), .init(kind: .added, text: "ciao")])
        XCTAssertEqual(runs.headline, "Claude needs your input")
        try await settle(0.5)
        XCTAssertTrue(fake.replies.isEmpty, "never answered by itself")

        run.stream!.allow(first.id, .wholeRun)
        run.stream!.allow(first.id) // a second click
        let second = try await request(run)
        XCTAssertEqual(fake.replies.count, 1)
        XCTAssertEqual(fake.replies[0]["behavior"] as? String, "allow")
        XCTAssertEqual((fake.replies[0]["updatedInput"] as? [String: Any])?["new_string"] as? String, "ciao")
        let rule = try XCTUnwrap((fake.replies[0]["updatedPermissions"] as? [[String: Any]])?.first)
        XCTAssertEqual(rule["destination"] as? String, "session", "for this run only")
        XCTAssertEqual((rule["rules"] as? [[String: String]]), [["toolName": "Edit", "ruleContent": "./**"]])
        XCTAssertEqual(steps(run).map(\.title), ["Edited a.txt", "Edited b.txt", "Edited c.txt", "Ran touch \"\(fake.path())/t2.txt\""])
        XCTAssertEqual(steps(run)[0].diff.count, 2)
        XCTAssertEqual(steps(run)[2].added, 1)
        guard case let .command(command, why, _) = second.kind else { return XCTFail("\(second.kind)") }
        XCTAssertEqual(command, "touch \"\(fake.path())/t2.txt\"")
        XCTAssertEqual(why, "Create empty file t2.txt in the repo directory")

        run.stream!.deny(second.id)
        let third = try await request(run)
        XCTAssertEqual(fake.replies[1]["behavior"] as? String, "deny")
        XCTAssertNil(fake.replies[1]["updatedPermissions"])
        guard case let .edit(outside, _, inside, _) = third.kind else { return XCTFail("\(third.kind)") }
        XCTAssertFalse(inside, "Allow All Edits doesn't cover it")
        XCTAssertEqual(outside, "/work/outside.txt")
        run.stream!.allow(third.id)
        try await waitUntil("done") { run.state == .done }
        XCTAssertNil(fake.replies[2]["updatedPermissions"])
        XCTAssertEqual(run.stream!.entries.last?.kind, .claude("done"))
        XCTAssertEqual(run.stream!.editedFiles, ["a.txt", "b.txt", "c.txt", "outside.txt"])
        XCTAssertEqual(fake.attention.first, "A needsInput")
        XCTAssertEqual(fake.attention.last, "A done")
    }

    func testAlwaysAllowSendsOnlyTheProjectsRuleAndAQuestionTakesAnOption() async throws {
        let run = try await start(FakeClaude.recorded("command-question"))
        let command = try await request(run)
        XCTAssertEqual(command.rules, ["Bash(touch made.txt)"])
        run.stream!.allow(command.id, .always)
        try await waitUntil("the question") { if case .question? = run.stream?.requests.first?.kind { true } else { false } }
        let sent = try XCTUnwrap(fake.replies[0]["updatedPermissions"] as? [[String: Any]])
        XCTAssertEqual(sent.map { $0["type"] as? String }, ["addRules"], "not the folder or the mode it suggests as well")
        guard case let .question(questions) = run.stream!.requests[0].kind else { return }
        XCTAssertEqual(questions[0].options.map(\.label), ["Tabs", "Spaces"])
        run.stream!.answer("Tabs")
        try await waitUntil("done") { run.state == .done }
        let input = try XCTUnwrap(fake.replies[1]["updatedInput"] as? [String: Any])
        XCTAssertEqual(input["answers"] as? [String: String], ["Which do you prefer for indentation: tabs or spaces?": "Tabs"])
        XCTAssertNotNil(input["questions"])
        XCTAssertEqual(steps(run).last?.title, "You answered: Tabs")
        XCTAssertEqual(steps(run).last?.note, "Which do you prefer for indentation: tabs or spaces?")
    }

    func testTheMessageFieldAnswersAQuestionAndTalksToADoneRun() async throws {
        let run = try await start(FakeClaude.recorded("command-question"))
        let command = try await request(run)
        run.stream!.allow(command.id)
        try await waitUntil("the question") { if case .question? = run.stream?.requests.first?.kind { true } else { false } }
        runs.send("A", "Both, please")
        try await waitUntil("done") { run.state == .done }
        XCTAssertEqual((fake.replies[1]["updatedInput"] as? [String: Any])?["answers"] as? [String: String],
                       ["Which do you prefer for indentation: tabs or spaces?": "Both, please"])
        XCTAssertTrue(runs.canSend("A"))
        runs.send("A", "Now the title")
        try await waitUntil("sent") { self.fake.messages.last == "Now the title" }
        XCTAssertEqual(run.state, .working)
        XCTAssertEqual(run.stream!.entries.last?.kind, .user("Now the title"))
        XCTAssertEqual(fake.calls.count, 1, "the same process")
    }

    func testStopContinueAndAMessageAfterStop() async throws {
        let run = try await start(FakeClaude.recorded("edits")), session = run.record.session
        _ = try await request(run)
        runs.stop("A")
        XCTAssertEqual(run.state, .stopped)
        XCTAssertTrue(run.stream!.requests.isEmpty)
        await run.stream!.ended()
        XCTAssertNil(run.problem, "the user's Stop isn't a crash")
        XCTAssertTrue(fake.replies.isEmpty)

        try fake.replay(["<", Self.said("Going on"), Self.done])
        runs.resume("A")
        try await waitUntil("done") { run.state == .done }
        XCTAssertEqual(Array(fake.calls[1].suffix(2)), ["--resume", session])
        XCTAssertTrue(fake.calls[1].contains("manual"))
        XCTAssertEqual(fake.messages.last, "Continue.")
        XCTAssertFalse(run.stream!.entries.contains { $0.kind == .user("Continue.") })

        runs.stop("A")
        await run.stream!.ended()
        XCTAssertEqual(run.state, .done, "what was done stays done")
        runs.send("A", "One more thing")
        try await waitUntil("a third start") { self.fake.messages.last == "One more thing" }
        XCTAssertEqual(Array(fake.calls[2].suffix(2)), ["--resume", session])
        XCTAssertTrue(run.stream!.entries.contains { $0.kind == .user("One more thing") })
    }

    func testCrash() async throws {
        let run = try await start(["<", Self.said("Hm"), "exit"])
        try await waitUntil("told") { run.problem == .crashed }
        XCTAssertEqual(run.state, .stopped)
        try fake.replay(["<", Self.done])
        runs.resume("A")
        try await waitUntil("done") { run.state == .done }
        XCTAssertNil(run.problem)
    }

    func testSignedOut() async throws {
        let run = try await start(FakeClaude.recorded("signed-out"))
        try await waitUntil("told") { run.problem == .signedOut }
        XCTAssertEqual(run.state, .stopped)
        XCTAssertEqual(run.stream!.entries, [], "the card says it")
        await run.stream!.ended()
        // Nothing was done yet, so the Terminal view gets the command itself.
        runs.resume("A", in: .terminal)
        try await waitUntil("in a terminal") { self.fake.calls.count == 2 }
        XCTAssertEqual(fake.calls[1][2], "--session-id")
        XCTAssertEqual(fake.calls[1].last, "/recorder:last A 2 3")
    }

    func testUsageLimit() async throws {
        let run = try await start(["<", Self.said("Hm"),
                                   #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":1798118400,"rateLimitType":"five_hour"}}"#,
                                   #"{"type":"assistant","error":"rate_limit","message":{"role":"assistant","content":[{"type":"text","text":"Limit reached"}]}}"#,
                                   #"{"type":"result","subtype":"success","is_error":true,"result":"Limit reached"}"#])
        try await waitUntil("told") { run.problem == .usageLimit(Date(timeIntervalSince1970: 1_798_118_400)) }
        XCTAssertEqual(run.state, .stopped)
        let day = Date(timeIntervalSince1970: 1_798_118_400)
        let time = day.formatted(date: .omitted, time: .shortened)
        XCTAssertEqual(RunProblemCard.texts(.usageLimit(day), project: "", now: day).text, "Your plan’s limit resets at \(time). Continue picks up where Claude stopped.")
        XCTAssertTrue(RunProblemCard.texts(.usageLimit(day), project: "", now: day - 200_000).text.contains("resets on "))
    }

    func testAnErrorAndAStreamThatCantBeRead() async throws {
        var run = try await start(["<", #"{"type":"result","subtype":"error_max_turns","is_error":true,"result":"Too long"}"#])
        try await waitUntil("told") { run.problem == .failed("Too long") }
        for line in ["Segmentation fault", #"{"type":"control_request","request_id":"r","request":{"subtype":"something_new"}}"#] {
            run = try await start(["<", line])
            try await waitUntil("told") { run.problem == .unreadable }
            await run.stream!.ended()
        }
        XCTAssertTrue(fake.replies.isEmpty)
    }

    /// The marks' steps, searches on one line, test counts, and what a helper agent does.
    func testStepsRead() {
        let stream = AgentStream()
        func use(_ id: String, _ name: String, _ input: String, _ result: String, error: Bool = false) {
            stream.consume(ClaudeProcess.parse(Data(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#.utf8)))
            stream.consume(ClaudeProcess.parse(Data(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","is_error":\#(error),"content":\#(result)}]}}"#.utf8)))
        }
        use("1", "mcp__plugin_recorder_recorder__get_recording", #"{"id":"A","marks":[2,3]}"#, #"[{"type":"text","text":"x"},{"type":"image"},{"type":"image"}]"#)
        use("2", "Grep", #"{"pattern":"Submit"}"#, #""a""#)
        use("3", "Read", #"{"file_path":"/w/a.tsx"}"#, #""a""#)
        use("4", "Read", #"{"file_path":"/w/b.tsx"}"#, #""a""#)
        stream.consume(ClaudeProcess.parse(Data(Self.said("Hi").utf8)))
        use("5", "Read", #"{"file_path":"/w/b.tsx"}"#, #""a""#)
        use("6", "Bash", #"{"command":"npm test\nls"}"#, #""Tests: 1 failed, 41 passed, 42 total""#, error: true)
        use("7", "Bash", #"{"command":"npm test"}"#, #""Tests: 0 failed, 42 passed""#)
        use("8", "mcp__plugin_recorder_recorder__mark_recording_done", #"{"id":"A","marks":[2]}"#, #""ok""#)
        use("9", "Bash", #"{"command":"false"}"#, #""Exit code 1""#, error: true)
        use("10", "Edit", #"{"file_path":"/w/b.tsx"}"#, "\"\(AgentStream.denial)\"", error: true)
        stream.consume(ClaudeProcess.parse(Data(#"{"type":"assistant","parent_tool_use_id":"x","message":{"content":[{"type":"text","text":"a helper"}]}}"#.utf8)))
        let lines = stream.entries.map { entry in
            switch entry.kind {
            case let .step(s): XCTAssertFalse(s.isRunning); return s.title + " | " + s.note
            case let .claude(t), let .user(t): return t
            }
        }
        XCTAssertEqual(lines, ["Watched the recording | 2 frames · marks 2 and 3", "Searched the project | read 2 files", "Hi", "Read b.tsx | ",
                               "Ran npm test | 1 failed, 41 passed", "Ran npm test | 42 passed", "Mark 2 done | ", "Ran false | failed",
                               "You denied the edit to b.tsx | "])
    }

    func testAskedEditsShowWhatWouldChange() throws {
        let file = base.appendingPathComponent("w.txt").path
        try "one\ntwo\nthree\n".write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(AgentStream.preview("Write", ["file_path": file, "content": "one\n2\nthree\n"]).map(\.text), ["one", "two", "2", "three"])
        XCTAssertEqual(AgentStream.preview("Write", ["file_path": file + "x", "content": "a\nb\n"]).map(\.kind), [.added, .added])
        XCTAssertEqual(AgentStream.preview("Edit", ["old_string": "a\nb", "new_string": "a\nc"]).map(\.kind), [.same, .removed, .added])
        guard case let .edit(_, _, inProject, everywhere)? = AgentStream.kind("Edit", ["file_path": "/w/../etc/x", "old_string": "a", "new_string": "b", "replace_all": true],
                                                                              nil, project: "/w") else { return XCTFail() }
        XCTAssertFalse(inProject)
        XCTAssertTrue(everywhere)
        XCTAssertEqual(AgentStream.visible("rm a\u{202E}b\u{200B}\n\tc\u{1B}é"), "rm a\\u{202E}b\\u{200B}\n\tc\\u{1B}é", "nothing hides in a command")
    }

    /// B-063: a new file has no real path yet, but the folder it goes to has.
    func testANewFileUnderALinkIsOutsideTheProject() throws {
        let project = base.appendingPathComponent("it's a shop").path, outside = base.appendingPathComponent("outside").path, files = FileManager.default
        try files.createDirectory(atPath: outside, withIntermediateDirectories: true)
        try files.createDirectory(atPath: project + "/src", withIntermediateDirectories: true)
        try files.createSymbolicLink(atPath: project + "/link", withDestinationPath: outside)
        try files.createSymbolicLink(atPath: project + "/gone.txt", withDestinationPath: outside + "/not-there.txt")
        try files.createSymbolicLink(atPath: project + "/near", withDestinationPath: "src")
        func inProject(_ path: String) -> Bool? {
            guard case let .edit(_, _, inside, _)? = AgentStream.kind("Write", ["file_path": project + path, "content": "x"], nil, project: project) else { return nil }
            return inside
        }
        for path in ["/link/new.txt", "/link/a/b/new.txt", "/gone.txt", "/link/../new.txt", "/a/../../outside/new.txt"] { XCTAssertEqual(inProject(path), false, path) }
        for path in ["/new.txt", "/src/new.txt", "/a/b/new.txt", "/near/new.txt"] { XCTAssertEqual(inProject(path), true, path) }
    }

    /// B-062: a command's card says how it runs, when that isn't the usual way.
    func testACommandsCardSaysHowItRuns() async throws {
        assistive(true)
        defer { assistive(false) }
        func card(_ flags: String) async throws -> NSWindow {
            let stream = AgentStream()
            stream.consume(ClaudeProcess.parse(Data(#"{"type":"control_request","request_id":"r","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"make","description":"Builds it"\#(flags)}}}"#.utf8)))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: RunRequestCard(request: try XCTUnwrap(stream.requests.first), stream: stream, project: "shop", mode: .manual))
            try await settle(0.5)
            return window
        }
        let sandbox = "It runs outside Claude Code’s sandbox.", background = "It keeps running in the background."
        let both = try await card(#","dangerouslyDisableSandbox":true,"run_in_background":true"#)
        defer { both.close() }
        XCTAssertTrue(shows(both, sandbox))
        XCTAssertTrue(shows(both, background))
        for flags in ["", #","dangerouslyDisableSandbox":false,"run_in_background":false"#] {
            let none = try await card(flags)
            XCTAssertTrue(shows(none, "Builds it"))
            XCTAssertFalse(shows(none, sandbox))
            XCTAssertFalse(shows(none, background))
            none.close()
        }
    }

    func testStoppedText() {
        XCTAssertEqual(ClaudePane.left(done: (1, 2), files: ["LoginForm.tsx"]), "1 of 2 marks done. The change to LoginForm.tsx is still in your project.")
        XCTAssertEqual(ClaudePane.left(done: nil, files: ["a", "b"]), "The changes to 2 files are still in your project.")
        XCTAssertEqual(ClaudePane.left(done: (0, 1), files: []), "The mark isn’t done. Nothing was changed in your project.")
    }

    /// Every button of a request is there, does its one thing, and Return presses none.
    func testTheRequestCards() async throws {
        let run = try await start(FakeClaude.recorded("command-question"))
        _ = try await request(run)
        assistive(true)
        defer { assistive(false) }
        let host = NSHostingView(rootView: ClaudePane(run: run, runs: runs, marks: nil, isPaused: false).frame(width: 640, height: 600))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await settle(0.6)
        XCTAssertTrue(shows(window, "Allow this command?"))
        XCTAssertTrue(shows(window, "touch made.txt"))
        XCTAssertTrue(shows(window, "Always allows: Bash(touch made.txt)"))
        for label in ["Allow", "Always Allow in it's a shop", "Deny"] { XCTAssertTrue(elements(window).contains { $0.label == label && $0.enabled }, label) }
        XCTAssertNil(window.defaultButtonCell)
        let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                     characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        XCTAssertFalse(window.performKeyEquivalent(with: enter))
        try await settle(0.3)
        XCTAssertTrue(fake.replies.isEmpty)
        try await press(window, "Deny")
        try await waitUntil("the question") { self.shows(window, "Claude has a question") }
        XCTAssertEqual(fake.replies[0]["behavior"] as? String, "deny")
        try await press(window, "Spaces")
        try await waitUntil("done") { run.state == .done }
        XCTAssertTrue(shows(window, "You answered"))
    }
}

/// Task 10: one session, two views.
@MainActor
final class RunSwitchTests: XCTestCase {
    var base: URL!
    var fake: FakeClaude!
    var runs: AgentRuns { fake.runs }

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        fake = try FakeClaude(base)
        fake.store.trust(fake.path())
    }

    override func tearDown() async throws {
        await fake.runs.stopAll()
        try? FileManager.default.removeItem(at: base)
    }

    /// The session's file, as Claude Code writes it.
    func session(_ lines: [String]) throws {
        let file = base.appendingPathComponent("session.jsonl")
        try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        runs.sessionFile = { _ in file }
    }

    static let kept = [
        #"{"type":"summary","summary":"x"}"#,
        #"{"type":"user","message":{"role":"user","content":"<command-message>recorder:last</command-message>"}}"#,
        #"{"type":"user","isMeta":true,"message":{"role":"user","content":[{"type":"text","text":"the skill"}]}}"#,
        #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hello"}]}}"#,
        #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Edit","input":{"file_path":"/w/a.txt"}}]}}"#,
        #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]},"toolUseResult":{"structuredPatch":[{"lines":["-a","+b"]}]}}"#,
        #"{"type":"user","message":{"role":"user","content":"Continue."}}"#,
        #"{"type":"assistant","message":{"model":"<synthetic>","content":[{"type":"text","text":"No response requested."}]}}"#,
        #"{"type":"user","message":{"role":"user","content":"And the title"}}"#,
        #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"npm test"}}]}}"#,
        #"{"type":"assistant","error":"rate_limit","isApiErrorMessage":true,"message":{"content":[{"type":"text","text":"Limit"}]}}"#,
    ]

    func shown(_ run: AgentRun) -> [String] {
        (run.stream?.entries ?? []).compactMap { entry in
            switch entry.kind {
            case let .claude(t): t
            case let .user(t): "You: " + t
            case let .step(s): s.isRunning ? nil : s.title
            }
        }
    }

    func testSwitchingWhileClaudeWorksAsksAndResumesTheSameSession() async throws {
        try fake.replay(FakeClaude.recorded("edits"))
        runs.start("A", in: fake.path(), command: "/recorder:last A")
        let run = try XCTUnwrap(runs.run(of: "A")), session = run.record.session
        try await waitUntil("a request") { run.state == .needsInput }
        runs.show("A", in: .terminal)
        XCTAssertEqual(runs.questions["A"], .switching("A", to: .terminal))
        XCTAssertTrue(run.stream!.isRunning, "nothing ends before the answer")
        runs.answer("A", yes: false)
        XCTAssertEqual(run.record.view, .claude)
        XCTAssertEqual(run.state, .needsInput)

        runs.show("A", in: .terminal)
        runs.answer("A", yes: true)
        try await waitUntil("in the terminal") { self.fake.calls.count == 2 }
        XCTAssertTrue(fake.replies.isEmpty, "the request isn't answered by switching")
        XCTAssertEqual(Array(fake.calls[1][2...5]), ["--resume", session, "--permission-mode", "manual"])
        XCTAssertEqual(fake.calls[1].last, "Continue.")
        XCTAssertEqual(run.record.view, .terminal)
        XCTAssertEqual(run.state, .working)

        // And back, with what the terminal did.
        try fake.say([(session, "busy")])
        try await waitUntil("listed") { run.terminal?.wasListed == true }
        try self.session(Self.kept)
        try fake.replay(["<", AgentStreamTests.said("Going on"), AgentStreamTests.done])
        runs.show("A", in: .claude)
        try fake.say([])
        runs.answer("A", yes: true)
        try await waitUntil("done") { run.state == .done }
        XCTAssertEqual(fake.calls.count, 3)
        XCTAssertEqual(Array(fake.calls[2].suffix(2)), ["--resume", session])
        XCTAssertFalse(run.terminal!.isRunning, "one process at a time")
        XCTAssertEqual(shown(run), ["Hello", "Edited a.txt", "You: And the title", "Going on"])
    }

    func testADoneRunSwitchesWithoutAskingOrGoingOn() async throws {
        try fake.replay(["<", AgentStreamTests.said("Hi"), AgentStreamTests.done])
        runs.start("A", in: fake.path(), command: "/recorder:last A")
        let run = try XCTUnwrap(runs.run(of: "A"))
        try await waitUntil("done") { run.state == .done }
        runs.show("A", in: .terminal)
        XCTAssertNil(runs.questions["A"])
        try await waitUntil("in the terminal") { self.fake.calls.count == 2 }
        XCTAssertEqual(fake.calls[1].last, #"{"theme":"auto"}"#, "no message")
        XCTAssertEqual(run.state, .done)
        try fake.say([(run.record.session, "idle")])
        try await waitUntil("listed") { run.terminal?.wasListed == true }

        try session(Self.kept)
        runs.show("A", in: .claude)
        await runs.transcript(of: run)
        XCTAssertEqual(shown(run), ["Hello", "Edited a.txt", "You: And the title"])
        XCTAssertEqual(fake.calls.count, 2, "looking starts nothing")
        try await waitUntil("the terminal ended") { run.terminal?.isRunning == false }
        try fake.say([])
        try fake.replay(["<", AgentStreamTests.done])
        runs.send("A", "More")
        try await waitUntil("sent") { self.fake.messages.last == "More" }
        XCTAssertEqual(shown(run).last, "You: More")
    }

    func testAStoppedRunOpenedInTheTerminalStaysStoppedAndCanContinue() async throws {
        try fake.replay(FakeClaude.recorded("edits"))
        runs.start("A", in: fake.path(), command: "/recorder:last A")
        let run = try XCTUnwrap(runs.run(of: "A"))
        try await waitUntil("a request") { run.state == .needsInput }
        runs.stop("A")
        runs.show("A", in: .terminal)
        try await waitUntil("in the terminal") { self.fake.calls.count == 2 }
        XCTAssertEqual(run.state, .stopped)
        try fake.say([])
        runs.resume("A")
        try await waitUntil("continued") { self.fake.calls.count == 3 }
        XCTAssertEqual(fake.calls[2].last, "Continue.")
        XCTAssertEqual(run.state, .working)
    }

    /// What happened in the Terminal app is in the log once the run goes on here, and a message being typed survives the views.
    func testContinueHereReadsTheLogAgainAndKeepsTheDraft() async throws {
        try fake.replay(["<", AgentStreamTests.said("Hi"), AgentStreamTests.done])
        runs.start("A", in: fake.path(), command: "/recorder:last A")
        let run = try XCTUnwrap(runs.run(of: "A"))
        try await waitUntil("done") { run.state == .done }
        run.draft = "Also the"
        runs.openScript = { _ in }
        runs.openInTerminalApp("A")
        try session(Self.kept)
        runs.resume("A")
        try await waitUntil("here again") { self.fake.calls.count == 2 && run.stream?.isRunning == true }
        XCTAssertEqual(shown(run).prefix(3), ["Hello", "Edited a.txt", "You: And the title"])
        try await waitUntil("done") { run.state == .done }
        runs.show("A", in: .terminal)
        try await waitUntil("in the terminal") { self.fake.calls.count == 3 }
        XCTAssertEqual(run.draft, "Also the")
    }

    func testStartUsesTheViewUsedLast() async throws {
        try fake.replay(["<", AgentStreamTests.said("Hi"), AgentStreamTests.done])
        runs.start("A", in: fake.path(), command: "/recorder:last A")
        XCTAssertEqual(runs.run(of: "A")?.record.view, .claude, "the first time")
        try await waitUntil("done") { self.runs.run(of: "A")?.state == .done }
        runs.show("A", in: .terminal)
        runs.start("B", in: fake.path(), command: "/recorder:last B")
        XCTAssertEqual(runs.run(of: "B")?.record.view, .terminal)
    }

    /// After a relaunch the log comes from the session's file, and nothing starts.
    /// With VoiceOver on, reading a message of the user's own ended the app: a label on text that can be selected asks itself.
    func testVoiceOverReadsTheUsersMessages() async throws {
        try session([#"{"type":"user","message":{"role":"user","content":"And the title"}}"#])
        runs.restore(RunRecord(session: "s", project: fake.path(), command: "/recorder:last A", view: .claude, state: .done, startedAt: .now, began: true), of: "A")
        let run = try XCTUnwrap(runs.run(of: "A"))
        await runs.transcript(of: run)
        assistive(true)
        defer { assistive(false) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ClaudePane(run: run, runs: runs, marks: nil, isPaused: false))
        window.orderBack(nil)
        defer { window.close() }
        for _ in 0..<5 {
            XCTAssertTrue(shows(window, "And the title"))
            try await settle(0.1)
        }
        XCTAssertTrue(elements(window).contains { $0.label == "You" })
    }

    func testTheLogAfterARelaunch() async throws {
        try fake.replay(FakeClaude.recorded("edits"))
        runs.start("A", in: fake.path(), command: "/recorder:last A")
        try await waitUntil("a request") { self.runs.run(of: "A")?.state == .needsInput }
        let again = FakeClaude.runs(base, fake.store), run = try XCTUnwrap(again.run(of: "A"))
        try session(Self.kept)
        again.sessionFile = runs.sessionFile
        await again.transcript(of: run)
        XCTAssertEqual(shown(run), ["Hello", "Edited a.txt", "You: And the title"])
        XCTAssertEqual(run.state, .stopped)
        XCTAssertEqual(fake.calls.count, 1)
    }
}
