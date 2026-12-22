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

    func defaults() throws -> UserDefaults {
        let suite = "SidebarTests-\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { d.removePersistentDomain(forName: suite) }
        return d
    }

    func item(_ id: String, _ kind: PackageKind) -> SidebarItem {
        SidebarItem(id: id, kind: kind, title: id, createdAt: .now, durationSec: 1, state: .ready, sizeBytes: 1, marks: nil,
                    url: URL(fileURLWithPath: "/\(id)"))
    }

    /// B-051 (1): one section open at a time, remembered; first launch opens Recordings; ↑/↓ skip the closed one.
    func testOneSectionOpenAtATimeRememberedAndSkippedByArrows() throws {
        let defaults = try defaults()
        let nav = MainNav(defaults: defaults)
        XCTAssertEqual(nav.open, .recording, "first launch: Recordings")
        nav.toggle(.meeting)
        XCTAssertEqual(nav.open, .meeting, "opening Meetings closes Recordings")
        XCTAssertFalse(nav.isOpen(.recording))
        nav.collapsed = true

        let again = MainNav(defaults: defaults)
        XCTAssertEqual(again.open, .meeting, "remembered across launches")
        XCTAssertTrue(again.collapsed)
        again.toggle(.meeting)
        XCTAssertNil(again.open, "clicking the open one closes it: both closed")
        XCTAssertNil(MainNav(defaults: defaults).open, "both closed is remembered too")

        // The rail's Recordings icon expands the sidebar with that section open and the other closed.
        again.toggle(.meeting)
        again.expand(on: .recording)
        XCTAssertFalse(again.collapsed)
        XCTAssertEqual(again.open, .recording)

        // ↑/↓ skip the closed section.
        let sections = SidebarModel.sections([item("r1", .recording), item("m1", .meeting), item("r2", .recording)])
        let ids = SidebarModel.visibleIDs(sections, open: again.openKinds)
        XCTAssertEqual(Set(ids), ["r1", "r2"])
        again.destination = .item(ids[0])
        again.move(1, in: ids)
        XCTAssertEqual(again.destination, .item(ids[1]))
        again.move(1, in: ids)
        XCTAssertEqual(again.destination, .item(ids[1]), "stops at the end")
    }

    /// B-051 (1): 046's `main.closedSections` maps to one open section; both open (the default) gives Recordings.
    func testOldClosedSectionsMapToOneOpenSection() throws {
        let cases: [([String], PackageKind?)] = [([], .recording), (["meeting"], .recording), (["recording"], .meeting),
                                                 (["meeting", "recording"], nil)]
        for (closed, open) in cases {
            let defaults = try defaults()
            defaults.set(closed, forKey: MainNav.closedKey)
            XCTAssertEqual(MainNav(defaults: defaults).open, open, "closed \(closed)")
        }
    }

    /// B-051 (6): while searching every section with a match is open and can be collapsed; clearing the search goes
    /// back to the one open section and leaves the remembered one alone.
    func testSearchOpensEverySectionWithoutChangingTheRememberedOne() throws {
        let defaults = try defaults()
        let nav = MainNav(defaults: defaults)
        nav.query = "r"
        XCTAssertEqual(nav.openKinds, [.recording, .meeting])
        nav.toggle(.recording)
        XCTAssertEqual(nav.openKinds, [.meeting], "a section collapses while searching")
        XCTAssertEqual(nav.open, .recording, "the remembered one stays")
        nav.query = "re"
        XCTAssertEqual(nav.openKinds, [.recording, .meeting], "new text opens every section again")
        nav.query = ""
        XCTAssertEqual(nav.openKinds, [.recording])
        XCTAssertEqual(MainNav(defaults: defaults).open, .recording)
    }

    /// B-051 (7): selecting an item from outside the list (a stop, the menu, the next one after a delete) opens its section.
    func testSelectingAnItemOpensItsSection() throws {
        let nav = MainNav(defaults: try defaults())
        nav.kindOf = { $0.hasPrefix("m") ? .meeting : .recording }
        nav.destination = .item("m1")
        XCTAssertEqual(nav.open, .meeting)
        nav.destination = .item("r1")
        XCTAssertEqual(nav.open, .recording)
        nav.toggle(.recording)
        nav.destination = .item("r2")
        XCTAssertEqual(nav.open, .recording, "a closed section opens too")
        // While searching, the item's section opens if it was collapsed; the remembered one stays.
        nav.query = "x"
        nav.toggle(.meeting)
        nav.destination = .item("m1")
        XCTAssertEqual(nav.openKinds, [.recording, .meeting])
        XCTAssertEqual(nav.open, .recording)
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

/// Spec 046: bulk delete: picking, the count text, the Trash, Undo, and the next item opening.
extension SidebarTests {
    /// B-051 (8): picks survive switching sections; the count and Delete cover both.
    func testPicksSurviveSwitchingSections() throws {
        let b = try setUpList()
        let rows = b.sections.flatMap(\.items)
        let rec = try XCTUnwrap(rows.first { $0.kind == .recording && !$0.isProcessing })
        let meet = try XCTUnwrap(rows.first { $0.kind == .meeting })
        b.nav.pick(rec)
        b.nav.toggle(.meeting)
        b.nav.pick(meet)
        b.nav.toggle(.recording)
        XCTAssertEqual(b.nav.picked, [rec.id, meet.id])
        XCTAssertEqual(b.nav.pickedText, "2 selected")
        b.nav.askDelete(open: nil)
        b.nav.confirmDelete(rows)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rec.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: meet.url.path), "the closed section's pick went too")
    }

    struct Bulk { let sections: [SidebarSection]; let trash: URL; let library: Library; let nav: MainNav }

    /// Three recordings (newest r3) and a meeting, a processing recording on top, a nav whose Trash is a folder here.
    func setUpList() throws -> Bulk {
        let now = Date()
        for n in 1...3 { try add("sample-recording", "r\(n)", ["id": rid(n), "createdAt": iso(now.addingTimeInterval(Double(-600 * (4 - n))))]) }
        try add("sample-meeting", "m1", ["id": mid(1)])
        let trash = root.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let library = Library(root: root)
        let nav = MainNav(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        nav.trashItem = { url in
            let to = trash.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: to)
            return to
        }
        nav.changed = { library.refresh() }
        let job = ProcessingJob(partial: root.appendingPathComponent(".\(rid(9)).partial"), finishing: true)
        return Bulk(sections: SidebarModel.sections(SidebarModel.items(recordings: library.recordings, meetings: library.meetings, jobs: [job])),
                    trash: trash, library: library, nav: nav)
    }

    func testSelectAllSkipsProcessingAndCounts() throws {
        let bulk = try setUpList()
        let (sections, trash, library, nav) = (bulk.sections, bulk.trash, bulk.library, bulk.nav)
        _ = (trash, library)
        let recordings = sections[0]
        XCTAssertEqual(recordings.items.count, 4)
        XCTAssertEqual(nav.pickState(recordings).text, "0 of 3", "the processing item never counts")
        XCTAssertEqual(nav.pickedText, "Select items to delete")

        nav.pickAll(recordings)
        XCTAssertEqual(nav.picked, [rid(1), rid(2), rid(3)])
        XCTAssertEqual(nav.pickState(recordings).state, .all)
        XCTAssertEqual(nav.pickedText, "3 selected")
        XCTAssertEqual(nav.confirmTitle, "Move 3 items to the Trash?")

        nav.pick(recordings.items[1])
        XCTAssertEqual(nav.pickState(recordings).state, .some)
        XCTAssertEqual(nav.pickState(recordings).text, "2 of 3")
        nav.pickAll(recordings)
        XCTAssertEqual(nav.pickState(recordings).state, .all, "mixed picks all")
        nav.pickAll(recordings)
        XCTAssertEqual(nav.pickState(recordings).state, .none, "checked clears")

        nav.pick(recordings.items[0])
        XCTAssertTrue(nav.picked.isEmpty, "a processing item can't be picked")
        nav.pick(sections[1].items[0])
        XCTAssertEqual(nav.confirmTitle, "Move 1 item to the Trash?")
        XCTAssertEqual(nav.pickState(sections[1]).text, "1 of 1")
    }

    func testShiftClickPicksARange() throws {
        let bulk = try setUpList()
        let (sections, trash, library, nav) = (bulk.sections, bulk.trash, bulk.library, bulk.nav)
        _ = (trash, library)
        let rows = sections.flatMap(\.items)
        nav.pick(rows[1])
        nav.pickRange(to: rows[4], in: rows)
        XCTAssertEqual(nav.picked, [rid(3), rid(2), rid(1), mid(1)])
        XCTAssertTrue(nav.selecting)
    }

    func testConfirmTrashesExactlyThePickedFoldersAndUndoRestoresThem() throws {
        let bulk = try setUpList()
        let (sections, trash, library, nav) = (bulk.sections, bulk.trash, bulk.library, bulk.nav)
        _ = (trash, library)
        let rows = sections.flatMap(\.items)
        nav.toggleSelecting()
        nav.pick(rows[1])
        nav.pick(rows[4])
        nav.askDelete()
        XCTAssertTrue(nav.confirming)

        nav.confirmDelete(rows)

        let trashed = try FileManager.default.contentsOfDirectory(atPath: trash.path).sorted()
        XCTAssertEqual(trashed, ["m1", "r3"])
        XCTAssertEqual(library.recordings.map(\.id), [rid(2), rid(1)])
        XCTAssertTrue(library.meetings.isEmpty)
        XCTAssertFalse(nav.selecting, "leaves select mode")
        XCTAssertEqual(nav.undoText, "Moved 2 items to the Trash")

        nav.undoTrash()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
        XCTAssertEqual(library.recordings.map(\.id), [rid(3), rid(2), rid(1)])
        XCTAssertEqual(library.meetings.map(\.id), [mid(1)])
        XCTAssertTrue(nav.lastTrashed.isEmpty)
    }

    func testDeletingTheOpenItemOpensTheNextOne() throws {
        let bulk = try setUpList()
        let (sections, trash, library, nav) = (bulk.sections, bulk.trash, bulk.library, bulk.nav)
        _ = (trash, library)
        let rows = sections.flatMap(\.items)
        nav.resolve = { id in library.recordings.first { $0.id == id }.map { ProcessingJob(package: $0.url) } }
        nav.destination = .item(rid(2))
        nav.trash([rows[2]], list: rows)
        XCTAssertEqual(nav.destination, .item(rid(1)), "the next one in the list")

        nav.trash([rows[3]], list: [rows[0], rows[1], rows[3]])
        XCTAssertEqual(nav.destination, .item(rid(3)), "the last one went: the one before it")
    }

    func testDeleteKeyAsksAboutTheOpenItem() throws {
        let bulk = try setUpList()
        let (sections, trash, library, nav) = (bulk.sections, bulk.trash, bulk.library, bulk.nav)
        _ = (trash, library)
        nav.askDelete(open: sections[0].items[2])
        XCTAssertTrue(nav.confirming)
        XCTAssertEqual(nav.picked, [rid(2)])
        nav.confirming = false
        nav.toggleSelecting()
        nav.askDelete(open: sections[0].items[0])
        XCTAssertFalse(nav.confirming, "a processing item can't be deleted")
    }
}

