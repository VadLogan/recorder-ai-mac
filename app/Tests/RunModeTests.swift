import SwiftUI
import XCTest
@testable import Recorder

/// Spec 021, task 11: Claude Code's permission modes.
@MainActor
final class RunModeTests: XCTestCase {
    var base: URL!
    var fake: FakeClaude!
    var runs: AgentRuns { fake.runs }

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        fake = try FakeClaude(base, projects: ["it's a shop", "other"])
    }

    override func tearDown() async throws {
        await fake.runs.stopAll()
        try? FileManager.default.removeItem(at: base)
    }

    func start(_ mode: RunMode) async throws -> AgentRun {
        fake.store.setMode(mode, of: fake.path())
        let n = fake.calls.count
        runs.start("A", in: fake.path(), command: "/recorder:last A")
        try await waitUntil("started") { self.fake.calls.count > n && self.runs.run(of: "A") != nil }
        return try XCTUnwrap(runs.run(of: "A"))
    }

    /// The mode in the arguments of a start.
    func mode(_ call: Int) -> String? {
        let call = fake.calls[call]
        return call.firstIndex(of: "--permission-mode").map { call[$0 + 1] }
    }

    // MARK: What is kept

    func testTheFiveModesAndNoneThatSkipsTheChecks() throws {
        XCTAssertEqual(RunMode.allCases.map(\.rawValue), ["manual", "acceptEdits", "plan", "auto", "dontAsk"])
        XCTAssertNil(RunMode(reported: "bypassPermissions"))
        XCTAssertEqual(RunMode(reported: "default"), .manual)
        for mode in RunMode.allCases {
            XCTAssertEqual(RunMode(reported: mode.rawValue), mode)
            let all = AgentTerminal.arguments(resuming: true, session: "s", mode: mode, message: nil)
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

    // MARK: While it runs

    func testStopAndContinueKeepTheMode() async throws {
        for mode in RunMode.allCases {
            let n = fake.calls.count
            let run = try await start(mode)
            try fake.say([(run.record.session, "busy")])
            try await waitUntil("began") { run.record.began }
            XCTAssertEqual(self.mode(n), mode.rawValue)
            runs.stop("A")
            try fake.say([])
            // The project's choice for the next run doesn't move this one.
            fake.store.setMode(mode == .auto ? .manual : .auto, of: fake.path())
            runs.resume("A")
            try await waitUntil("continued") { self.fake.calls.count == n + 2 && run.terminal?.isRunning == true }
            XCTAssertEqual(self.mode(n + 1), mode.rawValue)
            XCTAssertEqual(run.record.mode, mode)
            runs.stop("A")
            await run.terminal?.ended()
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
        let run = try await start(.plan)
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
        try fake.say([])
        runs.resume("A")
        try await waitUntil("continued") { self.fake.calls.count == 2 }
        XCTAssertEqual(mode(1), "manual", "it goes on in the mode it was left in")
    }
}
