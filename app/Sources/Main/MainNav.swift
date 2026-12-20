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
    let job: ProcessingJob
    let player = PlayerModel()

    init(id: String, job: ProcessingJob) {
        self.id = id
        self.job = job
        player.load(job.media)
    }
}

/// The main window's navigation: the destination, and the detail it resolves to. The menu, the stop path and the
/// sidebar all set `destination`.
@Observable @MainActor
final class MainNav {
    var destination: Destination = .list {
        didSet { if destination != oldValue { updateDetail() } }
    }
    private(set) var detail: ItemDetail?

    /// The job for an item id: the live one from a Stop, or a done one built from its package. Set by the controller.
    @ObservationIgnored var resolve: (String) -> ProcessingJob? = { _ in nil }
    /// Ids in list order, newest first; `.list` selects the first. Set by the controller.
    @ObservationIgnored var listIDs: () -> [String] = { [] }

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

    var selectedID: String? {
        if case .item(let id) = destination { id } else { nil }
    }

    // MARK: Sidebar (task 2)

    /// The search field's text: filters both sections by title and transcript.
    var query = ""
    /// Sections the user collapsed, remembered across launches.
    var closed: Set<PackageKind> = [] {
        didSet { defaults.set(closed.map(\.rawValue).sorted(), forKey: Self.closedKey) }
    }
    /// The sidebar folded to its 64 pt icon rail, remembered across launches.
    var collapsed = false {
        didSet { defaults.set(collapsed, forKey: Self.collapsedKey) }
    }
    /// A section to scroll into view once the sidebar shows it (the rail's Recordings and Meetings icons).
    var reveal: PackageKind?
    /// ⌘F: the sidebar focuses its search field when this changes.
    var focusSearch = 0

    @ObservationIgnored private let defaults: UserDefaults
    static let closedKey = "main.closedSections"
    static let collapsedKey = "main.sidebarCollapsed"
    /// `defaults` keeps the sidebar's state; tests pass their own suite.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        closed = Set((defaults.stringArray(forKey: Self.closedKey) ?? []).compactMap(PackageKind.init(rawValue:)))
        collapsed = defaults.bool(forKey: Self.collapsedKey)
    }

    func toggle(_ section: PackageKind) {
        if closed.contains(section) { closed.remove(section) } else { closed.insert(section) }
    }

    /// The rail's Recordings or Meetings icon: the sidebar expands at once with that section open and scrolled to.
    func expand(on section: PackageKind) {
        closed.remove(section)
        collapsed = false
        reveal = section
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
