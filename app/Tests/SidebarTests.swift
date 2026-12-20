import SwiftUI
import XCTest
@testable import Recorder

/// Spec 046: the main window's list: sections, day grouping and order, collapsed state, search.
@MainActor
final class SidebarTests: XCTestCase {
    let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("schema/fixtures")
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func add(_ fixture: String, _ name: String, _ changes: [String: Any] = [:]) throws -> URL {
        let dir = root.appendingPathComponent(name)
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent(fixture), to: dir)
        let url = dir.appendingPathComponent("manifest.json")
        var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        manifest.merge(changes) { $1 }
        try JSONSerialization.data(withJSONObject: manifest).write(to: url)
        return dir
    }

    func iso(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }
    func rid(_ n: Int) -> String { "01JEB5R2X0Q8M4N7T9V3W6Y1R\(n)" }
    func mid(_ n: Int) -> String { "01JEMX7Q2B4C6D8E9F0G1H2JM\(n)" }

    func testSectionsKeepRecordingsAndMeetingsApartNewestFirstProcessingFirst() throws {
        let now = Date()
        try add("sample-recording", "r1", ["id": rid(1), "title": "Old", "createdAt": iso(now.addingTimeInterval(-86_400 * 3))])
        try add("sample-recording", "r2", ["id": rid(2), "title": "New", "createdAt": iso(now.addingTimeInterval(-60))])
        try add("sample-meeting", "m1", ["id": mid(1), "createdAt": iso(now.addingTimeInterval(-86_400))])
        let library = Library(root: root)
        let job = ProcessingJob(partial: root.appendingPathComponent(".\(rid(3)).partial"), finishing: true)

        let sections = SidebarModel.sections(SidebarModel.items(recordings: library.recordings, meetings: library.meetings, jobs: [job]), now: now)

        XCTAssertEqual(sections.map(\.title), ["Recordings", "Meetings"])
        XCTAssertEqual(sections[0].items.map(\.id), [rid(3), rid(2), rid(1)], "processing first, then newest first")
        XCTAssertEqual(sections[0].items[0].state, .processing("Saving…"))
        XCTAssertEqual(sections[1].items.map(\.id), [mid(1)], "meetings never among recordings")
        XCTAssertEqual(sections[0].days.map(\.title), ["Today", SidebarModel.day(now.addingTimeInterval(-86_400 * 3), now: now)])
        XCTAssertEqual(sections[0].days[0].items.map(\.id), [rid(3), rid(2)])
        XCTAssertEqual(sections[1].days.map(\.title), ["Yesterday"])
    }

    func testDayHeadings() throws {
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour) = (2026, 12, 20, 15)
        let now = try XCTUnwrap(Calendar.current.date(from: c))
        XCTAssertEqual(SidebarModel.day(now.addingTimeInterval(-3600), now: now), "Today")
        XCTAssertEqual(SidebarModel.day(now.addingTimeInterval(-86_400), now: now), "Yesterday")
        XCTAssertEqual(SidebarModel.day(now.addingTimeInterval(-86_400 * 3), now: now),
                       now.addingTimeInterval(-86_400 * 3).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
    }

    func testProcessingStepNames() {
        let job = ProcessingJob(partial: URL(fileURLWithPath: "/nonexistent/.x.partial"))
        XCTAssertEqual(SidebarModel.step(job), "Picking key frames…")
        job.apply(.step(.transcript))
        XCTAssertEqual(SidebarModel.step(job), "Transcribing…")
        job.apply(.step(.package))
        XCTAssertEqual(SidebarModel.step(job), "Packaging…")
    }

    func testSearchMatchesTitleAndTranscriptCaseInsensitive() throws {
        try add("sample-recording", "r1", ["id": rid(1), "title": "Checkout button"])
        try add("sample-meeting", "m1", ["id": mid(1), "title": "Weekly sync"])
        let library = Library(root: root)
        let items = SidebarModel.items(recordings: library.recordings, meetings: library.meetings, jobs: [])
        let text = { (item: SidebarItem) in library.transcriptText(item.url) }
        // A word only the recording's transcript has.
        let word = try XCTUnwrap(library.transcriptText(library.recordings[0].url).split(separator: " ").max { $0.count < $1.count }).uppercased()

        XCTAssertEqual(SidebarModel.sections(items, query: "CHECKOUT", text: text).map(\.title), ["Recordings"], "title, any case")
        XCTAssertEqual(SidebarModel.sections(items, query: "weekly", text: text).map(\.title), ["Meetings"], "a section with no match hides")
        XCTAssertTrue(SidebarModel.sections(items, query: word, text: text).flatMap(\.items).contains { $0.id == rid(1) }, "transcript text")
        XCTAssertEqual(SidebarModel.sections(items, query: "nothing like this", text: text), [], "no match at all")
        XCTAssertEqual(SidebarModel.sections(items, query: "", text: text).count, 2)
    }

    func testCollapsedSectionsAndSidebarAreRememberedAndSkippedByArrows() throws {
        let suite = "SidebarTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let nav = MainNav(defaults: defaults)
        nav.toggle(.meeting)
        nav.collapsed = true

        let again = MainNav(defaults: defaults)
        XCTAssertEqual(again.closed, [.meeting], "remembered across launches")
        XCTAssertTrue(again.collapsed)

        // The rail's Meetings icon expands the sidebar with that section open.
        again.expand(on: .meeting)
        XCTAssertFalse(again.collapsed)
        XCTAssertEqual(again.closed, [])
        XCTAssertEqual(again.reveal, .meeting)

        // ↑/↓ skip a collapsed section.
        let item = { (id: String, kind: PackageKind) in
            SidebarItem(id: id, kind: kind, title: id, createdAt: .now, durationSec: 1, state: .ready, sizeBytes: 1, marks: nil,
                        url: URL(fileURLWithPath: "/\(id)"))
        }
        let sections = SidebarModel.sections([item("r1", .recording), item("m1", .meeting), item("r2", .recording)])
        again.toggle(.meeting)
        let ids = SidebarModel.visibleIDs(sections, closed: again.closed)
        XCTAssertEqual(ids.count, 2)
        again.destination = .item(ids[0])
        again.move(1, in: ids)
        XCTAssertEqual(again.destination, .item(ids[1]))
        again.move(1, in: ids)
        XCTAssertEqual(again.destination, .item(ids[1]), "stops at the end")
    }

    /// B-022 in the main window: with a list long enough to scroll, the list ends above the footer and the pages, so rows
    /// never scroll underneath them.
    func testListEndsAboveFooter() throws {
        for i in 0..<25 {
            try add("sample-recording", "r\(i)", ["id": String(format: "01JEB5R2X0Q8M4N7T9V3W6Y1%02d", i), "title": "Recording \(i)",
                                                  "createdAt": String(format: "2026-12-%02dT10:00:00Z", 1 + i)])
        }
        let library = Library(root: root)
        let capture = CaptureController(library: library, installer: ModelInstaller(), agent: AgentMonitor(dir: library.agentDir))
        capture.nav.collapsed = false
        capture.showMain(.list)
        let window = try XCTUnwrap(capture.main)
        defer { window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        let content = try XCTUnwrap(window.contentView)
        func scrolls(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrolls) }
        // The sidebar's list: the scroll view whose left edge is the window's.
        let list = try XCTUnwrap(scrolls(content).first { $0.convert($0.bounds, to: nil).minX < 10 })
        XCTAssertGreaterThan(list.convert(list.bounds, to: nil).minY, 150, "list rows scroll under the footer and pages")
    }
}