/// Spec 046: Settings › Appearance drives the main window: System follows the Mac, Light and Dark force it.
@MainActor
final class AppearanceTests: XCTestCase {
    func testWindowFollowsTheSetting() {
        let saved = UserDefaults.standard.string(forKey: Prefs.appearance)
        defer { UserDefaults.standard.set(saved, forKey: Prefs.appearance) }
        let window = MainWindow(nav: MainNav(defaults: UserDefaults(suiteName: UUID().uuidString)!),
                                agent: AgentMonitor(dir: FileManager.default.temporaryDirectory), content: EmptyView())
        defer { window.close() }
        UserDefaults.standard.removeObject(forKey: Prefs.appearance)
        window.applyAppearance()
        XCTAssertNil(window.appearance, "System: follows the Mac")
        UserDefaults.standard.set("light", forKey: Prefs.appearance)
        window.applyAppearance()
        XCTAssertEqual(window.appearance?.name, .aqua)
        UserDefaults.standard.set("dark", forKey: Prefs.appearance)
        window.applyAppearance()
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        XCTAssertEqual(AppearanceChoice.allCases.map(\.title), ["System", "Light", "Dark"])
    }

    func testBuildInfoRows() {
        let info = BuildInfo(info: ["CFBundleShortVersionString": "0.9.0", "CFBundleVersion": "142",
                                    "RecorderGitBranch": "main", "RecorderGitCommit": "bf36bcc", "RecorderGitDirty": "0"])
        XCTAssertEqual(info.rows.map(\.1), ["0.9.0 (142)", "Debug", "main @ bf36bcc", "clean"])
        XCTAssertEqual(BuildInfo(info: [:]).rows[2].1, "unknown")
    }
}

/// 046 (02): the package stats as header chips; a meeting has no clicks.
@MainActor
final class PackageChipsTests: XCTestCase {
    func testChips() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("schema/fixtures")
        let recording = ProcessingJob(package: fixtures.appendingPathComponent("sample-recording"))
        XCTAssertEqual(PackageChips.cells(recording).map(\.label), ["frames", "clicks", "tokens", "schema"])
        XCTAssertEqual(PackageChips.cells(recording)[1].value, "\(recording.manifest?.counts.clicks ?? -1)")
        let meeting = ProcessingJob(package: fixtures.appendingPathComponent("sample-meeting"))
        XCTAssertEqual(PackageChips.cells(meeting).map(\.label), ["frames", "tokens", "schema"])
    }
}
