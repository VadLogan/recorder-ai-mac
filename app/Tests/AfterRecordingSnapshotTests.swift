import SwiftUI
import ScreenCaptureKit
import XCTest
@testable import Recorder

/// Captures the 013 after-recording window, video and title bar included, to PNGs for review.
/// Needs Screen Recording permission for Recorder. Skipped unless RECORDER_SNAPSHOTS names an output folder:
///   TEST_RUNNER_RECORDER_SNAPSHOTS=/tmp/shots xcodebuild test … -only-testing:RecorderTests/AfterRecordingSnapshotTests
@MainActor
final class AfterRecordingSnapshotTests: XCTestCase {
    let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("schema/fixtures/sample-recording")

    func testWindowStates() async throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        let capture = CaptureController(library: library, installer: ModelInstaller(), agent: AgentMonitor(dir: library.agentDir))

        // Processing: key frames picked, transcription running.
        let partial = try makePartial(root)
        let job = ProcessingJob(partial: partial)
        let frames = try JSONDecoder().decode([KeyFrame].self, from: Data(contentsOf: fixture.appendingPathComponent("frames.json")))
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("frames"), to: partial.appendingPathComponent("frames"))
        job.apply(.step(.frames))
        job.apply(.frames(frames))
        job.apply(.step(.transcript))
        capture.showProcessing(job)
        let window = try XCTUnwrap(capture.afterRecording)
        window.setContentSize(NSSize(width: 1180, height: 900))
        window.player.seek(9.4)
        try await shoot(window, out.appendingPathComponent("013-01-processing.png"))

        // Ready.
        let transcript = try JSONDecoder().decode([TranscriptSegment].self, from: Data(contentsOf: fixture.appendingPathComponent("transcript.json")))
        let ready = ProcessingJob(partial: try makePartial(root))
        capture.showProcessing(ready)
        await ready.run(transcribe: { _, _ in transcript })
        window.player.seek(12.8)
        try await shoot(window, out.appendingPathComponent("013-02-ready.png"))

        window.toggleFullScreen(nil)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertTrue(window.styleMask.contains(.fullScreen))
        try await shoot(window, out.appendingPathComponent("013-03-fullscreen.png"))
        window.toggleFullScreen(nil)
        try await Task.sleep(for: .seconds(1.5))
        window.close()
    }

    /// 017: the window for a guide, saving and ready, drawn from the view (no Screen Recording permission needed).
    func testGuideWindow() async throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        let capture = CaptureController(library: library, installer: ModelInstaller(), agent: AgentMonitor(dir: library.agentDir))
        let still = NSImage(contentsOf: fixture.appendingPathComponent("frames").appendingPathComponent(
            try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: fixture.appendingPathComponent("frames").path).sorted().first)))
        let image = try XCTUnwrap(still?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let session = GuideSession(snap: { _ in image }, probe: { _ in .init(role: "button", label: "Storage") }, mic: FakeMic(),
                                   transcribe: { _ in "This colour should be green or red, not grey" })
        let target = CaptureTarget(mode: .window, displayID: 1, rect: CGRect(x: 0, y: 0, width: 1280, height: 800), appName: "Cloud Console")
        session.listen(to: session.addPoint(CGPoint(x: 640, y: 300), target: target).id)
        session.listen(to: session.addDrawing([CGPoint(x: 200, y: 600), CGPoint(x: 500, y: 640)], target: target)!.id)
        session.stop()
        let job = GuideJob(session: session)
        capture.showGuide(job)
        let window = try XCTUnwrap(capture.afterRecording)
        func shot(_ name: String) throws {
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let view = try XCTUnwrap(window.contentView)
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent(name))
        }
        try shot("017-10-saving.png")
        await job.run(root: root)
        library.refresh()
        try shot("017-10-ready.png")
        // 025: the full-screen still view, drawn from the view.
        job.openFullScreen(2)
        FullStillWindow.hide()
        let full = NSHostingView(rootView: FullStillView(job: job))
        full.frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let host = NSWindow(contentRect: full.frame, styleMask: .borderless, backing: .buffered, defer: false)
        host.contentView = full
        try await Task.sleep(for: .seconds(0.8))
        let rep = try XCTUnwrap(full.bitmapImageRepForCachingDisplay(in: full.bounds))
        full.cacheDisplay(in: full.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("025-full-screen.png"))
        job.closeFullScreen()
        window.close()
    }

    func makePartial(_ root: URL) throws -> URL {
        let id = ULID.make()
        let dir = root.appendingPathComponent(".\(id).partial")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["clicks.json", "cursor.json", "video.mp4"] {
            try FileManager.default.copyItem(at: fixture.appendingPathComponent(name), to: dir.appendingPathComponent(name))
        }
        var manifest = try Manifest.load(from: fixture)
        manifest.id = id
        manifest.status = .processing
        manifest.createdAt = Date().addingTimeInterval(-60)
        try PackageWriter.writeJSON(manifest, dir, "manifest")
        return dir
    }

    func shoot(_ window: NSWindow, _ url: URL) async throws {
        try await Task.sleep(for: .seconds(1.5))
        window.sharingType = .readOnly  // only for the snapshot
        defer { window.sharingType = .none }
        try await Task.sleep(for: .seconds(0.3))
        let content = try await SCShareableContent.current
        let scWindow = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let config = SCStreamConfiguration()
        config.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
        config.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let rep = NSBitmapImageRep(cgImage: image)
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }
}
