import AVKit
import SwiftUI
import XCTest
@testable import Recorder

extension NSView {
    func firstSubview<T: NSView>(of type: T.Type) -> T? {
        for sub in subviews {
            if let match = sub as? T ?? sub.firstSubview(of: type) { return match }
        }
        return nil
    }
}

final class LibraryTests: XCTestCase {
    let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("schema/fixtures/sample-recording")
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// Copies the fixture into `root/name` and overrides manifest fields.
    func addPackage(_ name: String, _ changes: [String: Any]) throws {
        let dir = root.appendingPathComponent(name)
        try FileManager.default.copyItem(at: fixture, to: dir)
        let url = dir.appendingPathComponent("manifest.json")
        var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        manifest.merge(changes) { $1 }
        try JSONSerialization.data(withJSONObject: manifest).write(to: url)
    }

    func testListsReadyPackagesNewestFirst() throws {
        try addPackage("old", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1Z1", "createdAt": "2026-12-01T10:00:00Z"])
        try addPackage("new", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1Z2", "createdAt": "2026-12-05T10:00:00Z"])
        try addPackage(".01JEB5R2X0Q8M4N7T9V3W6Y1Z3.partial", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1Z3"])
        try addPackage("processing", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1Z4", "status": "processing"])
        try addPackage("future", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1Z5", "schemaVersion": 2])
        try addPackage("failed", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1Z6", "status": "failed", "createdAt": "2026-12-03T10:00:00Z"])
        try FileManager.default.createDirectory(at: root.appendingPathComponent("junk"), withIntermediateDirectories: true)

        let list = Library.scan(root)

        XCTAssertEqual(list.map(\.id), ["01JEB5R2X0Q8M4N7T9V3W6Y1Z2", "01JEB5R2X0Q8M4N7T9V3W6Y1Z6", "01JEB5R2X0Q8M4N7T9V3W6Y1Z1"])
        XCTAssertEqual(list[1].manifest.status, .failed)
        XCTAssertEqual(list[0].sizeBytes, Library.size(of: fixture), accuracy: 200)  // manifest re-serialised
        XCTAssertGreaterThan(list[0].sizeBytes, 50_000)
    }

    @MainActor
    func testRenameRewritesTitleOnly() throws {
        try addPackage("a", [:])
        let library = Library(root: root)
        let before = try XCTUnwrap(library.recordings.first)

        try library.rename(before, to: "  Signup error copy  ")
        try library.rename(before, to: "   ")  // ignored

        let after = try XCTUnwrap(library.recordings.first)
        XCTAssertEqual(after.manifest.title, "Signup error copy")
        var expected = before.manifest
        expected.title = "Signup error copy"
        XCTAssertEqual(after.manifest, expected)
    }

    /// 047: renaming a title or a speaker rewrites manifest.json and keeps `redactions` as it is: types this app doesn't
    /// know stay, [] (checked, nothing hidden) stays [], and missing (never checked) stays missing.
    @MainActor
    func testRenamingKeepsRedactions() throws {
        let entries: [[String: Any]] = [["type": "key", "count": 4], ["type": "email", "count": 1], ["type": "a-newer-type", "count": 2]]
        let library = Library(root: root)
        for (name, redactions) in [("some", entries), ("none", []), ("missing", nil)] as [(String, [[String: Any]]?)] {
            for kind in ["recording", "meeting"] {
                let dir = root.appendingPathComponent("\(kind)-\(name)"), url = dir.appendingPathComponent("manifest.json")
                func json() throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any] }
                try FileManager.default.copyItem(at: fixture.deletingLastPathComponent().appendingPathComponent("sample-\(kind)"), to: dir)
                var manifest = try json()
                manifest["redactions"] = redactions
                try JSONSerialization.data(withJSONObject: manifest).write(to: url)

                try library.rename(at: dir, to: "Renamed")
                XCTAssertEqual(try json()["title"] as? String, "Renamed")
                XCTAssertEqual(try json()["redactions"] as? NSArray, redactions as NSArray?, "title of a \(kind), \(name)")
                guard kind == "meeting" else { continue }
                try library.renameSpeaker("s2", to: "Bo", in: dir)
                XCTAssertEqual(try MeetingManifest.load(from: dir).speakerName("s2"), "Bo")
                XCTAssertEqual(try json()["redactions"] as? NSArray, redactions as NSArray?, "speaker, \(name)")
            }
        }
    }

    /// 046: the main window renders a finished recording, player included, from its package.
    @MainActor
    func testMainWindowRendersARecording() throws {
        try addPackage("a", [:])
        let library = Library(root: root)
        let capture = CaptureController(library: library, installer: ModelInstaller(), agent: AgentMonitor(dir: library.agentDir))
        capture.showMain(.list)
        let window = try XCTUnwrap(capture.main)
        defer { window.close() }
        XCTAssertEqual(capture.nav.destination, .item(try XCTUnwrap(library.recordings.first?.id)), "the list selects the newest item")
        XCTAssertTrue(capture.nav.detail?.job.isReady == true)
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertNotNil(window.contentView?.firstSubview(of: AVPlayerView.self), "player view should be on screen")
    }

    func testLatestIndexAtOrBefore() {
        let times = [0.0, 9.2, 12.7, 20]
        XCTAssertNil(latestIndex(times, atOrBefore: -1) { $0 })
        XCTAssertEqual(latestIndex(times, atOrBefore: 0) { $0 }, 0)
        XCTAssertEqual(latestIndex(times, atOrBefore: 12.69) { $0 }, 1)
        XCTAssertEqual(latestIndex(times, atOrBefore: 12.7) { $0 }, 2)
        XCTAssertEqual(latestIndex(times, atOrBefore: 99) { $0 }, 3)
        XCTAssertNil(latestIndex([Double](), atOrBefore: 5) { $0 })
    }

    func testEmptyOrMissingFolder() {
        XCTAssertEqual(Library.scan(root), [])
        XCTAssertEqual(Library.scan(root.appendingPathComponent("missing")), [])
    }

    func testLengthLevels() {
        XCTAssertEqual(LengthLevel(seconds: 299), .ok)
        XCTAssertEqual(LengthLevel(seconds: 300), .warn)
        XCTAssertEqual(LengthLevel(seconds: 599), .warn)
        XCTAssertEqual(LengthLevel(seconds: 600), .over)
        XCTAssertEqual(formatDuration(412.9), "6:52")
        XCTAssertEqual(formatDuration(0), "0:00")
    }

    func testModelRecommendation() {
        XCTAssertEqual(ModelCatalog.recommended(forLanguage: "en"), ModelCatalog.baseEn)
        XCTAssertEqual(ModelCatalog.recommended(forLanguage: "uk"), ModelCatalog.largeTurbo)
        XCTAssertTrue(ModelCatalog.supports(ModelCatalog.baseEn, language: "en"))
        XCTAssertFalse(ModelCatalog.supports(ModelCatalog.baseEn, language: "uk"))
        XCTAssertTrue(ModelCatalog.supports(ModelCatalog.small, language: "uk"))
        for code in ModelCatalog.languages.map(\.code) {
            XCTAssertTrue(ModelCatalog.supports(ModelCatalog.recommended(forLanguage: code), language: code))
        }
    }

    /// 047: the app the tests run in opens its library at launch, and cleans it up. It must not be the user's.
    @MainActor
    func testTestsNeverOpenTheRealLibrary() {
        let real = URL.applicationSupportDirectory.appending(path: "Recorder/recordings", directoryHint: .isDirectory)
        XCTAssertEqual(Library.defaultRoot([:]), real)
        XCTAssertNotNil(ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"], "what the check relies on")
        XCTAssertTrue(Library.defaultRoot(["XCTestConfigurationFilePath": "x"]).path.hasPrefix(FileManager.default.temporaryDirectory.path))
        XCTAssertNotEqual(Library.defaultRoot, real)
    }
}
