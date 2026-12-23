import Foundation

/// Why Make Secure stopped, as its card shows it. Never carries a found value.
enum SecureError: LocalizedError, Equatable {
    case notReady, busy
    /// Something else wanted to change the package.
    case locked
    /// A picture that can't be read is an error: skipping it would pass it as checked.
    case unreadable(String)
    /// One of the user's own patterns didn't come to an end on some text.
    case slowPattern(String)
    /// The finished result doesn't match the original.
    case damagedResult(String)
    /// After the swap: the hidden version is in place, but the original is still on the disk.
    case originalLeft(String)

    var errorDescription: String? {
        switch self {
        case .notReady: "This recording isn't finished, so it can't be checked."
        case .busy: "Another copy of Recorder is checking this recording."
        case .locked: "It can't be changed until Make Secure is finished or canceled."
        case .unreadable(let file): "\(file) can't be read, so it can't be checked."
        case .slowPattern(let pattern):
            "Your pattern \(pattern) takes too long to check. Cancel, change it in Settings › Privacy, then press Make Secure again."
        case .damagedResult(let what): "The new version didn't come out right (\(what)). The original is unchanged."
        case .originalLeft(let reason):
            "Everything was hidden, but the original version couldn't be deleted and is still on this Mac. \(reason)"
        }
    }
}

/// 047: a finished package while it is being secured, and the only code that replaces or deletes the original.
///
/// - `init` locks the folder and sets `manifest.status` to `processing`, which hides it from the lists and from Claude.
/// - The result is built in `building`, a hidden folder beside it. The original keeps every other byte.
/// - `swap` exchanges the two in one step of the file system: at any moment one whole package has the name `<id>`.
/// - `restore` (cancel, error) or, after a crash, `recover` at the next launch puts the status back.
///
/// The lock is `flock` on the folder itself. The system drops it when the process ends, however it ends, and it stays with
/// the original through the swap. So a clean-up, of a second copy of Recorder too, can tell a live run from a dead one.
final class SecureFolder: Sendable {
    let dir: URL
    var building: URL { Self.building(for: dir) }
    private let lock: Int32
    /// `manifest.json` as it was, and as `init` left it.
    private let original: Data, marked: Data

    init(_ dir: URL) throws {
        guard FileManager.default.fileExists(atPath: dir.path) else { throw SecureError.notReady }
        guard let lock = Self.lock(dir) else { throw SecureError.busy }
        do {
            let original = try Data(contentsOf: Self.manifest(dir))
            guard Self.status(dir) == .ready, let marked = Self.setStatus(.processing, in: original) else { throw SecureError.notReady }
            // Left by a run whose original couldn't be deleted: nobody holds it, and this one needs the name.
            if FileManager.default.fileExists(atPath: Self.building(for: dir).path) {
                try FileManager.default.removeItem(at: Self.building(for: dir))
            }
            try marked.write(to: Self.manifest(dir), options: .atomic)
            (self.dir, self.lock, self.original, self.marked) = (dir, lock, original, marked)
        } catch {
            close(lock)
            throw error
        }
    }

    deinit { close(lock) }

    /// Before the swap only. What was built goes first, so a full disk has room for the manifest.
    func restore() throws {
        try? FileManager.default.removeItem(at: building)
        let url = Self.manifest(dir), now = try Data(contentsOf: url)
        guard now != marked else { return try original.write(to: url, options: .atomic) }
        // Someone else wrote the manifest meanwhile: keep that, change only the status.
        if let ready = Self.setStatus(.ready, in: now) { try ready.write(to: url, options: .atomic) }
    }

    /// Marks may be ticked off while the job runs (`mark_recording_done` checked the recording before it began), so the
    /// newest `progress.json` goes along.
    func takeProgress() throws {
        let from = dir.appendingPathComponent("progress.json")
        guard let data = try? Data(contentsOf: from) else { return }
        try data.write(to: building.appendingPathComponent("progress.json"), options: .atomic)
    }

