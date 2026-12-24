import XCTest
@testable import Recorder

/// Spec 021: the sidebar's project filter: with search, counts, select all, what is remembered, and a new recording.
@MainActor
final class ProjectFilterTests: XCTestCase {
    let made = HandOffCardTests()
    var store: ProjectStore!
    var nav: MainNav!
    var items: [SidebarItem] = []

    override func setUp() async throws {
        try await made.setUp()
        store = try made.store([("shop-web", 1), ("shop-api", 1)])
        nav = newNav()
        items = [("a", .recording), ("b", .recording), ("c", .recording), ("d", .recording), ("m", .meeting)].map { id, kind in
            SidebarItem(id: id, kind: kind, title: "Title \(id)", createdAt: .now, durationSec: 1, state: id == "d" ? .processing("Saving…") : .ready,
                        sizeBytes: 1_000_000, marks: nil, url: made.base)
        }
        store.link("a", to: web)
        store.link("m", to: web)
        store.link("b", to: api)
    }

    override func tearDown() async throws { try await made.tearDown() }

    var web: String { store.projects.first { $0.name == "shop-web" }!.path }
    var api: String { store.projects.first { $0.name == "shop-api" }!.path }

    /// As after a relaunch; its preferences are a file in the test's folder.
    func newNav() -> MainNav {
        let nav = MainNav(defaults: UserDefaults(suiteName: made.base.appendingPathComponent("preferences").path)!)
        nav.projects = store
        return nav
    }

    func ids(_ query: String = "") -> [[String]] {
        SidebarModel.sections(items, query: query, shows: nav.shows).map { $0.items.map(\.id).sorted() }
    }

    func testItFiltersBothSectionsWithSearchAndCounts() {
        XCTAssertEqual(ids(), [["a", "b", "c", "d"], ["m"]])
        XCTAssertEqual(SidebarModel.footer(items, filter: nav.filter, shows: nav.shows), "4 items · 4 MB")
        nav.projectFilter = .project(web)
        XCTAssertEqual(ids(), [["a"], ["m"]])
        XCTAssertEqual(ids("title a"), [["a"]], "combines with search")
        XCTAssertEqual(ids("title b"), [])
        XCTAssertEqual(SidebarModel.footer(items, filter: nav.filter, shows: nav.shows), "2 of 4 items · 2 MB")
        nav.projectFilter = .none
        XCTAssertEqual(ids(), [["c", "d"], []], "no link counts as no project")
    }

    /// B-059: the list is never blank without a word.
    func testAFilterThatNoItemMatchesSaysSo() {
        func message(_ items: [SidebarItem], _ query: String = "") -> String? {
            SidebarModel.message(SidebarModel.sections(items, query: query, shows: nav.shows), of: items, query: query,
                                 filter: nav.filter, project: nav.filterTitle)
        }
        XCTAssertNil(message(items))
        XCTAssertEqual(message(items, "zzz"), "Nothing matches “zzz”.")
        nav.projectFilter = .project(web)
        XCTAssertNil(message(items))
        let others = items.filter { $0.id == "b" }
        XCTAssertEqual(message(others), "Nothing in “shop-web” yet.")
        XCTAssertEqual(message(others, "title"), "Nothing matches “title”.", "a search keeps its own message")
        nav.projectFilter = .none
        XCTAssertNil(message(items))
        XCTAssertEqual(message(others), "Every item has a project.")
        XCTAssertNil(message([]), "an empty library has its own message")
    }

    func testSelectAllCoversOnlyWhatShowsAndANewFilterDropsThePicks() {
        nav.projectFilter = .project(web)
        nav.toggleSelecting()
        let section = SidebarModel.sections(items, shows: nav.shows)[0]
        nav.pickAll(section)
        XCTAssertEqual(nav.picked, ["a"])
        XCTAssertEqual(nav.pickState(section).text, "1 of 1")
        nav.askDelete()
        nav.projectFilter = .project(api)
        XCTAssertTrue(nav.picked.isEmpty, "nothing out of sight is deleted")
        XCTAssertFalse(nav.confirming)
    }

    func testItShowsFromTwoProjectsOnAndIsRemembered() {
        XCTAssertTrue(nav.showsFilter)
        nav.projectFilter = .project(api)
        XCTAssertEqual(newNav().filter, .project(api))
        nav.projectFilter = .none
        XCTAssertEqual(newNav().filter, .none)
        nav.projectFilter = .project(api)
        store.remove(api)
        XCTAssertEqual(nav.filter, .all, "a removed project filters nothing")
        XCTAssertFalse(nav.showsFilter, "one project left")
        nav.projectFilter = .project(web)
        XCTAssertTrue(nav.showsFilter, "from the Agent page: there must be a way back")
    }

    /// The app's own window and preferences, which are put back.
    func testANewRecordingResetsAFilterThatWouldHideIt() throws {
        let keys = [MainNav.filterKey, MainNav.openKey, "NSWindow Frame \(MainWindow.frameName)"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        let root = made.base.appendingPathComponent("recordings")
        let library = Library(root: root)
        let capture = CaptureController(library: library, installer: ModelInstaller(), agent: store.agent)
        defer {
            capture.main?.close()
            for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) }
        }
        capture.mainWindow().setFrameAutosaveName("")
        func stop(_ id: String) -> ProcessingJob { ProcessingJob(partial: root.appendingPathComponent(".\(id).partial"), finishing: true) }
        capture.nav.projectFilter = .none
        capture.showProcessing(stop("01JEB5R2X0Q8M4N7T9V3W6Y1R1"))
        XCTAssertEqual(capture.nav.filter, .none, "it shows under No project")
        capture.nav.projectFilter = .project(web)
        capture.showProcessing(stop("01JEB5R2X0Q8M4N7T9V3W6Y1R2"))
        XCTAssertEqual(capture.nav.filter, .all)
    }
}
