import XCTest
@testable import Recorder

/// Spec 021: projects learned from the agent's status files, links to items, and the check of a folder picked by hand.
@MainActor
final class ProjectStoreTests: XCTestCase {
    var base: URL!
    var agentDir: URL { base.appendingPathComponent("agent") }
    var file: URL { base.appendingPathComponent("projects.json") }
    var now = ISO8601DateFormatter().date(from: "2026-12-20T12:00:00Z")!

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: base) }

    func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    func session(_ pid: Int32, _ project: String?, at: String = "2026-12-20T10:00:00Z") throws {
        let project = project.map { "\"\($0)\"" } ?? "null"
        try #"{"pid":\#(pid),"client":"claude-code","startedAt":"\#(at)","reading":null,"project":\#(project)}"#
            .write(to: agentDir.appendingPathComponent("\(pid).json"), atomically: true, encoding: .utf8)
    }

    func end(_ pid: Int32) throws { try FileManager.default.removeItem(at: agentDir.appendingPathComponent("\(pid).json")) }

    var lines: [String] = []
    func read(_ id: String, _ project: String?, at: String = "2026-12-20T11:00:00Z") throws {
        lines.append(#"{"id":"\#(id)","at":"\#(at)","frames":4,"project":\#(project.map { "\"\($0)\"" } ?? "null")}"#)
        try writeReads()
    }
    func writeReads() throws {
        try (lines.joined(separator: "\n") + "\n").write(to: agentDir.appendingPathComponent("reads.jsonl"), atomically: true, encoding: .utf8)
    }

    /// The store over the files as they are, as after a launch.
    func launch() -> ProjectStore {
        ProjectStore(file: file, agent: AgentMonitor(dir: agentDir, isAlive: { _ in true }), now: { [unowned self] in now })
    }

    func testFirstSightAddsAndLaterSightsUpdate() throws {
        try session(1, "/w/shop-web")
        try session(2, nil)
        let store = launch()
        XCTAssertEqual(store.projects, [Project(path: "/w/shop-web", name: "shop-web", lastUsedAt: date("2026-12-20T10:00:00Z"))])
        XCTAssertEqual(store.sessions(in: "/w/shop-web"), 1)

        try session(3, "/w/shop-api", at: "2026-12-20T10:30:00Z")
        store.agent.refresh()
        XCTAssertEqual(store.projects.map(\.name), ["shop-api", "shop-web"], "last used first")

        try read("A", "/w/shop-web")
        store.agent.refresh()
        XCTAssertEqual(store.projects.map(\.name), ["shop-web", "shop-api"])
        XCTAssertEqual(store.projects[0].lastUsedAt, date("2026-12-20T11:00:00Z"))

        try end(3)
        store.agent.refresh()
        XCTAssertEqual(store.projects[0], Project(path: "/w/shop-api", name: "shop-api", lastUsedAt: now), "in use until its session ended")
        XCTAssertEqual(launch().projects, store.projects, "kept across launches")
    }

    func testReadsLinkAndTheLatestWins() throws {
        try read("A", "/w/shop-web")
        let store = launch()
        XCTAssertEqual(store.link(of: "A"), ProjectLink(path: "/w/shop-web", manual: false), "read while Recorder was closed")
        try read("A", "/w/shop-api", at: "2026-12-20T11:30:00Z")
        try read("A", nil, at: "2026-12-20T11:40:00Z")
        store.agent.refresh()
        XCTAssertEqual(store.project(of: "A")?.name, "shop-api", "a read outside a project changes nothing")
    }

    func testAManualLinkSurvivesReads() throws {
        try session(1, "/w/shop-web")
        let store = launch()
        store.link("A", to: "/w/shop-web")
        store.link("B", to: nil)
        try read("A", "/w/shop-api")
        try read("B", "/w/shop-api")
        store.agent.refresh()
        for store in [store, launch()] {
            XCTAssertEqual(store.project(of: "A")?.name, "shop-web")
            XCTAssertEqual(store.link(of: "B"), ProjectLink(path: nil, manual: true))
            XCTAssertNil(store.suggested(for: "B"), "No project by hand stays")
        }
    }

    func testOldReadLinesStillLoadAndLinkNothing() throws {
        lines = [#"{"id":"A","at":"2026-12-07T14:07:12Z","frames":14}"#]
        try writeReads()
        let store = launch()
        XCTAssertEqual(store.agent.snapshot.reads.map(\.id), ["A"])
        XCTAssertNil(store.link(of: "A"))
        XCTAssertTrue(store.projects.isEmpty)
    }

    func testARemovedProjectComesBackOnlyWithALaterSession() throws {
        try session(1, "/w/shop-web")
        try read("A", "/w/shop-web")
        let store = launch()
        store.link("B", to: "/w/shop-web")
        store.remove("/w/shop-web")
        XCTAssertTrue(store.projects.isEmpty)
        XCTAssertNil(store.link(of: "A"))
        XCTAssertNil(store.link(of: "B"))

        // The session that was open already goes on reading, also over a relaunch.
        try read("C", "/w/shop-web", at: "2026-12-20T12:30:00Z")
        store.agent.refresh()
        for store in [store, launch()] {
            XCTAssertTrue(store.projects.isEmpty)
            XCTAssertNil(store.link(of: "A"), "an old read isn't taken in twice")
            XCTAssertNil(store.link(of: "C"))
        }

        let again = launch()
        try session(2, "/w/shop-web", at: "2026-12-20T13:00:00Z")
        again.agent.refresh()
        XCTAssertEqual(again.projects.map(\.path), ["/w/shop-web"])
        try read("D", "/w/shop-web", at: "2026-12-20T13:10:00Z")
        again.agent.refresh()
        XCTAssertEqual(again.project(of: "D")?.path, "/w/shop-web")
    }

    func testAddByHandAndRename() throws {
        let store = launch()
        store.add("/w/docs-site")
        store.remove("/w/docs-site")
        store.add("/w/docs-site")
        XCTAssertEqual(store.projects.map(\.name), ["docs-site"], "by hand it comes back at once")
        store.rename("/w/docs-site", to: "  Docs ")
        store.add("/w/docs-site")
        XCTAssertEqual(launch().projects.map(\.name), ["Docs"], "adding it again keeps its name")
        store.rename("/w/docs-site", to: " ")
        XCTAssertEqual(store.projects.map(\.name), ["docs-site"])
    }

    func testAMissingFolderStaysListedButIsNotOffered() throws {
        let here = base.appendingPathComponent("here").path
        try FileManager.default.createDirectory(atPath: here, withIntermediateDirectories: true)
        try session(1, here, at: "2026-12-20T09:00:00Z")
        try session(2, base.path + "/gone")
        let store = launch()
        XCTAssertEqual(store.projects.map(\.name), ["gone", "here"])
        XCTAssertEqual(store.available.map(\.name), ["here"])
        XCTAssertEqual(store.suggested(for: "A")?.name, "here", "no link: the last-used project that is there")
        XCTAssertNil(store.link(of: "A"), "showing it links nothing")
    }

    func testDeletingAnItemDropsItsLinkAndUndoPutsItBack() throws {
        try session(1, "/w/shop-web")
        let store = launch()
        let nav = MainNav(defaults: UserDefaults(suiteName: base.appendingPathComponent("preferences").path)!)
        nav.projects = store
        nav.trashItem = { $0 }
        nav.restoreItem = { _, _ in }
        store.link("A", to: "/w/shop-web")
        let items = ["A", "B"].map {
            SidebarItem(id: $0, kind: .recording, title: $0, createdAt: now, durationSec: 1, state: .ready, sizeBytes: 1, marks: nil, url: base)
        }
        nav.trash(items, list: items)
        XCTAssertNil(store.link(of: "A"))
        nav.undoTrash()
        XCTAssertEqual(store.link(of: "A"), ProjectLink(path: "/w/shop-web", manual: true))
        XCTAssertNil(store.link(of: "B"), "it had none")

        nav.trash(items, list: items)
        store.remove("/w/shop-web")
        nav.undoTrash()
        XCTAssertNil(store.link(of: "A"), "its project was removed meanwhile")
    }

    func testAnUnreadableFileIsKeptAside() throws {
        try "{".write(to: file, atomically: true, encoding: .utf8)
        try session(1, "/w/shop-web")
        XCTAssertEqual(launch().projects.count, 1)
        XCTAssertEqual(try String(contentsOf: base.appendingPathComponent("projects.damaged.json"), encoding: .utf8), "{")
        XCTAssertEqual(launch().projects.count, 1, "and a good one was written")
    }

    // MARK: The folder check

    func testFolderCheck() throws {
        let real = try XCTUnwrap(realpath(base.path, nil))
        defer { free(real) }
        let root = String(cString: real)
        func folder(_ name: String) throws -> String {
            try FileManager.default.createDirectory(atPath: "\(root)/\(name)", withIntermediateDirectories: true)
            return "\(root)/\(name)"
        }
        func check(_ path: String) -> ProjectFolder { ProjectFolder.check(path, home: root + "/home") }
        _ = try folder("home/repo/.git")
        XCTAssertEqual(check(try folder("home/repo/src/deep")), .project(root + "/home/repo"), "a git subfolder gives the repo")
        XCTAssertEqual(check(root + "/home/repo"), .project(root + "/home/repo"))

        // A linked worktree, laid out as git does it.
        let tree = try folder("home/tree"), gitDir = try folder("home/repo/.git/worktrees/tree")
        try "gitdir: \(gitDir)\n".write(toFile: tree + "/.git", atomically: true, encoding: .utf8)
        try "../..\n".write(toFile: gitDir + "/commondir", atomically: true, encoding: .utf8)
        XCTAssertEqual(check(tree), .project(root + "/home/repo"))

        let noted = try folder("home/noted")
        try "".write(toFile: noted + "/CLAUDE.md", atomically: true, encoding: .utf8)
        XCTAssertEqual(check(noted), .project(noted))
        _ = try folder("home/set/.claude")
        XCTAssertEqual(check(root + "/home/set"), .project(root + "/home/set"))
        let empty = try folder("home/empty")
        XCTAssertEqual(check(empty), .unsure(empty))

        // Even as repos, and with ~/.claude in it.
        _ = try folder("home/.claude")
        _ = try folder("home/.git")
        XCTAssertEqual(check(root + "/home"), .refused(root + "/home"))
        XCTAssertEqual(check(empty), .unsure(empty), "a home folder in git doesn't make every folder in it a project")
        for path in ["/", "/System", "/Library", "/Applications", "/usr"] { XCTAssertEqual(check(path), .refused(path)) }
        XCTAssertEqual(ProjectFolder.check(NSHomeDirectory()), .refused(NSHomeDirectory()))
    }
}
