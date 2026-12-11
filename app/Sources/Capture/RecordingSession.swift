import AppKit
import os
@preconcurrency import ScreenCaptureKit

private let log = Logger(subsystem: "io.github.vadlogan.recorder", category: "capture")

enum CaptureError: LocalizedError {
    case notFound(String)
    var errorDescription: String? {
        switch self { case .notFound(let what): "Couldn't find the \(what) to record." }
    }
}

/// One recording, from Record to Stop. Writes into `<recordings>/.<id>.partial/`:
/// video.mp4 (video + microphone, via SCRecordingOutput), clicks.json, cursor.json and a manifest
/// with status `processing`. A3 adds frames and transcript and renames the folder to `<id>`.
@Observable @MainActor
final class RecordingSession {
    let id: String
    let target: CaptureTarget
    let dir: URL
    let start = Date()
    private(set) var elapsed: Double = 0
    private(set) var micLevel: Float = 0
    private(set) var voice: Set<VoiceProblem> = []
    let input: InputRecorder

    @ObservationIgnored private let stream: SCStream
    @ObservationIgnored private let sink: StreamSink
    @ObservationIgnored private var ticker: Timer?
    /// Area in Quartz global points at the start (window mode: the window's frame then).
    @ObservationIgnored private let globalRect: CGRect

    var level: LengthLevel { LengthLevel(seconds: elapsed) }
    var status: RecordingStatus { RecordingStatus(length: level, voice: voice) }
    var tokens: Double { TokenEstimator.projected(seconds: elapsed, area: target.rect.size) }

    init(target: CaptureTarget, root: URL) async throws {
        self.target = target
        id = ULID.make()
        dir = root.appendingPathComponent(".\(id).partial", isDirectory: true)

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let displayOrigin = CGDisplayBounds(target.displayID).origin
        let globalRect = target.rect.offsetBy(dx: displayOrigin.x, dy: displayOrigin.y)
        self.globalRect = globalRect

        let filter = try Self.filter(for: target, content: content)
        let area: () -> CGRect?
        if target.mode == .window, target.windowIDs.count == 1, let windowID = target.windowIDs.first {
            area = { Self.windowFrame(windowID) }
        } else {
            area = { globalRect }
        }

        let config = Self.configuration(for: target)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = true
        config.captureMicrophone = true

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let recording = SCRecordingOutputConfiguration()
        recording.outputURL = dir.appendingPathComponent("video.mp4")
        recording.outputFileType = .mp4
        recording.videoCodecType = .h264

        sink = StreamSink(start: start)
        stream = SCStream(filter: filter, configuration: config, delegate: nil)
        input = InputRecorder(start: start, area: area)
        do {
            try stream.addRecordingOutput(SCRecordingOutput(configuration: recording, delegate: sink))
            try stream.addStreamOutput(sink, type: .microphone, sampleHandlerQueue: sink.queue)
            try await stream.startCapture()
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        input.begin()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.elapsed = Date().timeIntervalSince(self.start)
                self.micLevel = self.sink.level
                let voice = self.sink.voice
                if voice != self.voice { self.voice = voice }
            }
        }
        log.info("Recording \(self.id, privacy: .public) into \(self.dir.path, privacy: .public)")
    }

    /// The window alone in window mode; otherwise the display without the app's own windows (HUD, frame, label, guide marks).
    static func filter(for target: CaptureTarget, content: SCShareableContent) throws -> SCContentFilter {
        if target.mode == .window, target.windowIDs.count == 1, let windowID = target.windowIDs.first {
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else { throw CaptureError.notFound(target.appName.map { "\($0) window" } ?? "window") }
            return SCContentFilter(desktopIndependentWindow: window)
        }
        guard let display = content.displays.first(where: { $0.displayID == target.displayID }) else {
            throw CaptureError.notFound("display")
        }
        if target.mode == .window, !target.windowIDs.isEmpty {
            // One visible window drawn from several (B-017): just those windows, cropped to their joint frame (`configuration`).
            // ponytail: the crop stays where the window was at the start; follow it if apps like this get moved mid-recording.
            let windows = content.windows.filter { target.windowIDs.contains($0.windowID) }
            guard windows.count == target.windowIDs.count else { throw CaptureError.notFound(target.appName.map { "\($0) window" } ?? "window") }
            return SCContentFilter(display: display, including: windows)
        }
        let ourApp = content.applications.filter { $0.processID == getpid() }
        return SCContentFilter(display: display, excludingApplications: ourApp, exceptingWindows: [])
    }

    /// Output size (long side ≤ 1280) and, in area mode or for a window drawn from several, the part of the display to capture.
    static func configuration(for target: CaptureTarget) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let frame = TokenEstimator.frameSize(for: target.rect.size)
        config.width = Int(frame.width)
        config.height = Int(frame.height)
        if target.mode == .area || target.windowIDs.count > 1 { config.sourceRect = target.rect }
        return config
    }

    static func windowFrame(_ id: CGWindowID) -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              let dict = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: dict)
    }

    private func finishCapture() async throws {
        ticker?.invalidate()
        input.end()
        elapsed = Date().timeIntervalSince(start)
        try await stream.stopCapture()
        // Don't let Stop hang if the recording output never reports back.
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { [sink] in try await sink.waitForFinish() }
            group.addTask {
                try await Task.sleep(for: .seconds(10))
                throw CaptureError.notFound("finished video file")
            }
            try await group.next()
            group.cancelAll()
        }
    }

    /// Stops and writes the raw package. Returns the `.partial` folder.
    func stop() async throws -> URL {
        try await finishCapture()
        let defaults = UserDefaults.standard
        let frame = TokenEstimator.frameSize(for: target.rect.size)
        let manifest = Manifest(
            schemaVersion: Manifest.currentSchemaVersion, id: id, title: "Untitled recording", createdAt: start,
            durationSec: (elapsed * 10).rounded() / 10, status: .processing,
            capture: .init(mode: target.mode,
                           rect: .init(x: globalRect.minX, y: globalRect.minY, width: globalRect.width, height: globalRect.height),
                           displayScale: NSScreen.with(displayID: target.displayID)?.backingScaleFactor.native ?? 2,
                           frameSize: .init(width: Int(frame.width), height: Int(frame.height))),
            transcription: .init(model: defaults.string(forKey: Prefs.model) ?? ModelCatalog.baseEn,
                                 language: defaults.string(forKey: Prefs.language) ?? "en"),
            counts: .init(frames: 0, clicks: input.clicks.count, words: 0),
            tokenEstimate: 0)
        try writeJSON(manifest, "manifest")
        try writeJSON(input.clicks, "clicks")
        try writeJSON(input.cursor, "cursor")
        log.info("Stopped \(self.id, privacy: .public): \(self.elapsed)s, \(self.input.clicks.count) clicks")
        return dir
    }

    func discard() async {
        try? await finishCapture()
        try? FileManager.default.removeItem(at: dir)
    }

    private func writeJSON<T: Encodable>(_ value: T, _ name: String) throws {
        try PackageWriter.writeJSON(value, dir, name)
    }
}

