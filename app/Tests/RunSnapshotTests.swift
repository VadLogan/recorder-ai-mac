import SwiftUI
import XCTest
@testable import Recorder

/// Design 021/02–05 and 02T–05T, light and dark, to compare with the artboards. Skipped unless RECORDER_SNAPSHOTS names an
/// output folder.
@MainActor
final class RunSnapshotTests: XCTestCase {
    let made = HandOffCardTests()
    var fake: FakeClaude!
    var out: URL!
    static let size = NSSize(width: 1000, height: 868)

    override func setUp() async throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try await made.setUp()
        fake = try FakeClaude(made.base, projects: ["shop-web", "shop-api"])
        fake.store.trust(fake.path(1))
    }

    override func tearDown() async throws {
        guard out != nil else { return }
        await fake.runs.stopAll()
        try await made.tearDown()
    }

    /// The terminal draws only in a window that is on screen, so it is put behind everything for a moment.
    func shot(_ view: some View, _ name: String, _ size: NSSize = size) async throws {
        for dark in [false, true] {
            let host = NSHostingView(rootView: view.foregroundStyle(Palette.cream).background(Palette.window))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.orderBack(nil)
            try await Task.sleep(for: .seconds(0.7))
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            // `cacheDisplay` leaves out the terminal's own backing layer, so its colour goes under what was drawn.
            if let context = NSGraphicsContext(bitmapImageRep: rep) {
                context.cgContext.setBlendMode(.destinationOver)
                context.cgContext.setFillColor(NSColor(hex: dark ? 0x0B0C0E : 0xFFFFFF).cgColor)
                context.cgContext.fill(CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
                context.flushGraphics()
            }
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: out.appendingPathComponent("021-\(name)-\(dark ? "dark" : "light").png"))
            window.close()
        }
    }

    func page(_ job: ProcessingJob, _ marks: MarksModel?, paused: Bool = false) throws -> RunPage {
        RunPage(run: try XCTUnwrap(fake.runs.run(of: job.itemID)), runs: fake.runs, title: "Login flow fixes", player: PlayerModel(), marks: marks, isPaused: paused)
    }

    /// 02T, 03T and 04T's stopped terminal.
    func testTerminal() async throws {
        let job = try made.job(), runs = fake.runs, project = fake.path(1)
        FakeClaude.defaults(made.base).set("terminal", forKey: AgentRuns.viewKey)
        let marks = try XCTUnwrap(MarksModel(dir: job.folder, size: CGSize(width: 1280, height: 800)))
        _ = await Command.run("/bin/sh", ["-c", "git init -q; echo '<Button>\n  Submit\n</Button>' > LoginForm.tsx; git add .; git -c user.name=t -c user.email=t@t commit -qm x"], in: project)
        runs.start(job.itemID, in: project, command: HandOffCard.command(job, .left([2, 3])))
        let run = try XCTUnwrap(runs.run(of: job.itemID))
        try await waitUntil("started") { !self.fake.calls.isEmpty }
        run.terminal?.view.feed(text: "\u{1b}[1mClaude Code\u{1b}[0m \u{1b}[90mv2.1.358\u{1b}[0m\r\n\r\n\u{1b}[32m●\u{1b}[0m \u{1b}[1mBash\u{1b}[0m(npm test)\r\n  └ \u{1b}[31m1 failed\u{1b}[0m, \u{1b}[34m41 passed\u{1b}[0m\r\n")
        _ = await Command.run("/bin/sh", ["-c", "echo '<Button>\n  Sign in\n</Button>' > LoginForm.tsx; printf 'a\nb\n' > useLogin.test.ts"], in: project)
        try fake.say([(run.record.session, "busy")])
        try await waitUntil("listed") { run.record.began }
        try await shot(try page(job, marks), "terminal-working")
        try fake.say([(run.record.session, "waiting")])
        try await waitUntil("waiting") { run.state == .needsInput }
        try await shot(try page(job, marks), "terminal-input")
        try fake.say([(run.record.session, "idle")])
        try await waitUntil("done") { run.state == .done }
        try await shot(try page(job, marks), "terminal-done")
        try fake.say([(run.record.session, "busy")])
        try await waitUntil("working") { run.state == .working }
        runs.stop(job.itemID)
        try await shot(try page(job, marks), "terminal-stopped")
    }

    /// 04: questions and alerts, and the sidebar rows.
    func testQuestionsAndRows() async throws {
        let launch = RunLaunch(item: "A", project: fake.path(1), view: .claude, command: "")
        let runs = fake.runs
        runs.find = { nil }
        fake.store.trust(fake.path(1))
        runs.start("A", in: fake.path(1), command: "/recorder:last A")
        let run = try XCTUnwrap(runs.run(of: "A"))
        func row(_ title: String, _ state: RunState?) -> some View {
            SidebarRow(item: SidebarItem(id: title, kind: .recording, title: title, createdAt: .now, durationSec: 220, state: .ready, sizeBytes: 1,
                                         marks: .partial(1, of: 3), url: made.base, run: state), read: true, project: "shop-web")
        }
        let view = HStack(alignment: .top, spacing: 40) {
            VStack(spacing: 20) {
                RunQuestionCard(question: .trust(launch), runs: runs)
                RunQuestionCard(question: .busy(launch, other: "Settings page typo"), runs: runs)
            }
            VStack(spacing: 20) {
                RunProblemCard(problem: .notInstalled, run: run, runs: runs)
                RunProblemCard(problem: .signedOut, run: run, runs: runs)
                RunProblemCard(problem: .usageLimit(Calendar.current.date(bySettingHour: 17, minute: 0, second: 0, of: .now)), run: run, runs: runs)
            }
            VStack(alignment: .leading, spacing: 14) {
                row("Working", .working); row("Input", .needsInput); row("Done", .done); row("Stopped", .stopped); row("No run", nil)
            }
            .frame(width: 260, alignment: .leading)
        }
        try await shot(view.padding(28), "states", NSSize(width: 1240, height: 420))
    }

    /// 02, 03 and 05: the log with a request, a question, and done; 04's stopped run.
    func testClaude() async throws {
        let job = try made.job(), runs = fake.runs, project = fake.path(1)
        let marks = try XCTUnwrap(MarksModel(dir: job.folder, size: CGSize(width: 1280, height: 800)))
        func line(_ json: String) -> String { json.replacingOccurrences(of: "\n", with: "") }
        func use(_ id: String, _ name: String, _ input: String) -> String {
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
        }
        func result(_ id: String, _ content: String, _ more: String = "null") -> String {
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","content":\#(content)}]},"tool_use_result":\#(more)}"#
        }
        func ask(_ id: String, _ name: String, _ input: String, _ more: String = "[]") -> String {
            #"{"type":"control_request","request_id":"\#(id)","request":{"subtype":"can_use_tool","tool_name":"\#(name)","input":\#(input),"permission_suggestions":\#(more)}}"#
        }
        let image = #"{"type":"image"}"#
        let edit = #"{"file_path":"\#(project)/src/login/LoginForm.tsx","old_string":"<Button type=\"submit\">\n  Submit\n</Button>","new_string":"<Button type=\"submit\">\n  Sign in\n</Button>"}"#
        let question = #"{"questions":[{"question":"After a wrong password, should the password stay filled in?","options":[{"label":"Keep it","description":"The user can fix a typo."},{"label":"Clear it","description":"The user types it again."}]}]}"#
        let recorder = "mcp__plugin_recorder_recorder__"
        try fake.replay([
            "<", use("1", recorder + "get_recording", #"{"marks":[2,3]}"#), result("1", "[" + Array(repeating: image, count: 12).joined(separator: ",") + "]"),
            AgentStreamTests.said("Two marks are left. Mark 2: the button should say “Sign in”. Mark 3: the spinner never stops after a wrong password. I’ll start with mark 2."),
            use("2", "Grep", #"{"pattern":"Submit"}"#), result("2", #""x""#), use("3", "Read", #"{"file_path":"a"}"#), result("3", #""x""#),
            use("4", "Edit", edit), ask("r1", "Edit", edit), "<",
            result("4", #""ok""#, #"{"structuredPatch":[{"lines":[" <Button type=\"submit\">","-  Submit","+  Sign in"," </Button>"]}]}"#),
            use("5", recorder + "mark_recording_done", #"{"marks":[2]}"#), result("5", #""ok""#),
            AgentStreamTests.said("The spinner is only turned off after a successful sign-in. I’ll turn it off after an error too."),
            use("6", "AskUserQuestion", question), ask("r2", "AskUserQuestion", question), "<",
            result("6", #""ok""#, String(question.dropLast()) + #","answers":{"After a wrong password, should the password stay filled in?":"Keep it"}}"#),
            use("7", "Bash", #"{"command":"npm test","description":"Runs the tests"}"#),
            ask("r3", "Bash", #"{"command":"npm test","description":"Runs the tests"}"#,
                #"[{"type":"addRules","behavior":"allow","destination":"localSettings","rules":[{"toolName":"Bash","ruleContent":"npm test:*"}]}]"#), "<",
            result("7", #""42 passed""#),
            AgentStreamTests.said("**Both marks are done.** The button now says “Sign in”, and the spinner stops when the password is wrong. I added a test for the wrong-password case."),
            AgentStreamTests.done,
        ].map(line))
        runs.start(job.itemID, in: project, command: HandOffCard.command(job, .left([2, 3])))
        let run = try XCTUnwrap(runs.run(of: job.itemID))
        func request(_ id: String) async throws { try await waitUntil(id) { run.stream?.requests.first?.id == id } }
        try await request("r1")
        try await shot(try page(job, marks), "claude-edit")
        run.stream?.allow("r1")
        try await request("r2")
        try await shot(try page(job, marks), "claude-question")
        run.stream?.answer("Keep it")
        try await request("r3")
        try await shot(try page(job, marks), "claude-command")
        runs.show(job.itemID, in: .terminal)
        try await shot(try page(job, marks), "claude-switch", NSSize(width: 1000, height: 700))
        runs.answer(job.itemID, yes: false)
        run.stream?.allow("r3")
        try await waitUntil("done") { run.state == .done }
        try await shot(try page(job, marks), "claude-done")
        runs.send(job.itemID, "Make the button blue as well")
        try await waitUntil("working") { run.state == .working }
        try await shot(try page(job, marks), "claude-working")
        runs.stop(job.itemID)
        try await shot(try page(job, marks), "claude-stopped")
    }

    /// Task 11: a long plan, the mode in amber once it asks less, and a refused one.
    func testModes() async throws {
        let job = try made.job(), runs = fake.runs, project = fake.path(1)
        let marks = try XCTUnwrap(MarksModel(dir: job.folder, size: CGSize(width: 1280, height: 800)))
        let steps = (1...14).map { "\($0). Change step \($0) of the form in `src/login/LoginForm.tsx`, and run its test." }.joined(separator: "\\n")
        let plan = "# Login flow fixes\\n\\nThe button says “Submit” and the spinner never stops after a wrong password.\\n\\n\(steps)"
        fake.store.setMode(.plan, of: project)
        try fake.replay([
            "<", #"{"type":"system","subtype":"init","permissionMode":"plan"}"#, AgentStreamTests.said("I’ll read the form first, then write a plan."),
            #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"ExitPlanMode","input":{"plan":"\#(plan)"}}}"#, "<",
            #"{"type":"system","subtype":"status","permissionMode":"acceptEdits"}"#, AgentStreamTests.said("I start with the button."), "<",
            #"{"type":"control_response","response":{"subtype":"error","request_id":"mode-1","error":"Cannot set permission mode to auto: auto mode disabled by settings"}}"#,
        ])
        runs.start(job.itemID, in: project, command: HandOffCard.command(job, .left([2, 3])))
        let run = try XCTUnwrap(runs.run(of: job.itemID))
        try await waitUntil("a plan") { run.stream?.requests.isEmpty == false }
        try await shot(try page(job, marks), "mode-plan")
        run.stream?.allow("r1", .goOn(.acceptEdits))
        try await waitUntil("approved") { run.record.mode == .acceptEdits }
        runs.choose(.auto, for: job.itemID)
        try await waitUntil("refused") { run.refusal != nil }
        try await shot(try page(job, marks), "mode-refused")
    }
}
