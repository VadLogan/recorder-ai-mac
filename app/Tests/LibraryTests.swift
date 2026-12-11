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

    /// Renders the Recordings view on a real package, player included. (It does not reproduce the old
    /// VideoPlayer abort, which only happened when the app's Window scene was built.)
    @MainActor
    func testRecordingsWindowRendersARecording() throws {
        try addPackage("a", [:])
        let library = Library(root: root)
        library.selectedID = library.recordings.first?.id
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: RecordingsView(library: library, agent: AgentMonitor(dir: library.agentDir)))
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertNotNil(window.contentView?.firstSubview(of: AVPlayerView.self), "player view should be on screen")
        window.close()
    }

    /// B-022: with a list long enough to scroll, the sidebar list must end above the summary footer,
    /// so rows never scroll underneath it (the snapshot shows rows mid-scroll behind the footer before the fix). Set RECORDER_SNAPSHOTS to also save a PNG of the window.
    @MainActor
    func testSidebarListEndsAboveFooter() throws {
        for i in 0..<25 {
            try addPackage("r\(i)", ["id": String(format: "01JEB5R2X0Q8M4N7T9V3W6Y1%02d", i), "title": "Recording \(i)",
                                     "createdAt": String(format: "2026-12-%02dT10:00:00Z", 1 + i)])
        }
        let library = Library(root: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: RecordingsView(library: library, agent: AgentMonitor(dir: library.agentDir)))
        window.contentView = host
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1))

        let table = try XCTUnwrap(host.firstSubview(of: NSTableView.self), "sidebar list")
        let scroll = try XCTUnwrap(table.enclosingScrollView)
        // Rows are drawn anywhere inside the scroll view, so it must stop where the footer starts.
        XCTAssertGreaterThan(scroll.convert(scroll.bounds, to: nil).minY, 30, "list rows scroll under the footer")

        if let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] {
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: dir).appendingPathComponent("recordings-sidebar.png"))
        }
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
}
