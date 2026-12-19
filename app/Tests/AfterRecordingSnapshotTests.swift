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

    /// 034: the window with marks (strip, What to fix, done toggle, per-mark prompt) and 025's full-screen still; 042: mark 3
    /// (no words) selected,
    /// drawn from the view (no Screen Recording permission needed).
    func testMarksWindow() async throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        let capture = CaptureController(library: library, installer: ModelInstaller(), agent: AgentMonitor(dir: library.agentDir))
        // The fixture's marks, stills, strokes and progress (mark 1 done by Claude) ride along into the package.
        let partial = try makePartial(root)
        for name in ["marks.json", "progress.json", "stills", "strokes"] {
            try FileManager.default.copyItem(at: fixture.appendingPathComponent(name), to: partial.appendingPathComponent(name))
        }
        let transcript = try JSONDecoder().decode([TranscriptSegment].self, from: Data(contentsOf: fixture.appendingPathComponent("transcript.json")))
        let job = ProcessingJob(partial: partial)
        capture.showProcessing(job)
        await job.run(transcribe: { _, _ in transcript })
        library.refresh()
        let window = try XCTUnwrap(capture.afterRecording)
        window.setContentSize(NSSize(width: 1180, height: 1240))
        // Task.sleep, not RunLoop.run: the stills load and the progress loop runs on the main actor.
        func shot(_ name: String) async throws {
            try await Task.sleep(for: .seconds(1.5))
            let view = try XCTUnwrap(window.contentView)
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent(name))
        }
        try await shot("034-04-marks.png")
        // Mark 2 selected and ticked by hand.
        let model = try XCTUnwrap(MarksModel(dir: try XCTUnwrap(job.url), size: CGSize(width: 1280, height: 800)))
        try MarkProgress.set([2], done: true, in: model.dir)
        try await shot("034-04-marks-done.png")
        // 042: mark 3, without words, selected from the strip: empty What to fix with its placeholder, same orange.
        // A click on mark 3's thumbnail, ~(454, 818) pt from the content's top-left in this layout.
        let content = try XCTUnwrap(window.contentView)
        let local = NSPoint(x: 454, y: content.isFlipped ? 818 : content.bounds.height - 818)
        let at = content.convert(local, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0,
                                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                              clickCount: 1, pressure: 1)))
        }
        // The window is clamped to the screen: scroll down to What to fix.
        func scrollView(_ v: NSView) -> NSScrollView? { v as? NSScrollView ?? v.subviews.lazy.compactMap(scrollView).first }
        if let scroll = scrollView(content), let doc = scroll.documentView {
            doc.scroll(NSPoint(x: 0, y: doc.isFlipped ? doc.bounds.height : 0))
        }
        try await shot("042-mark-without-words.png")
        // 025: the full-screen still view.
        model.openFullScreen(2)
        let full = NSHostingView(rootView: FullStillView(model: model))
        full.frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let host = NSWindow(contentRect: full.frame, styleMask: .borderless, backing: .buffered, defer: false)
        host.contentView = full
        try await Task.sleep(for: .seconds(0.8))
        let rep = try XCTUnwrap(full.bitmapImageRepForCachingDisplay(in: full.bounds))
        full.cacheDisplay(in: full.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("034-full-screen.png"))
        window.close()
    }

    /// B-040: the window at Stop, while the capture is still being finalized. Drawn from the view (no permission needed).
    func testFinishingWindow() async throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        let capture = CaptureController(library: library, installer: ModelInstaller(), agent: AgentMonitor(dir: library.agentDir))
        let job = ProcessingJob(partial: root.appendingPathComponent(".x.partial"), finishing: true)
        capture.finish(job) { try await Task.sleep(for: .seconds(60)); throw CancellationError() }
        let window = try XCTUnwrap(capture.afterRecording)
        window.setContentSize(NSSize(width: 1180, height: 900))
        try await Task.sleep(for: .seconds(1.5))
        let view = try XCTUnwrap(window.contentView)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("013-00-finishing.png"))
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
