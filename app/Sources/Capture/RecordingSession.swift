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
    /// Point and Draw marks (033).
    let marks = RecordingMarks()
    /// Capture area in Quartz global points now (window mode: where the window is).
    @ObservationIgnored let area: () -> CGRect?
    /// Called on every tick (10 Hz), after the crop has followed the window.
    @ObservationIgnored var tick: (() -> Void)?

    @ObservationIgnored private let stream: SCStream
    @ObservationIgnored private let sink: StreamSink
    @ObservationIgnored private var ticker: Timer?
    /// Area in Quartz global points at the start (window mode: the window's frame then).
    @ObservationIgnored private let globalRect: CGRect
    /// Window mode: the stream's configuration, whose crop moves with the window (`followWindow`).
    @ObservationIgnored private let config: SCStreamConfiguration

    var level: LengthLevel { LengthLevel(seconds: elapsed) }
    var status: RecordingStatus { RecordingStatus(length: level, voice: voice) }
    /// The projection plus one still per mark (033).
    var tokens: Double {
        TokenEstimator.projected(seconds: elapsed, area: target.rect.size) + Double(marks.marks.count) * TokenEstimator.frameTokens(target.rect.size)
    }
    /// Seconds from the start, as clicks are timed.
    var now: Double { (Date().timeIntervalSince(start) * 100).rounded() / 100 }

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
        self.area = area

        let config = Self.configuration(for: target)
        self.config = config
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
        input.onClick = { [marks] click, global, own in
            marks.click(click, onOwnWindow: own) { ElementProbe.element(at: global) }
        }
        input.begin()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.elapsed = Date().timeIntervalSince(self.start)
                self.micLevel = self.sink.level
                let voice = self.sink.voice
                if voice != self.voice { self.voice = voice }
                if let heard = self.sink.heardAt { self.marks.heard(at: heard) }
                self.followWindow()
                self.tick?()
            }
        }
        log.info("Recording \(self.id, privacy: .public) into \(self.dir.path, privacy: .public)")
    }

    /// The display without the app's own windows (HUD, frame, label, guide marks). Window mode, cropped to the window
    /// (`configuration`), also hides every other app's normal window, so the picked window shows as it is on screen:
    /// with the floating panels other apps put over it (a grammar tip, a popover), not covered by other windows (B-032).
    static func filter(for target: CaptureTarget, content: SCShareableContent) throws -> SCContentFilter {
        guard let display = content.displays.first(where: { $0.displayID == target.displayID }) else {
            throw CaptureError.notFound("display")
        }
        guard target.mode == .window, !target.windowIDs.isEmpty else {
            let ourApp = content.applications.filter { $0.processID == getpid() }
            return SCContentFilter(display: display, excludingApplications: ourApp, exceptingWindows: [])
        }
        let otherApps = content.applications.filter { $0.processID != getpid() }
        let picked = content.windows.filter { target.windowIDs.contains($0.windowID) }
        guard picked.count == target.windowIDs.count else { throw CaptureError.notFound(target.appName.map { "\($0) window" } ?? "window") }
        let covering = Set(coveringWindows(content.windows.map { ($0.windowID, $0.windowLayer) }, picked: target.windowIDs))
        // ponytail: normal windows opened after the start aren't hidden; refresh the filter (updateContentFilter) if that bites.
        return SCContentFilter(display: display, including: otherApps,
                               exceptingWindows: content.windows.filter { covering.contains($0.windowID) })
    }

    /// Other windows at the normal level (0): the ones that could cover the picked window. Panels, menus and the desktop sit on other levels.
    static func coveringWindows(_ windows: [(id: CGWindowID, layer: Int)], picked: [CGWindowID]) -> [CGWindowID] {
        windows.filter { $0.layer == 0 && !picked.contains($0.id) }.map(\.id)
    }

    /// Output size (long side ≤ 1280) and, in area and window mode, the part of the display to capture.
    static func configuration(for target: CaptureTarget) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let frame = TokenEstimator.frameSize(for: target.rect.size)
        config.width = Int(frame.width)
        config.height = Int(frame.height)
        if target.mode != .screen { config.sourceRect = target.rect }
        return config
    }

    /// Window mode records the window and follows it if it moves: the crop goes where the window is now.
    /// ponytail: position only, size stays as at the start; a window dragged to another display stays cropped on the first.
    private func followWindow() {
        guard target.mode == .window, target.windowIDs.count == 1, let id = target.windowIDs.first,
              let frame = Self.windowFrame(id) else { return }
        let origin = CGDisplayBounds(target.displayID).origin
        let rect = CGRect(origin: CGPoint(x: frame.minX - origin.x, y: frame.minY - origin.y), size: target.rect.size)
        guard rect != config.sourceRect else { return }
        config.sourceRect = rect
        stream.updateConfiguration(config) { error in
            if let error { log.error("Following the window: \(error.localizedDescription, privacy: .public)") }
        }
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
    private var _heardAt: Double?
    private var result: Result<Void, Error>?
    private var waiter: CheckedContinuation<Void, Error>?

    var level: Float { lock.withLock { _level } }
    var voice: Set<VoiceProblem> { lock.withLock { _voice } }
    /// Last time the mic heard speech above 011's "too quiet" level (a mark after it is live).
    var heardAt: Double? { lock.withLock { _heardAt } }

    init(start: Date) { self.start = start }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .microphone else { return }
        // ponytail: assumes Float32 PCM, which is what SCStream delivers for the microphone.
        let measured = try? buffer.withAudioBufferList { list, _ -> (rms: Float, peak: Float)? in
            guard let first = list.first, let data = first.mData else { return nil }
            return VoiceCheck.measure(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self),
                                                          count: Int(first.mDataByteSize) / MemoryLayout<Float>.size))
        }
        guard let (rms, peak) = measured ?? nil else { return }
        let time = Date().timeIntervalSince(start)
        lock.withLock {
            _level = min(1, max(0, (rms + 50) / 50))
            _voice = check.add(time: time, rmsDb: rms, peakDb: peak)
            if rms >= VoiceCheck.voiceDb { _heardAt = time }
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
