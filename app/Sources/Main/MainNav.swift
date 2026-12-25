import Foundation

/// Spec 046: what the main window shows on the right.
enum Destination: Hashable {
    /// A recording or meeting, by id.
    case item(String)
    /// The list, with the current item (or the newest) selected.
    case list
    case permissions, agent, settings, about
}

/// The selected item's detail: its job (live while processing, built from the package once finished) and its player.
@MainActor
final class ItemDetail {
    let id: String
    /// The page's identity. Not the object's: a new detail may get a freed one's address, and the page would keep the old
    /// pictures and texts (047).
    let token = UUID()
    let job: ProcessingJob
    let player = PlayerModel()

    init(id: String, job: ProcessingJob) {
        self.id = id
        self.job = job
        player.load(job.media)
    }
}

/// The sidebar's project filter (021).
enum ProjectFilter: Equatable {
    case all, none
    case project(String)

    func shows(_ path: String?) -> Bool {
        switch self { case .all: true; case .none: path == nil; case let .project(p): path == p }
    }

    /// As it is remembered: a project's path, "none", or "".
    var stored: String {
        switch self { case .all: ""; case .none: "none"; case let .project(path): path }
    }

    init(stored: String) {
        self = stored.isEmpty ? .all : stored == "none" ? .none : .project(stored)
    }
}

/// The main window's navigation: the destination, and the detail it resolves to. The menu, the stop path and the
/// sidebar all set `destination`.
@Observable @MainActor
final class MainNav {
    var destination: Destination = .list {
        didSet {
            guard destination != oldValue else { return }
            // B-051: an item selected from outside the list (a stop, the menu, the next one after a delete) opens its section.
            if case .item(let id) = destination, let kind = kindOf(id) {
                if searching { shut.remove(kind) } else if open != kind { open = kind }
            }
            updateDetail()
        }
    }
    private(set) var detail: ItemDetail?

    /// The job for an item id: the live one from a Stop, or a done one built from its package. Set by the controller.
    @ObservationIgnored var resolve: (String) -> ProcessingJob? = { _ in nil }
    /// Ids in list order, newest first; `.list` selects the first. Set by the controller.
    @ObservationIgnored var listIDs: () -> [String] = { [] }
    /// Which section an item id is in. Set by the controller.
    @ObservationIgnored var kindOf: (String) -> PackageKind? = { _ in nil }

    /// Re-resolves the detail: the selected item may have appeared (library refreshed) or gone.
    func updateDetail() {
        if destination == .list {
            let ids = listIDs()
            if let first = ids.first {
                destination = .item(detail.map(\.id).flatMap { ids.contains($0) ? $0 : nil } ?? first)
                return
            }
        }
        guard case .item(let id) = destination, let job = resolve(id) else {
            detail?.player.unload()
            detail = nil
            return
        }
        if detail?.id == id, detail?.job === job { return }
        detail?.player.unload()
        detail = ItemDetail(id: id, job: job)
    }

    /// The open item's files were replaced: everything made from them is made again.
    func reloadDetail() {
        detail?.player.unload()
        detail = nil
        updateDetail()
    }

    var selectedID: String? {
        if case .item(let id) = destination { id } else { nil }
    }

    // MARK: Sidebar (task 2)

    /// The search field's text: filters both sections by title and transcript. New text opens every section again.
    var query = "" {
        didSet { if query != oldValue { shut = [] } }
    }
    var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    /// 021: which project's items both sections show, remembered across launches. Picked items could be hidden by a new
    /// one, so the picks go.
    var projectFilter = ProjectFilter.all {
        didSet {
            guard projectFilter != oldValue else { return }
            defaults.set(projectFilter.stored, forKey: Self.filterKey)
            picked = []
            confirming = false
        }
    }
    /// The filter as it applies: a project that was removed no longer filters.
    var filter: ProjectFilter {
        if case let .project(path) = projectFilter, projects?.project(at: path) == nil { return .all }
        return projectFilter
    }
    /// The filter by name, as its control shows it.
    var filterTitle: String {
        switch filter {
        case .all: "All projects"
        case .none: "No project"
        case let .project(path): projects?.project(at: path)?.name ?? ""
        }
    }
    /// The filter's control shows from two projects on, and whenever something is filtered.
    var showsFilter: Bool { (projects?.projects.count ?? 0) > 1 || filter != .all }
    /// Whether the filter shows an item.
    func shows(_ id: String) -> Bool { filter.shows(projects?.project(of: id)?.path) }
    /// B-051: the one open section (nil: both closed), remembered across launches. A search leaves it alone.
    var open: PackageKind? = .recording {
        didSet { defaults.set(open?.rawValue ?? "", forKey: Self.openKey) }
    }
    /// Sections collapsed while searching; every other section with a match is open.
    var shut: Set<PackageKind> = []
    var openKinds: Set<PackageKind> {
        searching ? Set(SidebarModel.kinds).subtracting(shut) : open.map { [$0] } ?? []
    }
    func isOpen(_ kind: PackageKind) -> Bool { openKinds.contains(kind) }
    /// The sidebar folded to its 64 pt icon rail, remembered across launches.
    var collapsed = false {
        didSet { defaults.set(collapsed, forKey: Self.collapsedKey) }
    }
    /// ⌘F: the sidebar focuses its search field when this changes.
    var focusSearch = 0

