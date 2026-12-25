import SwiftUI
import XCTest
@testable import Recorder

/// Design 021/01, 06, 07 and 08, light and dark, to compare with the artboards. Skipped unless RECORDER_SNAPSHOTS names an
/// output folder.
@MainActor
final class ProjectSnapshotTests: XCTestCase {
    let made = HandOffCardTests()
    var out: URL!

    override func setUp() async throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try await made.setUp()
    }

    override func tearDown() async throws { if out != nil { try await made.tearDown() } }

    func shot(_ view: some View, _ size: NSSize? = nil, _ name: String) throws {
        for dark in [false, true] {
            let host = NSHostingView(rootView: view.foregroundStyle(Palette.cream).background(Palette.window))
            let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.setContentSize(size ?? host.fittingSize)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: out.appendingPathComponent("021-\(name)-\(dark ? "dark" : "light").png"))
            window.close()
        }
    }

    func testHandOffCard() throws {
        let job = try made.job(), meeting = try made.job("sample-meeting")
        let store = try made.store([("shop-web", 2), ("shop-api", 1), ("docs-site", 0)])
        let marks = try XCTUnwrap(MarksModel(dir: job.folder, size: CGSize(width: 1280, height: 800)))
        marks.select(2)
        store.link(meeting.itemID, to: store.projects[1].path)
        store.setMode(.acceptEdits, of: store.projects[1].path)
        let cards = HStack(alignment: .top, spacing: 28) {
            HandOffCard(job: job, projects: store, runs: made.runs(store), marks: marks).frame(width: 320)
            HandOffCard(job: job, projects: store, runs: made.runs(store), folder: .unsure("/w/Downloads")).frame(width: 320)
            HandOffCard(job: job, projects: store, runs: made.runs(store), folder: .refused("/System")).frame(width: 320)
            HandOffCard(job: meeting, projects: store, runs: made.runs(store)).frame(width: 320)
            HandOffCard(job: job, projects: store, runs: made.runs(store), marks: marks, isPaused: true).frame(width: 320)
        }
        try shot(cards.padding(28), nil, "card")
    }

    /// 08: all projects, one project shown, and one without items (B-059).
    func testSidebar() throws {
        let store = try made.store([("shop-web", 2), ("shop-api", 1), ("docs-site", 1), ("docs-with-a-long-name", 1)])
        let library = Library(root: made.base.appendingPathComponent("recordings"))
        let nav = MainNav(defaults: UserDefaults(suiteName: made.base.appendingPathComponent("preferences").path)!)
        nav.projects = store
        let path = { (name: String) in store.projects.first { $0.name == name }?.path }
        try #"{"id":"3","at":"2026-12-20T11:00:00Z","frames":4}"#.appending("\n")
            .write(to: made.base.appendingPathComponent("agent/reads.jsonl"), atomically: true, encoding: .utf8)
        store.agent.refresh()
        let rows: [(String, String, SidebarItem.State, MarkState?, String?, PackageKind)] = [
            ("1", "Checkout button misaligned", .processing("Transcribing…"), nil, "shop-web", .recording),
            ("2", "Login flow fixes", .ready, .partial(1, of: 3), "shop-web", .recording),
            ("3", "Settings page typo", .ready, nil, "docs-with-a-long-name", .recording),
            ("4", "Search results empty state", .ready, nil, "shop-api", .recording),
            ("5", "Untitled recording", .ready, nil, nil, .recording),
            ("6", "Broken one", .failed, nil, "shop-web", .recording),
            ("7", "Weekly sync", .ready, nil, "shop-web", .meeting)]
        let items = rows.enumerated().map { i, r in
            SidebarItem(id: r.0, kind: r.5, title: r.1, createdAt: Date().addingTimeInterval(Double(-i) * 40_000), durationSec: Double(220 + i * 60),
                        state: r.2, sizeBytes: 36_000_000, marks: r.3, url: made.base)
        }
        for r in rows { if let name = r.4 { store.link(r.0, to: path(name)) } }
        nav.destination = .item("2")
        let views = [ProjectFilter.all, .project(path("shop-web")!), .project(path("docs-site")!)].map { filter in
            nav.projectFilter = filter
            return (filter, SidebarView(nav: nav, library: library, agent: store.agent, permissions: Permissions(),
                                        sections: SidebarModel.sections(items, shows: nav.shows), allItems: items))
        }
        for (i, (filter, view)) in views.enumerated() {
            nav.projectFilter = filter
            try shot(view, NSSize(width: 280, height: 700), "filter-\(i + 1)")
        }
    }

    /// 07: the Agent page with projects, one of them gone, and without.
    func testAgentPage() throws {
        let empty = try made.store()
        let library = Library(root: made.base.appendingPathComponent("recordings"))
        let nav = MainNav(defaults: UserDefaults(suiteName: made.base.appendingPathComponent("preferences").path)!)
        try shot(AgentPage(agent: empty.agent, library: library, nav: nav, projects: empty, items: []), NSSize(width: 720, height: 560), "agent-empty")
        let store = try made.store([("shop-web", 2), ("shop-api", 1)])
        store.add(made.base.appendingPathComponent("old-prototype").path)
        let items = (1...7).map {
            SidebarItem(id: "\($0)", kind: .recording, title: "", createdAt: .now, durationSec: 1, state: .ready, sizeBytes: 1, marks: nil, url: made.base)
        }
        for i in items { store.link(i.id, to: store.projects.first { $0.name == (Int(i.id)! < 6 ? "shop-web" : "shop-api") }?.path) }
        try shot(AgentPage(agent: store.agent, library: library, nav: nav, projects: store, items: items), NSSize(width: 720, height: 640), "agent")
    }
}
