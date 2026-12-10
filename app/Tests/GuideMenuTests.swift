import XCTest
@testable import Recorder

/// 018: progress summary, prompts and ticking by hand, against copies of schema/fixtures/sample-guide (2 marks, mark 1 done by Claude).
final class GuideMenuTests: XCTestCase {
    let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("schema/fixtures/sample-guide")
    let id = "01JEB7A3K5M2P8R4T6V9W1X3YZ"
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture, to: root.appendingPathComponent(id))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    var progressURL: URL { root.appendingPathComponent(id).appendingPathComponent("progress.json") }
    func guide() throws -> GuideItem { try XCTUnwrap(Library.scanGuides(root).first) }
    func writeProgress(_ json: String) throws { try Data(json.utf8).write(to: progressURL) }

    func testProgressSummary() throws {
        // partial: the fixture
        XCTAssertEqual(try guide().state, .partial(1, of: 2))
        XCTAssertEqual(try guide().state.text, "1 of 2 done")
        XCTAssertTrue(try guide().status(of: 1).hasPrefix("Done · by Claude, "))
        XCTAssertEqual(try guide().status(of: 2), "To do")

        // none: no progress.json
        try FileManager.default.removeItem(at: progressURL)
        XCTAssertEqual(try guide().state, .notStarted(of: 2))
        XCTAssertEqual(try guide().state.text, "0 of 2 done")

        // all
        try writeProgress(#"{"marks":{"1":{"done":true,"by":"claude","at":"2026-12-05T15:52:10Z"},"2":{"done":true,"by":"user","at":"2026-12-05T16:00:00Z"}}}"#)
        XCTAssertEqual(try guide().state, .done)
        XCTAssertEqual(try guide().state.text, "Done")
        XCTAssertEqual(try guide().status(of: 2), "Done · by you")

        // unticked: an entry with done false counts as to do
        try writeProgress(#"{"marks":{"1":{"done":false,"by":"user","at":"2026-12-05T16:00:00Z"}}}"#)
        XCTAssertEqual(try guide().state, .notStarted(of: 2))
        XCTAssertEqual(try guide().status(of: 1), "To do")
    }

    func testPromptForWhatsLeftListsOnlyMarksToDo() throws {
        XCTAssertEqual(try guide().promptForLeft, "/recorder:guide \(id) 2")
        XCTAssertEqual(try guide().promptForAll, "/recorder:guide \(id)")
        try FileManager.default.removeItem(at: progressURL)
        XCTAssertEqual(try guide().promptForLeft, "/recorder:guide \(id) 1 2")
        try guide().set([1, 2], done: true)
        XCTAssertNil(try guide().promptForLeft)
    }

    func testTickingByHandWritesUserAndKeepsClaudesEntries() throws {
        let claude = try XCTUnwrap(guide().progress.marks["1"])
        try guide().set([2], done: true)

        let progress = try guide().progress
        XCTAssertEqual(progress.marks["1"], claude)
        XCTAssertEqual(progress.marks["2"]?.done, true)
        XCTAssertEqual(progress.marks["2"]?.by, .user)
        let raw = try String(contentsOf: progressURL, encoding: .utf8)
        XCTAssertTrue(raw.contains(#""by" : "user""#), raw)
        XCTAssertTrue(raw.contains(#""by" : "claude""#), raw)

        try guide().set([2], done: false)
        XCTAssertEqual(try guide().progress.marks["2"]?.done, false)
        XCTAssertEqual(try guide().progress.marks["2"]?.by, .user)
        XCTAssertEqual(try guide().state, .partial(1, of: 2))
    }

    func testGuidesAndRecordingsAreListedApart() throws {
        XCTAssertEqual(Library.scanGuides(root).map(\.id), [id])
        XCTAssertTrue(Library.scan(root).isEmpty)
    }

    @MainActor
    func testLibraryPicksUpProgressWithinTwoSeconds() throws {
        let library = Library(root: root)
        XCTAssertEqual(library.guides.first?.state, .partial(1, of: 2))
        try writeProgress(#"{"marks":{"1":{"done":true,"by":"claude","at":"2026-12-05T15:52:10Z"},"2":{"done":true,"by":"claude","at":"2026-12-05T16:00:00Z"}}}"#)
        let done = expectation(description: "guide done")
        done.assertForOverFulfill = false
        let poll = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { if library.guides.first?.state == .done { done.fulfill() } }
        }
        wait(for: [done], timeout: 2)
        poll.invalidate()
    }
}
