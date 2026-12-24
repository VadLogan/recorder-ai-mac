import SwiftUI
import XCTest
@testable import Recorder

/// Spec 021: the hand-off card: what to hand over, the command for it, the project it shows, and when Copy works.
@MainActor
final class HandOffCardTests: XCTestCase {
    let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("schema/fixtures")
    var base: URL!
    var window: NSWindow?

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("agent"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        assistive(false)
        window?.close()
        try? FileManager.default.removeItem(at: base)
    }

    /// A recording's or meeting's package; the sample recording has three marks, the first done.
    func job(_ fixture: String = "sample-recording") throws -> ProcessingJob {
        let dir = base.appendingPathComponent(fixture)
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent(fixture), to: dir)
        return ProcessingJob(package: dir)
    }

    /// Projects whose folders exist, last used first, each with its number of live sessions.
    func store(_ projects: [(String, Int)] = []) throws -> ProjectStore {
        var pid = 0
        for (i, (name, sessions)) in projects.enumerated() {
            let path = base.appendingPathComponent("work/" + name).path
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            for _ in 0..<sessions {
                pid += 1
                try #"{"pid":\#(pid),"client":"claude-code","startedAt":"2026-12-20T1\#(9 - i):00:00Z","reading":null,"project":"\#(path)"}"#
                    .write(to: base.appendingPathComponent("agent/\(pid).json"), atomically: true, encoding: .utf8)
            }
        }
        return ProjectStore(file: base.appendingPathComponent("projects.json"),
                            agent: AgentMonitor(dir: base.appendingPathComponent("agent"), isAlive: { _ in true }))
    }

    /// Runs of a `claude` that is never there.
    func runs(_ store: ProjectStore) -> AgentRuns {
        let runs = AgentRuns(file: base.appendingPathComponent("runs.json"), projects: store,
                             defaults: UserDefaults(suiteName: base.appendingPathComponent("preferences").path)!)
        runs.find = { nil }
        runs.sessionFile = { _ in nil }
        return runs
    }

    func show(_ card: HandOffCard) async throws -> NSWindow {
        assistive(true)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: card)
        self.window = window
        try await settle()
        return window
    }

    func testWhatToHandOver() {
        func titles(_ selected: Int?, _ left: [Int], _ total: Int) -> [String] {
            HandOffScope.options(selected: selected, left: left, of: total).map(\.title)
        }
        XCTAssertEqual(titles(2, [2, 3], 3), ["Mark 2", "What’s left · 2", "All 3"])
        XCTAssertEqual(titles(nil, [2, 3], 3), ["What’s left · 2", "All 3"], "no mark selected")
        XCTAssertEqual(titles(1, [1, 2, 3], 3), ["Mark 1", "All 3"], "none done")
        XCTAssertEqual(titles(1, [], 3), ["Mark 1", "All 3"], "all done")
        XCTAssertEqual(titles(nil, [], 0), [], "no marks, no control")

        let options = HandOffScope.options(selected: 2, left: [2, 3], of: 3)
        XCTAssertEqual(HandOffScope.current(options, picked: nil), .left([2, 3]), "the default is what's left")
        XCTAssertEqual(HandOffScope.current(HandOffScope.options(selected: 1, left: [1, 2, 3], of: 3), picked: nil), .all(3))
        XCTAssertEqual(HandOffScope.current(options, picked: .mark), .mark(2))
        XCTAssertEqual(HandOffScope.current(HandOffScope.options(selected: nil, left: [], of: 3), picked: .left), .all(3), "all done since")
        XCTAssertNil(HandOffScope.current([], picked: .all))
    }

    func testCommandsAlwaysNameTheItem() throws {
        let recording = try job(), id = recording.itemID
        XCTAssertEqual(HandOffCard.command(recording), "/recorder:last \(id)")
        XCTAssertEqual(HandOffCard.command(recording, .all(3)), "/recorder:last \(id)")
        XCTAssertEqual(HandOffCard.command(recording, .left([2, 3])), "/recorder:last \(id) 2 3")
        XCTAssertEqual(HandOffCard.command(recording, .mark(2)), "/recorder:last \(id) 2")
        let meeting = try job("sample-meeting")
        XCTAssertEqual(HandOffCard.command(meeting), "/recorder:meeting \(meeting.itemID)")
    }

    func testTheLineUnderTheCommand() {
        XCTAssertEqual(HandOffCard.hint(project: "shop-web", sessions: 2), "2 sessions are open in shop-web. To use one of them, copy the command.")
        XCTAssertEqual(HandOffCard.hint(project: "shop-web", sessions: 1), "1 session is open in shop-web. To use it, copy the command.")
        XCTAssertEqual(HandOffCard.hint(project: "shop-web", sessions: 0), "Claude Code runs here, in shop-web. It asks before it changes anything.")
        XCTAssertEqual(HandOffCard.hint(project: "shop-web", sessions: 0, mode: .plan),
                       "Claude Code runs here, in shop-web. It changes nothing until you approve its plan.")
        for mode in RunMode.allCases where mode != .manual {
            XCTAssertFalse(HandOffCard.hint(project: "shop-web", sessions: 0, mode: mode).contains("asks before"), "only true in Manual")
        }
        XCTAssertEqual(HandOffCard.hint(project: nil, sessions: 0), "Pick a project to start Claude Code, or paste the command into it yourself.")
    }

    func testThePageShowsTheLastUsedProjectAndTheScopeSetsTheCommand() async throws {
        let job = try job(), store = try store([("shop-web", 2), ("shop-api", 1)]), id = job.itemID
        let marks = try XCTUnwrap(MarksModel(dir: job.folder, size: CGSize(width: 1280, height: 800)))
        let window = try await show(HandOffCard(job: job, projects: store, runs: runs(store), marks: marks))
        XCTAssertTrue(shows(window, "Project: shop-web"))
        XCTAssertTrue(shows(window, "2 sessions are open in shop-web."))
        XCTAssertNil(store.link(of: id), "showing it links nothing")
        XCTAssertTrue(try element(window, "Copy /recorder:last \(id) 2 3").enabled, "what's left by default")
        try await press(window, "All 3")
        XCTAssertTrue(elements(window).contains { $0.label == "Copy /recorder:last \(id)" })
        try await press(window, "Mark 1")
        XCTAssertTrue(elements(window).contains { $0.label == "Copy /recorder:last \(id) 1" })

        store.link(id, to: store.projects[1].path)
        try await settle()
        XCTAssertTrue(shows(window, "Project: shop-api"))
        store.link(id, to: nil)
        try await settle()
        XCTAssertTrue(shows(window, "Project: No project"))
        XCTAssertTrue(try element(window, "Copy /recorder:last").enabled, "No project can be copied too")
        XCTAssertFalse(try element(window, "Start Claude Code").enabled, "but not started")
    }

    func testCopyWaitsUntilTheItemIsReadyAndNotBeingSecured() async throws {
        let dir = base.appendingPathComponent(".01JEB5R2X0Q8M4N7T9V3W6Y1ZK.partial")
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("sample-recording"), to: dir)
        let store = try store()
        var window = try await show(HandOffCard(job: ProcessingJob(partial: dir), projects: store, runs: runs(store)))
        XCTAssertFalse(try element(window, "Copy /recorder:last 01JEB5R2X0Q8M4N7T9V3W6Y1ZK").enabled)
        XCTAssertTrue(shows(window, "Available when the package is ready."))
        XCTAssertTrue(shows(window, "Pick the folder this recording is about"), "no projects yet")
        XCTAssertFalse(elements(window).contains { $0.label == "Start Claude Code" }, "Choose Folder… takes its place")
        window.close()
        window = try await show(HandOffCard(job: try job(), projects: store, runs: runs(store), isPaused: true))
        XCTAssertFalse(elements(window).contains { $0.label == "Start Claude Code" && $0.enabled })
        XCTAssertFalse(try element(window, "Copy /recorder:last").enabled)
        XCTAssertTrue(shows(window, "Paused: Claude can’t open this recording until you finish or cancel."))
    }

    func testAFolderThatIsNotAProject() async throws {
        let job = try job(), store = try store([("shop-web", 1)])
        let downloads = base.appendingPathComponent("Downloads").path, repo = base.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        var window = try await show(HandOffCard(job: job, projects: store, runs: runs(store), folder: .unsure(downloads)))
        XCTAssertTrue(shows(window, "“Downloads” doesn’t look like a project"))
        try await press(window, "Start Anyway")
        XCTAssertEqual(store.link(of: job.itemID), ProjectLink(path: downloads, manual: true))
        XCTAssertFalse(shows(window, "doesn’t look like a project"))
        window.close()

        window = try await show(HandOffCard(job: job, projects: store, runs: runs(store), folder: .refused("/System")))
        XCTAssertTrue(shows(window, "“System” can’t be used"))
        XCTAssertFalse(elements(window).contains { $0.label == "Start Anyway" }, "no way past")
        store.pickFolder = { repo }
        try await press(window, "Choose Another…")
        XCTAssertEqual(store.project(of: job.itemID)?.name, "repo")
        XCTAssertFalse(shows(window, "can’t be used"))
    }

    func testStartLinksTheItemAndRunsTheScopesCommand() async throws {
        let job = try job(), store = try store([("shop-web", 1)]), runs = runs(store), path = store.projects[0].path
        let marks = try XCTUnwrap(MarksModel(dir: job.folder, size: CGSize(width: 1280, height: 800)))
        let window = try await show(HandOffCard(job: job, projects: store, runs: runs, marks: marks))
        try await press(window, "Start Claude Code")
        XCTAssertEqual(store.link(of: job.itemID), ProjectLink(path: path, manual: true), "Start is a manual link")
        XCTAssertTrue(shows(window, "Let Claude Code work in shop-web?"), "asked right there")
        XCTAssertNil(runs.run(of: job.itemID), "nothing starts before the answer")
        try await press(window, "Trust and Start")
        XCTAssertEqual(store.link(of: job.itemID), ProjectLink(path: path, manual: true))
        let record = try XCTUnwrap(runs.run(of: job.itemID)?.record)
        XCTAssertEqual(record.command, "/recorder:last \(job.itemID) 2 3")
        XCTAssertEqual(record.project, path)
        XCTAssertEqual(record.marks, [2, 3])
        XCTAssertEqual(runs.run(of: job.itemID)?.problem, .notInstalled)
    }
}