    /// Exchanges `building` and `dir`; `building` is the original afterwards. Fails without changing anything.
    func swap() throws {
        try Self.flush(building)
        guard renamex_np(building.path, dir.path, UInt32(RENAME_SWAP)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    /// After the swap.
    func deleteOriginal() throws {
        do { try FileManager.default.removeItem(at: building) } catch {
            throw SecureError.originalLeft(error.localizedDescription)
        }
    }

    /// Before every other change to a finished package: while it is being secured, a change would be lost or go unchecked.
    static func assertUnlocked(_ dir: URL) throws { if status(dir) == .processing { throw SecureError.locked } }

    // MARK: Clean-up at launch

    /// After a crash or a quit: a finished folder that is still `processing` goes back to `ready`, and a `.securing` folder
    /// (a half-built result, or an original already replaced) is deleted. A folder that a run holds is left alone.
    static func recover(in root: URL) {
        let fm = FileManager.default
        let entries = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        for hidden in entries where hidden.lastPathComponent.hasPrefix(".") && hidden.pathExtension == "securing" {
            let dir = root.appendingPathComponent(String(hidden.lastPathComponent.dropFirst().dropLast(".securing".count)), isDirectory: true)
            // The run's lock is on `dir` before its swap and on `hidden` after it.
            guard let mine = lock(hidden) else { continue }
            defer { close(mine) }
            if fm.fileExists(atPath: dir.path) {
                guard let its = lock(dir) else { continue }
                defer { close(its) }
                // An unreadable package in place: the hidden one may be the only good copy.
                guard status(dir) != nil else { continue }
                try? fm.removeItem(at: hidden)
            } else {
                try? fm.removeItem(at: hidden) // the user deleted the recording
            }
        }
        for dir in entries where !dir.lastPathComponent.hasPrefix(".") && status(dir) == .processing {
            guard let lock = lock(dir) else { continue }
            defer { close(lock) }
            // Read again: the run may have ended between the look and the lock.
            guard status(dir) == .processing, let now = try? Data(contentsOf: manifest(dir)), let ready = setStatus(.ready, in: now) else { continue }
            try? ready.write(to: manifest(dir), options: .atomic)
        }
    }

    // MARK: Parts

    private static func manifest(_ dir: URL) -> URL { dir.appendingPathComponent("manifest.json") }

    private static func building(for dir: URL) -> URL {
        dir.deletingLastPathComponent().appendingPathComponent(".\(dir.lastPathComponent).securing", isDirectory: true)
    }

    /// Nil when someone holds it.
    private static func lock(_ dir: URL) -> Int32? {
        let fd = open(dir.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        return fd
    }

    /// Of a recording or a meeting; nil for anything else and for one that doesn't load.
    private static func status(_ dir: URL) -> Manifest.Status? {
        (try? Manifest.load(from: dir).status) ?? (try? MeetingManifest.load(from: dir).status)
    }

    private static let statusField = try! NSRegularExpression(pattern: #""status"\s*:\s*"(ready|processing)""#)

    /// The manifest with only its status changed: every other byte stays, fields this app doesn't know included.
    private static func setStatus(_ status: Manifest.Status, in data: Data) -> Data? {
        guard let text = String(data: data, encoding: .utf8),
              var wanted = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], wanted["status"] is String else { return nil }
        wanted["status"] = status.rawValue
        // Normally one match. In a title the quotes are escaped, so it can't match; a nested field could, so the result is compared.
        for match in statusField.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range(at: 1), in: text) else { continue }
            let changed = Data(text.replacingCharacters(in: range, with: status.rawValue).utf8)
            if let object = (try? JSONSerialization.jsonObject(with: changed)) as? NSDictionary, object.isEqual(to: wanted) { return changed }
        }
        return nil
    }

    /// Onto the disk before the original goes: after a power cut the new name must not hold empty files.
    private static func flush(_ dir: URL) throws {
        func check(_ result: Int32) throws { if result < 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) } }
        for path in try FileManager.default.subpathsOfDirectory(atPath: dir.path).map({ dir.appendingPathComponent($0).path }) + [dir.path] {
            let fd = open(path, O_RDONLY | O_CLOEXEC)
            try check(fd)
            defer { close(fd) }
            try check(path == dir.path ? fcntl(fd, F_FULLFSYNC) : fsync(fd))
        }
    }
}
