import SwiftUI
import XCTest
@testable import Recorder

/// Design 046: the main window drawn from its views to PNGs for review (no Screen Recording needed; the video is blank).
/// Skipped unless RECORDER_SNAPSHOTS names an output folder:
///   TEST_RUNNER_RECORDER_SNAPSHOTS=/tmp/shots xcodebuild test … -only-testing:RecorderTests/MainWindowSnapshotTests
@MainActor
final class MainWindowSnapshotTests: XCTestCase {
    let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("schema/fixtures")
    var root: URL!
    var out: URL!

    override func setUpWithError() throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { if let root { try? FileManager.default.removeItem(at: root) } }

    @discardableResult
    func add(_ fixture: String, _ name: String, _ changes: [String: Any]) throws -> URL {
        let dir = root.appendingPathComponent(name)
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent(fixture), to: dir)
        let url = dir.appendingPathComponent("manifest.json")
        var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        manifest.merge(changes) { $1 }
        try JSONSerialization.data(withJSONObject: manifest).write(to: url)
        return dir
    }

    func iso(_ age: Double) -> String { ISO8601DateFormatter().string(from: Date().addingTimeInterval(-age)) }

    /// A library like the design's: recordings with and without marks, meetings, a long one, a failed one, one processing.
    func makeWindow() throws -> (CaptureController, MainWindow, ProcessingJob) {
        let plain: [String: Any] = ["frames": 4, "clicks": 2, "words": 44, "marks": 0]
        try add("sample-recording", "r2", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1R2", "title": "Login flow fixes", "createdAt": iso(3 * 3600)])
        try add("sample-meeting", "m1", ["id": "01JEMX7Q2B4C6D8E9F0G1H2JM1", "title": "Weekly sync with design", "createdAt": iso(4 * 3600)])
        try add("sample-recording", "r3", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1R3", "title": "Settings page typo", "createdAt": iso(26 * 3600), "counts": plain])
        try add("sample-meeting", "m2", ["id": "01JEMX7Q2B4C6D8E9F0G1H2JM2", "title": "Client call: onboarding", "createdAt": iso(27 * 3600)])
        try add("sample-meeting", "m3", ["id": "01JEMX7Q2B4C6D8E9F0G1H2JM3", "title": "Sprint planning", "createdAt": iso(3 * 86_400)])
        try add("sample-recording", "r4", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1R4", "title": "Search results empty state",
                                           "createdAt": iso(3 * 86_400 + 3600), "durationSec": 372, "counts": plain])
        try add("sample-recording", "r5", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1R5", "title": "Untitled recording", "status": "failed",
                                           "createdAt": iso(4 * 86_400), "counts": plain])
        let library = Library(root: root)
        let capture = CaptureController(library: library, installer: ModelInstaller(), agent: AgentMonitor(dir: library.agentDir))

        // Processing: frames picked, transcribing.
        let id = ULID.make()
        let partial = root.appendingPathComponent(".\(id).partial")
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        let fixture = fixtures.appendingPathComponent("sample-recording")
        for name in ["clicks.json", "cursor.json", "video.mp4", "frames"] {
            try FileManager.default.copyItem(at: fixture.appendingPathComponent(name), to: partial.appendingPathComponent(name))
        }
        var manifest = try Manifest.load(from: fixture)
        manifest.id = id
        manifest.status = .processing
        manifest.title = "Checkout button misaligned"
        manifest.createdAt = Date().addingTimeInterval(-60)
        try PackageWriter.writeJSON(manifest, partial, "manifest")
        let job = ProcessingJob(partial: partial)
        job.apply(.step(.frames))
        job.apply(.frames(try JSONDecoder().decode([KeyFrame].self, from: Data(contentsOf: fixture.appendingPathComponent("frames.json")))))
        job.apply(.step(.transcript))
        capture.nav.collapsed = false
        capture.nav.closed = []
        capture.showProcessing(job)
        let window = try XCTUnwrap(capture.main)
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1280, height: 900)), display: true)
        return (capture, window, job)
    }

    func shot(_ window: NSWindow, _ name: String) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        let view = try XCTUnwrap(window.contentView?.superview)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("\(name).png"))
    }

    func testMainWindow() throws {
        let (capture, window, _) = try makeWindow()
        defer { window.close() }
        let saved = UserDefaults.standard.string(forKey: Prefs.appearance)
        defer { UserDefaults.standard.set(saved, forKey: Prefs.appearance) }
        for suffix in ["dark", "light"] {
            // Settings › Appearance, as the user sets it.
            UserDefaults.standard.set(suffix, forKey: Prefs.appearance)
            window.applyAppearance()
            capture.nav.collapsed = false
            capture.showMain(.item(capture.jobs[0].itemID))
            try shot(window, "046-01-processing-\(suffix)")
            capture.showMain(.item("01JEB5R2X0Q8M4N7T9V3W6Y1R2"))
            try shot(window, "046-02-marks-\(suffix)")
            capture.showMain(.item("01JEMX7Q2B4C6D8E9F0G1H2JM1"))
            try shot(window, "046-03-meeting-\(suffix)")
            capture.nav.collapsed = true
            try shot(window, "046-09-collapsed-\(suffix)")
            capture.nav.collapsed = false
            capture.showMain(.item(capture.jobs[0].itemID))
            capture.nav.toggleSelecting()
            capture.nav.picked = ["01JEB5R2X0Q8M4N7T9V3W6Y1R3", "01JEB5R2X0Q8M4N7T9V3W6Y1R4", "01JEMX7Q2B4C6D8E9F0G1H2JM3"]
            try shot(window, "046-10-bulk-select-\(suffix)")
            capture.nav.confirming = true
            try shot(window, "046-11-bulk-confirm-\(suffix)")
            capture.nav.toggleSelecting()
            capture.nav.collapsed = false
            for page in [Destination.permissions, .agent, .settings, .about] {
                capture.showMain(page)
                try shot(window, "046-page-\(page)-\(suffix)")
            }
        }
    }
}
