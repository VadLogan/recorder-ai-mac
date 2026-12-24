import SwiftUI
import XCTest
@testable import Recorder

/// Spec 021: the project menus as macOS opens them: their order, notes and ticks, and what picking a row does.
@MainActor
final class ProjectMenuTests: XCTestCase {
    let made = HandOffCardTests()
    override func setUp() async throws { try await made.setUp() }
    override func tearDown() async throws { try await made.tearDown() }

    func window(_ view: some View, _ size: NSSize) async throws -> NSWindow {
        assistive(true)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        made.window = window
        try await settle()
        return window
    }

    /// Opens the menu, reads its rows ("✓ name | subtitle | badge", "-" for a line), and picks one or closes it.
    func open(_ window: NSWindow, _ label: String, pick: String? = nil) async throws -> [String] {
        let button = try element(window, label)
        let rows = Box()
        let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            nonisolated(unsafe) let object = note.object
            MainActor.assumeIsolated { rows.menu = object as? NSMenu }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        // An open menu runs its own loop: a common-mode timer still fires, Swift tasks don't.
        let timer = Timer(timeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let menu = rows.menu else { return }
                rows.items = menu.items.map { item in
                    item.isSeparatorItem ? "-" : ([(item.state == .on ? "✓ " : "") + item.title] + [item.subtitle, item.badge?.stringValue].compactMap { $0 }).joined(separator: " | ")
                }
                if let i = menu.items.firstIndex(where: { $0.title == pick }) { rows.pick = { menu.performActionForItem(at: i) } }
                menu.cancelTracking()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        _ = (button.object as AnyObject).accessibilityPerformPress?()
        try await settle(0.6)
        rows.menu = nil
        if pick != nil { try XCTUnwrap(rows.pick, "no \(pick!) in \(rows.items)")() }
        try await settle()
        return rows.items
    }

    @MainActor final class Box { var menu: NSMenu?; var items: [String] = []; var pick: (() -> Void)? }

    func testTheCardsMenu() async throws {
        let job = try made.job(), store = try made.store([("shop-web", 2), ("shop-api", 1)]), id = job.itemID
        let (web, api) = (store.projects[0], store.projects[1])
        store.add("/gone/old-prototype")
        let window = try await window(HandOffCard(job: job, projects: store), NSSize(width: 320, height: 400))
        let rows = try await open(window, "Project: shop-web", pick: "shop-api")
        XCTAssertEqual(rows, ["✓ shop-web | \(web.shortPath) | 2 open", "shop-api | \(api.shortPath) | 1 open", "-", "No project", "Choose Folder…"],
                       "a missing folder isn't offered")
        XCTAssertEqual(store.link(of: id), ProjectLink(path: api.path, manual: true))
        _ = try await open(window, "Project: shop-api", pick: "No project")
        XCTAssertEqual(store.link(of: id), ProjectLink(path: nil, manual: true))
        let repo = made.base.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        store.pickFolder = { repo }
        _ = try await open(window, "Project: No project", pick: "Choose Folder…")
        XCTAssertEqual(store.project(of: id)?.name, "repo")
    }

    func testTheCardsMenuWithoutProjects() async throws {
        let window = try await window(HandOffCard(job: try made.job(), projects: try made.store()), NSSize(width: 320, height: 400))
        let rows = try await open(window, "Project: No project")
        XCTAssertEqual(rows.filter { $0 != "-" }, ["✓ No project", "Choose Folder…"])
    }

    func testTheSidebarsMenuAndARowsMenu() async throws {
        let store = try made.store([("shop-web", 2), ("shop-api", 1)])
        let nav = MainNav(defaults: UserDefaults(suiteName: made.base.appendingPathComponent("preferences").path)!)
        nav.projects = store
        let web = store.projects[0].path
        let items = ["a", "b", "c"].map {
            SidebarItem(id: $0, kind: .recording, title: $0, createdAt: .now, durationSec: 1, state: .ready, sizeBytes: 1, marks: nil, url: made.base)
        }
        store.link("a", to: web)
        store.link("b", to: web)
        let library = Library(root: made.base.appendingPathComponent("recordings"))
        let sidebar = try await window(SidebarView(nav: nav, library: library, agent: store.agent, permissions: Permissions(),
                                                   sections: SidebarModel.sections(items), allItems: items), NSSize(width: 280, height: 600))
        let rows = try await open(sidebar, "Show project: All projects", pick: "shop-web")
        XCTAssertEqual(rows, ["✓ All projects | 3", "-", "shop-web | 2", "shop-api | 0", "-", "No project | 1"])
        XCTAssertEqual(nav.filter, .project(web))
        sidebar.close()

        let card = try await window(ProjectsCard(projects: store, nav: nav, items: items), NSSize(width: 640, height: 300))
        let actions = try await open(card, "Actions for shop-web", pick: "Rename")
        XCTAssertEqual(actions, ["Rename", "Show in Finder", "Remove from Recorder…"])
        XCTAssertTrue(shows(card, "Name of shop-web"), "renamed in place")
        XCTAssertEqual(store.projects.count, 2)
    }
}
