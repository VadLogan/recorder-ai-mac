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
}