    /// Select mode (the Select button, or ⌘/⇧-click), the picked ids, the question, and the last delete for Undo.
    var selecting = false
    var picked: Set<String> = []
    var confirming = false
    var lastTrashed: [TrashedItem] = []
    /// Where a ⇧-click range starts: the last row picked.
    @ObservationIgnored var pickAnchor: String?
    /// Moves a folder to the Trash and returns where it went; tests pass their own.
    @ObservationIgnored var trashItem: (URL) throws -> URL = { url in
        var out: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &out)
        return (out as URL?) ?? url
    }
    /// Moves a folder back from the Trash (from, to).
    @ObservationIgnored var restoreItem: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
    /// Called after folders moved, so the library rescans. Set by the controller.
    @ObservationIgnored var changed: () -> Void = {}
    /// 021: a deleted item's link goes, and comes back with Undo. Set by the controller.
    var projects: ProjectStore?
    /// 021: a deleted item's run goes with it. Set by the controller.
    @ObservationIgnored var runs: AgentRuns?

    @ObservationIgnored private let defaults: UserDefaults
    /// 046's set of collapsed sections, read once to pick the open section.
    static let closedKey = "main.closedSections"
    static let openKey = "main.openSection"
    static let collapsedKey = "main.sidebarCollapsed"
    static let filterKey = "main.projectFilter"
    /// `defaults` keeps the sidebar's state; tests pass their own suite.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let stored = defaults.string(forKey: Self.openKey) {
            open = PackageKind(rawValue: stored)
        } else {
            // From 046: Recordings unless only Meetings was open; both closed stays closed.
            let closed = Set((defaults.stringArray(forKey: Self.closedKey) ?? []).compactMap(PackageKind.init(rawValue:)))
            open = SidebarModel.kinds.first { !closed.contains($0) }
        }
        collapsed = defaults.bool(forKey: Self.collapsedKey)
        projectFilter = ProjectFilter(stored: defaults.string(forKey: Self.filterKey) ?? "")
    }

    /// A section heading: opening one closes the other; the open one closes. While searching, collapses just that one.
    func toggle(_ section: PackageKind) {
        if searching {
            if shut.contains(section) { shut.remove(section) } else { shut.insert(section) }
        } else {
            open = open == section ? nil : section
        }
    }

    /// The rail's Recordings or Meetings icon: the sidebar expands at once with that section open and the other closed.
    func expand(on section: PackageKind) {
        open = section
        collapsed = false
    }

    /// ↑/↓ through the visible rows (`ids`, collapsed sections left out).
    func move(_ by: Int, in ids: [String]) {
        guard !ids.isEmpty else { return }
        guard let current = selectedID, let i = ids.firstIndex(of: current) else {
            destination = .item(by > 0 ? ids[0] : ids[ids.count - 1])
            return
        }
        destination = .item(ids[min(max(i + by, 0), ids.count - 1)])
    }
}

// MARK: Bulk delete (task 3)

/// A package moved to the Trash, kept so Undo can put it back.
struct TrashedItem: Equatable {
    let id: String
    let from: URL
    let trashed: URL
    /// 021: its project, if it had one.
    var link: ProjectLink?
    /// 021: its Claude Code run, if it had one.
    var run: RunRecord?
}

