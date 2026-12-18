import XCTest
@testable import Recorder

/// 034 (from 018's guide tests): progress text, prompts, ticking by hand and editing What to fix, against copies of
/// schema/fixtures/sample-recording (3 marks, mark 1 done by Claude, mark 3 without words).
final class MarksAfterRecordingTests: XCTestCase {
    let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("schema/fixtures/sample-recording")
    let id = "01JEB5R2X0Q8M4N7T9V3W6Y1ZK"
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture, to: dir)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    var dir: URL { root.appendingPathComponent(id) }
    var progressURL: URL { dir.appendingPathComponent("progress.json") }
    func recording() throws -> Recording { try XCTUnwrap(Library.scan(root).first) }
    func writeProgress(_ json: String) throws { try Data(json.utf8).write(to: progressURL) }

    func testProgressSummary() throws {
        // partial: the fixture
        XCTAssertEqual(try recording().markState, .partial(1, of: 3))
        XCTAssertEqual(try recording().markState.text, "1 of 3 done")
        XCTAssertTrue(try recording().status(of: 1).hasPrefix("Done · by Claude, "))
        XCTAssertEqual(try recording().status(of: 2), "To do")

        // none: no progress.json
        try FileManager.default.removeItem(at: progressURL)
        XCTAssertEqual(try recording().markState, .notStarted(of: 3))
        XCTAssertEqual(try recording().markState.text, "0 of 3 done")

        // all
        try writeProgress(#"{"marks":{"1":{"done":true,"by":"claude","at":"2026-12-05T15:52:10Z"},"2":{"done":true,"by":"user","at":"2026-12-05T16:00:00Z"},"3":{"done":true,"by":"user","at":"2026-12-05T16:00:00Z"}}}"#)
        XCTAssertEqual(try recording().markState, .done)
        XCTAssertEqual(try recording().markState.text, "Done")
        XCTAssertEqual(try recording().status(of: 2), "Done · by you")

        // unticked: an entry with done false counts as to do
        try writeProgress(#"{"marks":{"1":{"done":false,"by":"user","at":"2026-12-05T16:00:00Z"}}}"#)
        XCTAssertEqual(try recording().markState, .notStarted(of: 3))
        XCTAssertEqual(try recording().status(of: 1), "To do")
    }

    func testRecordingWithoutMarksHasNone() throws {
        for name in ["marks.json", "progress.json"] { try FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
        XCTAssertFalse(try recording().hasMarks)
    }

    func testPromptForWhatsLeftListsOnlyMarksToDo() throws {
        XCTAssertEqual(try recording().promptForLeft, "/recorder:last \(id) 2 3")
        XCTAssertEqual(try recording().promptForAll, "/recorder:last \(id)")
        try FileManager.default.removeItem(at: progressURL)
        XCTAssertEqual(try recording().promptForLeft, "/recorder:last \(id) 1 2 3")
        try recording().set([1, 2, 3], done: true)
        XCTAssertNil(try recording().promptForLeft)
        // The window's per-mark prompt for the latest recording.
        XCTAssertEqual(Recording.prompt(nil, marks: [2]), "/recorder:last 2")
    }

    func testTickingByHandWritesUserAndKeepsClaudesEntries() throws {
        let claude = try XCTUnwrap(recording().progress.marks["1"])
        try recording().set([2], done: true)

        let progress = try recording().progress
        XCTAssertEqual(progress.marks["1"], claude)
        XCTAssertEqual(progress.marks["2"]?.done, true)
        XCTAssertEqual(progress.marks["2"]?.by, .user)
        let raw = try String(contentsOf: progressURL, encoding: .utf8)
        XCTAssertTrue(raw.contains(#""by" : "user""#), raw)
        XCTAssertTrue(raw.contains(#""by" : "claude""#), raw)

        try recording().set([2], done: false)
        XCTAssertEqual(try recording().progress.marks["2"]?.done, false)
        XCTAssertEqual(try recording().progress.marks["2"]?.by, .user)
        XCTAssertEqual(try recording().markState, .partial(1, of: 3))
    }

    @MainActor
    func testWindowToggleWritesUserAndKeepsClaudesEntries() throws {
        let model = try XCTUnwrap(MarksModel(dir: dir, size: CGSize(width: 1280, height: 800)))
        let claude = try XCTUnwrap(model.progress.marks["1"])
        model.toggleDone(2)
        XCTAssertNil(model.error)
        let progress = try MarkProgress.load(from: dir)
        XCTAssertEqual(progress.marks["1"], claude)
        XCTAssertEqual(progress.marks["2"]?.by, .user)
        XCTAssertTrue(model.isDone(2))
        model.toggleDone(2)
        XCTAssertFalse(try MarkProgress.load(from: dir).isDone(2))
    }

    @MainActor
    func testEditingFixWritesOnlyThatMarksFix() throws {
        let before = try RecordingMark.load(from: dir)
        let model = try XCTUnwrap(MarksModel(dir: dir, size: CGSize(width: 1280, height: 800)))
        model.setFix("Show the real error.", of: 1)
        XCTAssertNil(model.error)
        var expected = before
        expected[0].fix = "Show the real error."
        XCTAssertEqual(try RecordingMark.load(from: dir), expected, "only mark 1's fix changed")
        XCTAssertEqual(model.items[0].fix, "Show the real error.")
        // Cleared: it falls back to what was typed, else said; the field keeps what is typed.
        model.setFix("  ", of: 1)
        XCTAssertEqual(try RecordingMark.load(from: dir)[0].fix, before[0].said)
        XCTAssertEqual(model.fix(of: model.items[0]), "  ")
        model.setFix("", of: 2)
        XCTAssertEqual(try RecordingMark.load(from: dir)[1].fix, before[1].typed)
        // Nothing but marks.json was rewritten into the package.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(),
                       try FileManager.default.contentsOfDirectory(atPath: fixture.path).sorted())
    }

    /// 042: a mark without words is in the strip with an empty fix; writing one touches only it, clearing it writes "".
    @MainActor
    func testEditingFixOfAMarkWithoutWordsWritesOnlyThatMark() throws {
        let before = try RecordingMark.load(from: dir)
        let model = try XCTUnwrap(MarksModel(dir: dir, size: CGSize(width: 1280, height: 800)))
        XCTAssertEqual(model.items.map(\.n), [1, 2, 3])
        XCTAssertEqual([model.items[2].said, model.items[2].fix], ["", ""])
        model.setFix("Make this heading the error text.", of: 3)
        XCTAssertNil(model.error)
        var expected = before
        expected[2].fix = "Make this heading the error text."
        XCTAssertEqual(try RecordingMark.load(from: dir), expected, "only mark 3's fix changed")
        model.setFix(" ", of: 3)
        XCTAssertEqual(try RecordingMark.load(from: dir), before, "cleared with nothing said: fix is empty again")
        XCTAssertEqual(model.fix(of: model.items[2]), " ")
    }

    @MainActor
    func testWithoutMarksThereIsNoMarksModel() throws {
        try FileManager.default.removeItem(at: dir.appendingPathComponent("marks.json"))
        XCTAssertNil(MarksModel(dir: dir, size: CGSize(width: 1280, height: 800)))
    }

    @MainActor
    func testSelectingAndFullScreenStepping() throws {
        let model = try XCTUnwrap(MarksModel(dir: dir, size: CGSize(width: 1280, height: 800)))
        XCTAssertEqual(model.selected, 1)
        XCTAssertEqual(model.items.map(\.heading), ["Mark 1 · Click on Create account · 0:08", "Mark 2 · Drawing · 0:15",
                                                     "Mark 3 · Drawing · 0:23"])
        model.openFullScreen(3)
        XCTAssertTrue(model.fullScreen)
        model.next()
        XCTAssertEqual(model.selected, 1, "wraps")
        model.previous()
        XCTAssertEqual(model.selected, 3)
        model.closeFullScreen()
        XCTAssertEqual(model.selected, 3, "the window keeps the mark last shown")
    }

    @MainActor
    func testLibraryAndWindowPickUpProgressWithinTwoSeconds() throws {
        let library = Library(root: root)
        let model = try XCTUnwrap(MarksModel(dir: dir, size: CGSize(width: 1280, height: 800)))
        XCTAssertEqual(library.recordings.first?.markState, .partial(1, of: 3))
        try writeProgress(#"{"marks":{"1":{"done":true,"by":"claude","at":"2026-12-05T15:52:10Z"},"2":{"done":true,"by":"claude","at":"2026-12-05T16:00:00Z"},"3":{"done":true,"by":"claude","at":"2026-12-05T16:00:00Z"}}}"#)
        model.reloadProgress()  // the window's 1 s loop
        XCTAssertTrue(model.isDone(2))
        let done = expectation(description: "recording done")
        done.assertForOverFulfill = false
        let poll = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { if library.recordings.first?.markState == .done { done.fulfill() } }
        }
        wait(for: [done], timeout: 2)
        poll.invalidate()
    }
}
