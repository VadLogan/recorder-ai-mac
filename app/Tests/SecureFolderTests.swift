import XCTest
@testable import Recorder

/// 047: the file side of Make Secure. It deletes the user's original, so every way out is tested here on small folders.
/// A crash is played by letting go of the `SecureFolder` without `restore()`: like a dead process, it only loses its lock.
final class SecureFolderTests: XCTestCase {
    var root: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    /// A finished recording: the sample fixture under its own id.
    func package(_ id: String = ULID.make(), title: String = "The form", fixture: String = "sample-recording") throws -> URL {
        let dir = root.appendingPathComponent(id, isDirectory: true)
        try fm.copyItem(at: ProcessingTests().fixture.deletingLastPathComponent().appendingPathComponent(fixture), to: dir)
        if var m = try? MeetingManifest.load(from: dir) {
            (m.id, m.title) = (id, title)
            try PackageWriter.writeJSON(m, dir, "manifest")
        } else {
            var m = try Manifest.load(from: dir)
            (m.id, m.title) = (id, title)
            try PackageWriter.writeJSON(m, dir, "manifest")
        }
        return dir
    }

    /// Every file under `dir` with its bytes.
    static func contents(_ dir: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: dir.path) {
            let url = dir.appendingPathComponent(path)
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { out[path] = try Data(contentsOf: url) }
        }
        return out
    }

    var hidden: [String] { get throws { try fm.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".") } } }

    /// The result a finished run would have built, with a file that tells it from the original.
    private func build(_ folder: SecureFolder) throws {
        try? fm.removeItem(at: folder.building)
        try fm.copyItem(at: folder.dir, to: folder.building)
        try Data("new".utf8).write(to: folder.building.appendingPathComponent("transcript.json"))
        var m = try Manifest.load(from: folder.building)
        m.status = .ready
        m.redactions = [.init(type: "key", count: 1)]
        try PackageWriter.writeJSON(m, folder.building, "manifest")
    }

    func testMakeSecureHidesTheRecordingAndCancelRestoresEveryByte() throws {
        // A title that looks like the status, and a field this app doesn't know.
        let dir = try package(title: #"The "status" : "ready" label"#), url = dir.appendingPathComponent("manifest.json")
        var text = try String(contentsOf: url, encoding: .utf8)
        text = text.replacingOccurrences(of: "\"schemaVersion\"", with: "\"later\" : { \"status\" : 1.50 },\n  \"schemaVersion\"") + "\n\n"
        try Data(text.utf8).write(to: url)
        let before = try Self.contents(dir)

        let folder = try SecureFolder(dir)
        XCTAssertEqual(try Manifest.load(from: dir).status, .processing)
        XCTAssertEqual(try Manifest.load(from: dir).title, #"The "status" : "ready" label"#)
        XCTAssertTrue(Library.scan(root).isEmpty, "not in the lists")
        var other = try Self.contents(dir), was = before
        other["manifest.json"] = nil; was["manifest.json"] = nil
        XCTAssertEqual(other, was, "only the manifest changes")
        try fm.createDirectory(at: folder.building, withIntermediateDirectories: true)

        try folder.restore()
        XCTAssertEqual(try Self.contents(dir), before)
        XCTAssertEqual(try hidden, [])
    }

    func testOnlyAReadyPackageCanBeSecured() throws {
        for status in [Manifest.Status.failed, .processing] {
            let dir = try package()
            var m = try Manifest.load(from: dir)
            m.status = status
            try PackageWriter.writeJSON(m, dir, "manifest")
            let before = try Self.contents(dir)
            XCTAssertThrowsError(try SecureFolder(dir))
            XCTAssertEqual(try Self.contents(dir), before)
        }
    }

    func testSwapPutsTheResultInPlaceAndKeepsTheOriginalUntilItIsDeleted() throws {
        let dir = try package(), folder = try SecureFolder(dir), original = try Self.contents(dir)
        try build(folder)
        let result = try Self.contents(folder.building)
        try folder.swap()
        XCTAssertEqual(try Self.contents(dir), result)
        XCTAssertEqual(try Self.contents(folder.building), original, "a crash here loses nothing")
        try folder.deleteOriginal()
        XCTAssertEqual(try hidden, [])
        XCTAssertEqual(try Self.contents(dir), result)
    }

    /// Without a finished result, the swap must not touch the original.
    func testSwapWithoutAResultLeavesTheOriginal() throws {
        let dir = try package(), folder = try SecureFolder(dir), before = try Self.contents(dir)
        XCTAssertThrowsError(try folder.swap())
        XCTAssertEqual(try Self.contents(dir), before)
    }

    func testAnOriginalThatCannotBeDeletedIsAnError() throws {
        let dir = try package(), folder = try SecureFolder(dir)
        try build(folder)
        try folder.swap()
        let locked = folder.building.appendingPathComponent("frames")
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        XCTAssertThrowsError(try folder.deleteOriginal())
        XCTAssertEqual(try Manifest.load(from: dir).redactions?.count, 1)
    }

    // MARK: Crashes and the next launch

    func testCrashBeforeTheSwapLeavesTheOriginalReady() throws {
        for fixture in ["sample-recording", "sample-meeting"] {
            let dir = try package(fixture: fixture), before = try Self.contents(dir)
            var folder: SecureFolder? = try SecureFolder(dir)
            try fm.createDirectory(at: folder!.building, withIntermediateDirectories: true)
            try Data("half".utf8).write(to: folder!.building.appendingPathComponent("video.mp4"))
            folder = nil
            SecureFolder.recover(in: root)
            XCTAssertEqual(try Self.contents(dir), before, fixture)
            XCTAssertEqual(try hidden, [])
        }
    }

    func testCrashAfterTheSwapDeletesTheOriginal() throws {
        let dir = try package()
        var folder: SecureFolder? = try SecureFolder(dir)
        try build(folder!)
        try folder!.swap()
        let result = try Self.contents(dir)
        folder = nil
        SecureFolder.recover(in: root)
        XCTAssertEqual(try Self.contents(dir), result)
        XCTAssertEqual(try hidden, [], "no copy of the original is left")
    }

    /// If the folder in place can't be read, the hidden one may be the only good copy.
    func testCleanUpKeepsTheOriginalWhenTheResultIsUnreadable() throws {
        let dir = try package()
        var folder: SecureFolder? = try SecureFolder(dir)
        try build(folder!)
        try folder!.swap()
        folder = nil
        try Data("{".utf8).write(to: dir.appendingPathComponent("manifest.json"))
        SecureFolder.recover(in: root)
        XCTAssertEqual(try hidden.count, 1)
    }

    func testCleanUpTouchesNothingElse() throws {
        let ready = try package(), failed = try package(), guide = root.appendingPathComponent("guide")
        var m = try Manifest.load(from: failed)
        m.status = .failed
        try PackageWriter.writeJSON(m, failed, "manifest")
        try fm.copyItem(at: ProcessingTests().fixture.deletingLastPathComponent().appendingPathComponent("sample-guide"), to: guide)
        // A recording being made: hidden, `processing`.
        let partial = root.appendingPathComponent(".\(ULID.make()).partial")
        try fm.copyItem(at: ready, to: partial)
        m.status = .processing
        try PackageWriter.writeJSON(m, partial, "manifest")
        try Data("x".utf8).write(to: root.appendingPathComponent(".notes.securing"))
        let before = try Self.contents(root)
        SecureFolder.recover(in: root)
        XCTAssertEqual(try Self.contents(root), before)
    }

    /// The clean-up of a second copy of Recorder, or of this one, must not touch a run that is alive, before or after its swap.
    func testCleanUpLeavesARunningJobAlone() throws {
        let dir = try package(), folder = try SecureFolder(dir)
        try build(folder)
        let before = try Self.contents(root)
        SecureFolder.recover(in: root)
        XCTAssertEqual(try Self.contents(root), before)
        try folder.swap()
        let swapped = try Self.contents(root)
        SecureFolder.recover(in: root)
        XCTAssertEqual(try Self.contents(root), swapped)
        withExtendedLifetime(folder) {}
    }

    func testTwoCopiesCannotSecureTheSameRecording() throws {
        let dir = try package(), before = try Self.contents(dir)
        let folder = try SecureFolder(dir), marked = try Self.contents(dir)
        XCTAssertThrowsError(try SecureFolder(dir)) { XCTAssertEqual($0 as? SecureError, .busy) }
        XCTAssertEqual(try Self.contents(dir), marked)
        try folder.restore()
        XCTAssertEqual(try Self.contents(dir), before)
    }

    /// What someone else wrote meanwhile stays; only the status goes back.
    func testCancelKeepsWhatChangedMeanwhile() throws {
        let dir = try package(), folder = try SecureFolder(dir)
        var m = try Manifest.load(from: dir)
        m.title = "Renamed"
        try PackageWriter.writeJSON(m, dir, "manifest")
        try Data("{ \"marks\" : { } }".utf8).write(to: dir.appendingPathComponent("progress.json"))
        try folder.restore()
        m.status = .ready
        XCTAssertEqual(try Manifest.load(from: dir), m)
        XCTAssertEqual(try MarkProgress.load(from: dir).marks, [:])
    }
}