extension MainNav {
    /// The Select button: select mode on or off. Either way the picks, the question and the Undo go.
    func toggleSelecting() {
        selecting.toggle()
        picked = []
        confirming = false
        lastTrashed = []
    }

    /// A row's checkbox (or ⌘-click): picks or unpicks one item, turning select mode on. An item being processed or secured can't be picked.
    func pick(_ item: SidebarItem) {
        guard item.canDelete else { return }
        selecting = true
        lastTrashed = []
        if picked.contains(item.id) { picked.remove(item.id) } else { picked.insert(item.id) }
        pickAnchor = item.id
    }

    /// ⇧-click: picks every deletable row from the last picked (or open) one to `item`, in list order.
    func pickRange(to item: SidebarItem, in rows: [SidebarItem]) {
        let anchor = pickAnchor ?? selectedID
        guard let a = rows.firstIndex(where: { $0.id == anchor }), let b = rows.firstIndex(where: { $0.id == item.id }) else {
            return pick(item)
        }
        selecting = true
        lastTrashed = []
        for row in rows[min(a, b)...max(a, b)] where row.canDelete { picked.insert(row.id) }
        pickAnchor = item.id
    }

    enum PickState { case none, some, all }

    /// A section's "All recordings" box: how many of its deletable items are picked. The others never count.
    func pickState(_ section: SidebarSection) -> (state: PickState, text: String) {
        let ids = section.items.filter(\.canDelete).map(\.id)
        let k = ids.filter(picked.contains).count
        let state: PickState = k == 0 ? .none : k == ids.count ? .all : .some
        return (state, "\(k) of \(ids.count)")
    }

    /// Clicking the box: empty or mixed picks all of the section, checked clears it.
    func pickAll(_ section: SidebarSection) {
        let ids = section.items.filter(\.canDelete).map(\.id)
        lastTrashed = []
        if pickState(section).state == .all { picked.subtract(ids) } else { picked.formUnion(ids) }
    }

    /// The bar: "3 selected", or a hint at 0.
    var pickedText: String { picked.isEmpty ? "Select items to delete" : "\(picked.count) selected" }

    /// The question: "Move 3 items to the Trash?".
    var confirmTitle: String { "Move \(Self.items(picked.count)) to the Trash?" }

    /// After a delete: "Moved 3 items to the Trash", with Undo.
    var undoText: String { "Moved \(Self.items(lastTrashed.count)) to the Trash" }

    static func items(_ n: Int) -> String { "\(n) \(n == 1 ? "item" : "items")" }

    /// Delete…, or the Delete key: asks about the picked items, or (none picked) about the open one.
    func askDelete(open item: SidebarItem? = nil) {
        if picked.isEmpty, let item, item.canDelete {
            selecting = true
            picked = [item.id]
        }
        confirming = !picked.isEmpty
    }

    /// Move to Trash: every picked package folder goes to the Trash, select mode ends and Undo shows. If the open item
    /// went, the next one in the list (else the one before) opens.
    func confirmDelete(_ rows: [SidebarItem]) {
        trash(rows.filter { picked.contains($0.id) }, list: rows)
        selecting = false
        confirming = false
        picked = []
    }

    /// Moves `items` to the Trash; `list` is the rows in order, to pick the next open item.
    func trash(_ items: [SidebarItem], list: [SidebarItem]) {
        var done: [TrashedItem] = []
        // It may have been picked before its Make Secure began.
        for item in items where item.canDelete {
            if let to = try? trashItem(item.url) {
                done.append(TrashedItem(id: item.id, from: item.url, trashed: to, link: projects?.dropLink(of: item.id), run: runs?.drop(item.id)))
            }
        }
        lastTrashed = done
        let gone = Set(done.map(\.id))
        if let open = selectedID, gone.contains(open), let i = list.firstIndex(where: { $0.id == open }) {
            let next = list[(i + 1)...].first { !gone.contains($0.id) } ?? list[..<i].last { !gone.contains($0.id) }
            if let next { destination = .item(next.id) } else { destination = .list }
        }
        changed()
    }

    /// Undo: puts the folders back where they were.
    func undoTrash() {
        for item in lastTrashed {
            guard (try? restoreItem(item.trashed, item.from)) != nil else { continue }
            if let link = item.link { projects?.restore(link, of: item.id) }
            if let run = item.run { runs?.restore(run, of: item.id) }
        }
        lastTrashed = []
        changed()
    }
}
