import Foundation

struct Recording: Identifiable, Equatable {
    var manifest: Manifest
    var url: URL
    var sizeBytes: Int64
    var id: String { manifest.id }
}

/// Length rule from the requirements: no warning, yellow after 5 min, red after 10 min.
enum LengthLevel: Equatable {
    case ok, warn, over
    init(seconds: Double) { self = seconds >= 600 ? .over : seconds >= 300 ? .warn : .ok }

    /// Shown beside the colour, so the state isn't told by colour alone.
    var warning: String? {
        switch self {
        case .ok: nil
        case .warn: "Over 5 min — consider wrapping up"
        case .over: "Over 10 min — long recordings are harder for the agent"
        }
    }
}

func formatDuration(_ seconds: Double) -> String {
    let s = Int(seconds)
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// The recordings folder the MCP server also reads. Rescans when entries appear, disappear or are
/// renamed, which covers the writer's `.<id>.partial` → `<id>` rename.
@Observable @MainActor
final class Library {
    let root: URL
    /// Ready and failed packages, newest first. Failed ones are listed so they can be deleted.
    private(set) var recordings: [Recording] = []
    /// Ready guides, newest first (018).
    private(set) var guides: [GuideItem] = []
    /// Set by the menu before it opens the Recordings window.
    var selectedID: String?
    /// The Recordings window's Videos | Guides filter; set by the menu too.
    var showingGuides = false
    /// Opens a saved guide in the after-recording window (017). Set by CaptureController.
    @ObservationIgnored var openGuide: (String) -> Void = { _ in }
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var timer: Timer?

    /// RECORDER_RECORDINGS_DIR points the app at another folder, e.g. schema/fixtures during development.
    static var defaultRoot: URL {
        if let dir = ProcessInfo.processInfo.environment["RECORDER_RECORDINGS_DIR"] {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return URL.applicationSupportDirectory.appending(path: "Recorder/recordings", directoryHint: .isDirectory)
    }

    init(root: URL = Library.defaultRoot) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        refresh()
        watch()
    }

    var totalBytes: Int64 { recordings.reduce(0) { $0 + $1.sizeBytes } }
    var ready: [Recording] { recordings.filter { $0.manifest.status == .ready } }

    func refresh() {
        let new = Self.scan(root)
        if new != recordings { recordings = new }
        refreshGuides()
    }

    /// `progress.json` changes inside a guide folder, which the folder watcher doesn't see, so this also runs every second.
    func refreshGuides() {
        let new = Self.scanGuides(root)
        if new != guides { guides = new }
    }

    func rename(_ recording: Recording, to title: String) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        var manifest = try Manifest.load(from: recording.url)
        manifest.title = title
        try PackageWriter.writeJSON(manifest, recording.url, "manifest")
        refresh()
    }

    /// Moves the package to the Trash, so a mistaken delete can be undone from Finder.
    func trash(_ recording: Recording) throws {
        try FileManager.default.trashItem(at: recording.url, resultingItemURL: nil)
        refresh()
    }

    /// Ready and failed packages, newest first. Hidden entries (`.<id>.partial`), packages still
    /// processing and packages that don't load are skipped.
    nonisolated static func scan(_ root: URL) -> [Recording] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return dirs.compactMap { dir -> Recording? in
            guard let manifest = try? Manifest.load(from: dir), manifest.status != .processing else { return nil }
            return Recording(manifest: manifest, url: dir, sizeBytes: size(of: dir))
        }
        .sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    nonisolated static func size(of dir: URL) -> Int64 {
        let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let url = files?.nextObject() as? URL {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    private func watch() {
        let fd = open(root.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
        // ponytail: polls every guide each second; watch each guide folder if libraries grow to hundreds of guides.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshGuides() } }
        RunLoop.main.add(timer, forMode: .common) // keeps ticking while a menu is open
        self.timer = timer
    }
}
