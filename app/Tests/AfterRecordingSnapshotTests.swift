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
