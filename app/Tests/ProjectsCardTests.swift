import SwiftUI
import XCTest
@testable import Recorder

/// Spec 021: the Agent page: the state card's line and the Projects card.
@MainActor
final class ProjectsCardTests: XCTestCase {
    let made = HandOffCardTests()
    override func setUp() async throws { try await made.setUp() }
    override func tearDown() async throws { try await made.tearDown() }

    func testTheStateCardsLine() {
        let at = Date(), time = at.formatted(date: .omitted, time: .shortened)
        func session(_ pid: Int32, _ project: String?) -> AgentProcess { AgentProcess(pid: pid, client: "claude-code", startedAt: at, project: project) }
        let three = [session(1, "/w/a"), session(2, "/w/a"), session(3, "/w/b")]
        XCTAssertEqual(AgentPage.detail(three, lastTitle: "Typo", at: at), "3 sessions in 2 projects · last read “Typo” at \(time)")
        XCTAssertEqual(AgentPage.detail([session(1, "/w/a")], lastTitle: nil, at: nil), "1 session in 1 project · nothing read yet")
        XCTAssertEqual(AgentPage.detail([session(1, nil)], lastTitle: nil, at: nil), "1 session · nothing read yet", "outside a project")
        XCTAssertEqual(AgentPage.detail([], lastTitle: "Typo", at: at), "Last read “Typo” at \(time)")
        XCTAssertEqual(AgentPage.detail([], lastTitle: nil, at: nil), "Start Claude Code with the Recorder plugin to connect.")
    }

    func testWhenAProjectWasUsed() {
        let now = ISO8601DateFormatter().date(from: "2026-12-20T12:00:00Z")!
        XCTAssertEqual(ProjectsCard.used(now, now: now), "Used today")
        XCTAssertEqual(ProjectsCard.used(now - 86_400, now: now), "Used yesterday")
        let old = now - 22 * 86_400
        XCTAssertEqual(ProjectsCard.used(old, now: now), "Used \(old.formatted(.dateTime.day().month(.abbreviated)))")
    }

    func testRowsAddingAndTheItemCount() async throws {
        let store = try made.store([("shop-web", 2)])
        let web = store.projects[0].path, notes = made.base.appendingPathComponent("notes").path
        let nav = MainNav(defaults: UserDefaults(suiteName: made.base.appendingPathComponent("preferences").path)!)
        nav.projects = store
        nav.collapsed = true
        store.link("a", to: web)
        let item = SidebarItem(id: "a", kind: .recording, title: "a", createdAt: .now, durationSec: 1, state: .ready, sizeBytes: 1, marks: nil, url: made.base)
        assistive(true)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        made.window = window
        window.contentView = NSHostingView(rootView: ProjectsCard(projects: store, nav: nav, items: [item], folder: .unsure(notes)))
        try await settle()
        XCTAssertTrue(shows(window, "2 sessions"))
        XCTAssertTrue(shows(window, "Actions for shop-web"))
        try await press(window, "Add Anyway")
        XCTAssertEqual(store.projects.map(\.name), ["notes", "shop-web"])
        XCTAssertTrue(shows(window, "Folder not found"), "notes was never made")
        XCTAssertTrue(shows(window, "No items"))
        try await press(window, "1 item")
        XCTAssertEqual(nav.filter, .project(web))
        XCTAssertFalse(nav.collapsed, "the sidebar shows what it filtered")

        store.pickFolder = { URL(fileURLWithPath: "/Applications") }
        try await press(window, "Add Folder…")
        XCTAssertTrue(shows(window, "“Applications” can’t be used"))
        store.pickFolder = { nil }
        try await press(window, "Choose Another…")
        XCTAssertFalse(shows(window, "can’t be used"), "canceled")
        store.projects.forEach { store.remove($0.path) }
        try await settle()
        XCTAssertTrue(shows(window, "No projects yet. Use Claude Code with the Recorder plugin in a folder, or add one."))
    }
}
