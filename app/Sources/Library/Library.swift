import Foundation

struct Recording: Identifiable, Equatable {
    var manifest: Manifest
    var url: URL
    var sizeBytes: Int64
    /// `marks.json` (031); empty without marks.
    var marks: [RecordingMark] = []
    /// `progress.json`, read again every second while there are marks.
    var progress = MarkProgress(marks: [:])
    var id: String { manifest.id }
}

/// A meeting in the library (036, 039): its manifest and folder.
struct MeetingEntry: Identifiable, Equatable {
    var manifest: MeetingManifest
    var url: URL
    var sizeBytes: Int64
    var id: String { manifest.id }

    /// The hand-off (040): `/recorder:meeting <id>`.
    var prompt: String { Self.prompt(id) }
    static func prompt(_ id: String) -> String { "/recorder:meeting \(id)" }
    /// The menu row: "<title>  <length>" and the agent's Read mark (010).
}

extension MeetingManifest {
    /// "Me + Others", or "Me + Others (Zoom)" when one app's sound was recorded; with speakers (044) "Me + 2 others (Zoom)",
    /// "Me + 1 other", or "Me only" when nobody else spoke.
    var people: String {
        let n = speakers?.count
        let who = n == nil ? "Me + Others" : n == 0 ? "Me only" : "Me + \(n!) other\(n == 1 ? "" : "s")"
        return who + (audio.systemApp.map { " (\($0.name))" } ?? "")
    }

    /// "Me", "Others", a speaker's name, or `defaultSpeakerName` for an unnamed one; any other string as it is.
    /// When Others is one app (B-045), "others" reads the app's name.
    func speakerName(_ speaker: String) -> String {
        guard let i = speakers?.firstIndex(where: { $0.id == speaker }) else {
            return speaker == "others" ? audio.systemApp?.name ?? "Others" : Recorder.Speaker.name(speaker)
        }
        return speakers![i].name.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? defaultSpeakerName(i)
    }

    /// The name of the unnamed speaker at `index`: "Speaker <n>", or, when Others is one app (B-045), "YouTube"
    /// ("YouTube <n>" when there are several speakers).
    func defaultSpeakerName(_ index: Int) -> String {
        guard let app = audio.systemApp?.name else { return "Speaker \(index + 1)" }
        return (speakers?.count ?? 0) > 1 ? "\(app) \(index + 1)" : app
    }

    /// Renames a speaker in the package's `manifest.json`, rewritten atomically; a blank name goes back to the default (`defaultSpeakerName`).
    static func rename(speaker id: String, to name: String, in dir: URL) throws {
        try SecureFolder.assertUnlocked(dir)
        var m = try load(from: dir)
        guard let i = m.speakers?.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        m.speakers![i].name = trimmed.isEmpty ? nil : trimmed
        try PackageWriter.writeJSON(m, dir, "manifest")
    }
    /// The submenu's line: "11 Dec, 10:00 · 52:10 · Me + Others (Zoom) · App window".
    var menuMeta: String {
        "\(shortDate(createdAt)) · \(formatDuration(durationSec)) · \(people) · \(capture.mode.title)"
    }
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
    /// Ready and failed meetings, newest first (039). Kept apart: recordings never list them.
    private(set) var meetings: [MeetingEntry] = []
    /// 046's search: each package's transcript text, read once; only Make Secure changes a finished one (`replaced`).
    @ObservationIgnored private var transcripts: [URL: String] = [:]
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var timer: Timer?

    /// RECORDER_RECORDINGS_DIR points the app at another folder, e.g. schema/fixtures during development.
    static var defaultRoot: URL { defaultRoot(ProcessInfo.processInfo.environment) }

