import AVFoundation
import XCTest
@testable import Recorder

/// 037: real meetings, a few seconds each, while another process (afplay) plays chimes. Checks the file, its tracks
/// (video, Me, Others) and that a one-app Others track leaves the chimes out. Needs Screen Recording and the microphone
/// for the test host; skipped unless RECORDER_LIVE_CAPTURE is set:
///   TEST_RUNNER_RECORDER_LIVE_CAPTURE=1 xcodebuild test … -only-testing:RecorderTests/MeetingRecordingTests
@MainActor
final class MeetingRecordingTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment["RECORDER_LIVE_CAPTURE"] != nil else { throw XCTSkip("RECORDER_LIVE_CAPTURE not set") }
        root = FileManager.default.temporaryDirectory.appendingPathComponent("meetings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { if let root { try? FileManager.default.removeItem(at: root) } }

    private func record(_ meeting: CaptureTarget.Meeting) async throws -> (URL, MeetingManifest) {
        let screen = try XCTUnwrap(NSScreen.main)
        let target = CaptureTarget(mode: .screen, displayID: screen.displayID, rect: CGRect(origin: .zero, size: screen.frame.size), meeting: meeting)
        let chimes = Process()
        chimes.executableURL = URL(fileURLWithPath: "/bin/sh")
        chimes.arguments = ["-c", "for i in 1 2 3 4; do afplay /System/Library/Sounds/Glass.aiff; done"]
        let session = try await RecordingSession(target: target, root: root)
        try chimes.run()
        try await Task.sleep(for: .seconds(4))
        chimes.terminate()
        let dir = try await session.stop()
        return (dir, try MeetingManifest.load(from: dir))
    }

    /// Peak of every audio track, in track order (Me, then Others).
    private func peaks(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        var result: [Float] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
            ])
            reader.add(output)
            reader.startReading()
            var peak: Float = 0
            while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
                var length = 0
                var pointer: UnsafeMutablePointer<CChar>?
                CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer)
                pointer?.withMemoryRebound(to: Float.self, capacity: length / 4) { p in
                    for i in 0..<(length / 4) { peak = max(peak, abs(p[i])) }
                }
            }
            result.append(peak)
        }
        return result
    }

    func testAudioOnlyAllApps() async throws {
        let (dir, manifest) = try await record(.init(audioOnly: true))
        XCTAssertEqual(manifest.capture.mode, .audioOnly)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("video.mp4").path))
        let url = dir.appendingPathComponent("audio.m4a")
        let asset = AVURLAsset(url: url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(videoTracks.count, 0)
        let peaks = try await peaks(url)
        XCTAssertEqual(peaks.count, 2, "Me and Others")
        XCTAssertGreaterThan(peaks[1], 0.05, "the chimes are in Others")
        let duration = try await asset.load(.duration).seconds
        XCTAssertGreaterThan(duration, 3)
    }

    func testScreenWithOneSilentAppLeavesOtherSoundsOut() async throws {
        let finder = OthersApp(name: "Finder", bundleID: "com.apple.finder")
        let (dir, manifest) = try await record(.init(others: finder))
        XCTAssertEqual(manifest.capture.mode, .screen)
        XCTAssertEqual(manifest.audio.systemApp?.bundleId, "com.apple.finder")
        let url = dir.appendingPathComponent("video.mp4")
        let asset = AVURLAsset(url: url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(videoTracks.count, 1)
        let peaks = try await peaks(url)
        XCTAssertEqual(peaks.count, 2, "Me and Others")
        XCTAssertLessThan(peaks[1], 0.01, "afplay's chimes aren't Finder's sound")
    }
}
