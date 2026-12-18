@preconcurrency import AVFoundation
import SwiftUI
import XCTest
@testable import Recorder

/// 039: the after-recording window for a shared and an Audio only meeting, and the Recordings window showing a meeting,
/// to PNGs for review. Skipped unless RECORDER_SNAPSHOTS names an output folder:
///   TEST_RUNNER_RECORDER_SNAPSHOTS=/tmp/shots xcodebuild test … -only-testing:RecorderTests/MeetingWindowSnapshotTests
/// The shared meeting's video is captured from the screen (Screen Recording for Recorder); the rest is drawn from the view.
@MainActor
final class MeetingWindowSnapshotTests: XCTestCase {
    let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("schema/fixtures/sample-meeting")
    var root: URL!
    var out: URL!

    override func setUpWithError() throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { if let root { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) } }

    var transcript: [TranscriptSegment] {
        get throws { try JSONDecoder().decode([TranscriptSegment].self, from: Data(contentsOf: fixture.appendingPathComponent("transcript.json"))) }
    }

    /// A `.partial` meeting as 037 leaves it. Audio only gets 62 s of quiet AAC as `audio.m4a`.
    func partial(audioOnly: Bool) throws -> URL {
        let id = ULID.make()
        let dir = root.appendingPathComponent(".\(id).partial")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var m = try MeetingManifest.load(from: fixture)
        m.id = id
        m.status = .processing
        m.createdAt = Date().addingTimeInterval(-90)
        if audioOnly {
            m.capture = .init(mode: .audioOnly, displayScale: 2)
            m.audio.systemApp = nil
            let rate = 48_000.0
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            let file = try AVAudioFile(forWriting: dir.appendingPathComponent("audio.m4a"),
                                       settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1])
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * 62))!
            buffer.frameLength = buffer.frameCapacity
            try file.write(from: buffer)
        } else {
            try FileManager.default.copyItem(at: fixture.appendingPathComponent("video.mp4"), to: dir.appendingPathComponent("video.mp4"))
        }
        try PackageWriter.writeJSON(m, dir, "manifest")
        return dir
    }

    /// From the screen (the video shows); drawn from the view if screen capture fails (the video may then be blank).
    func shoot(_ window: NSWindow, _ url: URL) async throws {
        do {
            try await AfterRecordingSnapshotTests().shoot(window, url)
        } catch {
            let view = try XCTUnwrap(window.contentView?.superview)
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        }
    }

    func testAfterRecordingWindows() async throws {
        let library = Library(root: root)
        let capture = CaptureController(library: library, installer: ModelInstaller(), agent: AgentMonitor(dir: library.agentDir))
        let transcript = try transcript
        let me = transcript.filter { $0.speaker == "me" }, others = transcript.filter { $0.speaker == "others" }

        // Shared, processing: frames picked, transcribing.
        let processingDir = try partial(audioOnly: false)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("frames"), to: processingDir.appendingPathComponent("frames"))
        let processing = ProcessingJob(partial: processingDir)
        processing.apply(.step(.frames))
        processing.apply(.frames(try JSONDecoder().decode([KeyFrame].self, from: Data(contentsOf: fixture.appendingPathComponent("frames.json")))))
        processing.apply(.step(.transcript))
        capture.showProcessing(processing)
        let window = try XCTUnwrap(capture.afterRecording)
        window.setContentSize(NSSize(width: 1180, height: 1000))
        try await shoot(window, out.appendingPathComponent("039-02-meeting-processing.png"))

        // Shared, ready.
        let shared = ProcessingJob(partial: try partial(audioOnly: false))
        capture.showProcessing(shared)
        await shared.run(meeting: { _, _ in [me, others] })
        library.refresh()
        window.player.seek(12)
        try await Task.sleep(for: .seconds(1.5))
        try await shoot(window, out.appendingPathComponent("039-02-meeting-shared.png"))

        // Audio only, ready.
        let audio = ProcessingJob(partial: try partial(audioOnly: true))
        capture.showProcessing(audio)
        await audio.run(meeting: { _, _ in [me, others] })
        XCTAssertTrue(audio.isReady, audio.error ?? "")
        library.refresh()
        try await shoot(window, out.appendingPathComponent("039-02-meeting-audio-only.png"))
        window.close()

        // The Recordings window on the shared meeting.
        let agent = AgentMonitor(dir: library.agentDir)
        library.select(shared.id, meetings: true)
        let host = NSHostingView(rootView: RecordingsView(library: library, agent: agent))
        host.sceneBridgingOptions = [.toolbars, .title]
        let recordings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 1050), styleMask: [.titled, .closable, .miniaturizable],
                                  backing: .buffered, defer: false)
        recordings.isReleasedWhenClosed = false
        recordings.title = "Recordings"
        recordings.contentView = host
        NSApp.activate()
        recordings.makeKeyAndOrderFront(nil)
        try await shoot(recordings, out.appendingPathComponent("039-03-recordings-meeting.png"))
        library.select(audio.id, meetings: true)
        try await shoot(recordings, out.appendingPathComponent("039-03-recordings-meeting-audio-only.png"))
        recordings.close()
    }
}