    nonisolated static func defaultRoot(_ environment: [String: String]) -> URL {
        if let dir = environment["RECORDER_RECORDINGS_DIR"] {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        // The unit tests run inside the app, which opens and cleans up its library at launch: never the user's (047).
        if environment["XCTestConfigurationFilePath"] != nil {
            return FileManager.default.temporaryDirectory.appending(path: "RecorderTests/recordings", directoryHint: .isDirectory)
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
        let newMeetings = Self.scanMeetings(root)
        if newMeetings != meetings { meetings = newMeetings }
    }

    /// `progress.json` (and `fix` in `marks.json`) change inside a recording's folder, which the folder watcher doesn't see,
    /// so this runs every second (018's watcher, now for recordings with marks).
    func refreshProgress() {
        var new = recordings
        for i in new.indices where new[i].hasMarks {
            new[i].progress = (try? MarkProgress.load(from: new[i].url)) ?? new[i].progress
            new[i].marks = (try? RecordingMark.load(from: new[i].url)) ?? new[i].marks
        }
        if new != recordings { recordings = new }
    }

    func rename(_ recording: Recording, to title: String) throws { try rename(at: recording.url, to: title) }

    /// Rewrites the title of the recording or meeting in `dir`; a blank title is ignored.
    func rename(at dir: URL, to title: String) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        try SecureFolder.assertUnlocked(dir)
        if var manifest = try? MeetingManifest.load(from: dir) {
            manifest.title = title
            try PackageWriter.writeJSON(manifest, dir, "manifest")
        } else {
            var manifest = try Manifest.load(from: dir)
            manifest.title = title
            try PackageWriter.writeJSON(manifest, dir, "manifest")
        }
        refresh()
    }

    /// 044: renames a meeting's speaker in its manifest; every window showing the meeting updates.
    func renameSpeaker(_ id: String, to name: String, in dir: URL) throws {
        try MeetingManifest.rename(speaker: id, to: name, in: dir)
        refresh()
    }

    /// The transcript of the package in `dir` as one string, for search; "" without one.
    func transcriptText(_ dir: URL) -> String {
        if let text = transcripts[dir] { return text }
        let segments = (try? JSONDecoder().decode([TranscriptSegment].self, from: Data(contentsOf: dir.appendingPathComponent("transcript.json")))) ?? []
        let text = segments.map(\.text).joined(separator: " ")
        transcripts[dir] = text
        return text
    }

    /// Make Secure replaced the package in `dir` (047): search must not find the old texts.
    func replaced(_ dir: URL) {
        transcripts = transcripts.filter { $0.key.standardizedFileURL.path != dir.standardizedFileURL.path }
        refresh()
    }

    /// Moves the package to the Trash, so a mistaken delete can be undone from Finder.
    func trash(_ recording: Recording) throws { try trash(at: recording.url) }

    func trash(at url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        refresh()
    }

    /// Ready and failed packages, newest first. Hidden entries (`.<id>.partial`), packages still
    /// processing and packages that don't load are skipped.
    nonisolated static func scan(_ root: URL) -> [Recording] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return dirs.compactMap { dir -> Recording? in
            guard let manifest = try? Manifest.load(from: dir), manifest.status != .processing else { return nil }
            var recording = Recording(manifest: manifest, url: dir, sizeBytes: size(of: dir))
            if (manifest.counts.marks ?? 0) > 0 {
                recording.marks = (try? RecordingMark.load(from: dir)) ?? []
                recording.progress = (try? MarkProgress.load(from: dir)) ?? recording.progress
            }
            return recording
        }
        .sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    /// Ready and failed meetings, newest first; skipped as `scan` skips.
    nonisolated static func scanMeetings(_ root: URL) -> [MeetingEntry] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return dirs.compactMap { dir -> MeetingEntry? in
            guard let manifest = try? MeetingManifest.load(from: dir), manifest.status != .processing else { return nil }
            return MeetingEntry(manifest: manifest, url: dir, sizeBytes: size(of: dir))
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
        // ponytail: reads every marked recording's progress.json each second; watch each folder if libraries grow to hundreds.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshProgress() } }
        RunLoop.main.add(timer, forMode: .common) // keeps ticking while a menu is open
        self.timer = timer
    }
}