/// Receives microphone buffers (for the level meter and the voice check) and the recording output's finish callback,
/// both on ScreenCaptureKit's queues.
private final class StreamSink: NSObject, SCStreamOutput, SCRecordingOutputDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "io.github.vadlogan.recorder.audio")
    private let lock = NSLock()
    private let start: Date
    private var _level: Float = 0
    private var check = VoiceCheck()
    private var _voice: Set<VoiceProblem> = []
    private var result: Result<Void, Error>?
    private var waiter: CheckedContinuation<Void, Error>?

    var level: Float { lock.withLock { _level } }
    var voice: Set<VoiceProblem> { lock.withLock { _voice } }

    init(start: Date) { self.start = start }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .microphone else { return }
        // ponytail: assumes Float32 PCM, which is what SCStream delivers for the microphone.
        let measured = try? buffer.withAudioBufferList { list, _ -> (rms: Float, peak: Float)? in
            guard let first = list.first, let data = first.mData else { return nil }
            let samples = data.assumingMemoryBound(to: Float.self)
            let n = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            guard n > 0 else { return nil }
            var sum: Float = 0
            var peak: Float = 0
            for i in 0..<n {
                sum += samples[i] * samples[i]
                peak = max(peak, abs(samples[i]))
            }
            // dBFS; digital silence floors at -120.
            return (20 * log10(max(sqrt(sum / Float(n)), 1e-6)), 20 * log10(max(peak, 1e-6)))
        }
        guard let (rms, peak) = measured ?? nil else { return }
        let time = Date().timeIntervalSince(start)
        lock.withLock {
            _level = min(1, max(0, (rms + 50) / 50))
            _voice = check.add(time: time, rmsDb: rms, peakDb: peak)
        }
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) { complete(.success(())) }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) { complete(.failure(error)) }

    private func complete(_ r: Result<Void, Error>) {
        let w: CheckedContinuation<Void, Error>? = lock.withLock {
            guard result == nil else { return nil }
            result = r
            defer { waiter = nil }
            return waiter
        }
        w?.resume(with: r)
    }

    func waitForFinish() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let done: Result<Void, Error>? = lock.withLock {
                if result == nil { waiter = c }
                return result
            }
            if let done { c.resume(with: done) }
        }
    }
}
