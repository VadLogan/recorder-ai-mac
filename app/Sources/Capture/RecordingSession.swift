import AppKit
import os
@preconcurrency import ScreenCaptureKit

private let log = Logger(subsystem: "io.github.vadlogan.recorder", category: "capture")

enum CaptureError: LocalizedError {
    case notFound(String)
    /// A meeting's system audio (037): couldn't start, or stopped.
    case systemAudio(String)
    var errorDescription: String? {
        switch self {
        case .notFound(let what): "Couldn't find the \(what) to record."
        case .systemAudio(let why): "Recording system audio failed, so nothing was saved. \(why)"
        }
    }
}

/// One recording, from Record to Stop. Writes into `<recordings>/.<id>.partial/`:
/// video.mp4 (video + microphone, via SCRecordingOutput), clicks.json, cursor.json and a manifest
/// with status `processing`. A3 adds frames and transcript and renames the folder to `<id>`.
/// A meeting (037) writes video.mp4 (or audio.m4a, Audio only) with a Me and an Others track through `MeetingWriter`,
/// and a meeting manifest; no clicks, cursor or marks.
@Observable @MainActor
final class RecordingSession {
    let id: String
    let target: CaptureTarget
    let dir: URL
    let start = Date()
    private(set) var elapsed: Double = 0
    private(set) var micLevel: Float = 0
    private(set) var voice: Set<VoiceProblem> = []
    /// A meeting's choices (037); nil for a Video recording.
    let meeting: CaptureTarget.Meeting?
    /// The Others track's level (system audio), 0...1.
    private(set) var othersLevel: Float = 0
    /// The picked Others app has quit; recording goes on.
    private(set) var othersQuit = false
    /// A meeting's stream stopped with an error (on the main actor). The controller discards the meeting.
    @ObservationIgnored var failed: ((Error) -> Void)?
    let input: InputRecorder
    /// Point and Draw marks (033).
    let marks = RecordingMarks()
    /// Capture area in Quartz global points now (window mode: where the window is).
    @ObservationIgnored let area: () -> CGRect?
    /// Called on every tick (10 Hz), after the crop has followed the window.
    @ObservationIgnored var tick: (() -> Void)?

    @ObservationIgnored private let stream: SCStream
    @ObservationIgnored private let sink: StreamSink
    /// One app picked as Others: the stream whose filter holds only that app, for its sound.
    @ObservationIgnored private var othersStream: SCStream?
    @ObservationIgnored private var quitObserver: NSObjectProtocol?
    @ObservationIgnored private var ticker: Timer?
    /// Area in Quartz global points at the start (window mode: the window's frame then).
    @ObservationIgnored private let globalRect: CGRect
    /// Window mode: the stream's configuration, whose crop moves with the window (`followWindow`).
    @ObservationIgnored private let config: SCStreamConfiguration

    var level: LengthLevel { LengthLevel(seconds: elapsed) }
    /// A meeting has no length warning (037) and no voice check: listening in silence is normal.
    var status: RecordingStatus { RecordingStatus(length: meeting == nil ? level : .ok, voice: meeting == nil ? voice : []) }
    /// The projection plus one still per mark (033). A meeting: its transcript, plus the first frame when shared.
    var tokens: Double {
        if let meeting { return TokenEstimator.meetingProjected(seconds: elapsed, area: meeting.audioOnly ? nil : target.rect.size) }
        return TokenEstimator.projected(seconds: elapsed, area: target.rect.size) + Double(marks.marks.count) * TokenEstimator.frameTokens(target.rect.size)
    }
    /// Seconds from the start, as clicks are timed.
    var now: Double { (Date().timeIntervalSince(start) * 100).rounded() / 100 }

    init(target: CaptureTarget, root: URL) async throws {
        var target = target
        // Area's Others is the app on top of its display now, at Start (043); later focus changes change nothing.
        if target.mode == .area, target.meeting?.audioOnly == false { target.meeting?.others = OthersSource.front(on: target.displayID) }
        self.target = target
        meeting = target.meeting
        let meeting = target.meeting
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
        if let meeting {
            // All apps: system audio from this stream; one app (always in App window, 043): from `othersStream`.
            // Never Recorder's own sounds.
            config.capturesAudio = meeting.others == nil
            config.excludesCurrentProcessAudio = true
            if meeting.audioOnly { Self.idle(config) }
        }

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        input = InputRecorder(start: start, area: area)
        do {
            let videoSize = meeting?.audioOnly == false ? CGSize(width: config.width, height: config.height) : nil
            let writer = meeting == nil ? nil : try MeetingWriter(dir: dir, videoSize: videoSize)
            sink = StreamSink(start: start, writer: writer)
            stream = SCStream(filter: filter, configuration: config, delegate: meeting == nil ? nil : sink)
            if let meeting {
                if !meeting.audioOnly { try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue) }
                if let app = meeting.others {
                    othersStream = try await Self.othersStream(app, display: target.displayID, sink: sink)
                } else {
                    try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: sink.queue)
                }
            } else {
                let recording = SCRecordingOutputConfiguration()
                recording.outputURL = dir.appendingPathComponent("video.mp4")
                recording.outputFileType = .mp4
                recording.videoCodecType = .h264
                try stream.addRecordingOutput(SCRecordingOutput(configuration: recording, delegate: sink))
            }
            try stream.addStreamOutput(sink, type: .microphone, sampleHandlerQueue: sink.queue)
            try await stream.startCapture()
            do { try await othersStream?.startCapture() } catch {
                try? await stream.stopCapture()
                throw CaptureError.systemAudio(error.localizedDescription)
            }
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        if meeting == nil {
            input.onClick = { [marks] click, global, own in
                marks.click(click, onOwnWindow: own) { ElementProbe.element(at: global) }
            }
            input.begin()
        }
        sink.stopped = { [weak self] error in
            Task { @MainActor in self?.failed?(error) }
        }
        if let app = meeting?.others {
            quitObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == app.bundleID else { return }
                MainActor.assumeIsolated { self?.othersQuit = true }
            }
        }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.elapsed = Date().timeIntervalSince(self.start)
                self.micLevel = self.sink.level
                if self.meeting != nil {
                    self.othersLevel = self.sink.othersLevel
                } else {
                    let voice = self.sink.voice
                    if voice != self.voice { self.voice = voice }
                }
                self.followWindow()
                self.tick?()
            }
        }
        log.info("Recording \(self.id, privacy: .public) into \(self.dir.path, privacy: .public)")
    }

    /// The display without the app's own windows (HUD, frame, label, marks). Window mode, cropped to the window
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

    /// The one-app Others stream (037): its filter holds only the app and its helpers (043), so only their sound is captured;
    /// its picture is the smallest and slowest there is and never read. ScreenCaptureKit keeps sending (silent) buffers
    /// after the app quits (037 spike), so the Others track runs on.
    private static func othersStream(_ app: OthersApp, display displayID: CGDirectDisplayID, sink: StreamSink) async throws -> SCStream {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CaptureError.notFound("display") }
        let own = Bundle.main.bundleIdentifier
        let running = content.applications.filter { OthersSource.isPart($0.bundleIdentifier, of: app.bundleID, own: own) }
        guard running.contains(where: { $0.bundleIdentifier == app.bundleID }) else {
            throw CaptureError.systemAudio("\(app.name) isn't running.")
        }
        let config = SCStreamConfiguration()
        idle(config)
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        let stream = SCStream(filter: SCContentFilter(display: display, including: running, exceptingWindows: []), configuration: config, delegate: sink)
        try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: sink.queue)
        return stream
    }

    /// A stream whose picture isn't recorded: 2 × 2 px, one frame a second.
    private static func idle(_ config: SCStreamConfiguration) {
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.sourceRect = .zero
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
        if let quitObserver { NSWorkspace.shared.notificationCenter.removeObserver(quitObserver) }
        quitObserver = nil
        sink.stopped = nil
        elapsed = Date().timeIntervalSince(start)
        try await stream.stopCapture()
        if let writer = sink.writer {
            try? await othersStream?.stopCapture()
            try await writer.finish()
            return
        }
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
        do { try await finishCapture() } catch {
            // A meeting is saved whole or not at all (037).
            if meeting != nil { try? FileManager.default.removeItem(at: dir) }
            throw error
        }
        let defaults = UserDefaults.standard
        let frame = TokenEstimator.frameSize(for: target.rect.size)
        let transcription = Manifest.Transcription(model: defaults.string(forKey: Prefs.model) ?? ModelCatalog.baseEn,
                                                   language: defaults.string(forKey: Prefs.language) ?? "en")
        let scale = NSScreen.with(displayID: target.displayID)?.backingScaleFactor.native ?? 2
        if meeting != nil {
            try writeJSON(Self.meetingManifest(id: id, start: start, elapsed: elapsed, target: target, globalRect: globalRect,
                                               displayScale: scale, transcription: transcription), "manifest")
            log.info("Stopped meeting \(self.id, privacy: .public): \(self.elapsed)s")
            return dir
        }
        let manifest = Manifest(
            schemaVersion: Manifest.currentSchemaVersion, id: id, title: "Untitled recording", createdAt: start,
            durationSec: (elapsed * 10).rounded() / 10, status: .processing,
            capture: .init(mode: target.mode,
                           rect: .init(x: globalRect.minX, y: globalRect.minY, width: globalRect.width, height: globalRect.height),
                           displayScale: scale,
                           frameSize: .init(width: Int(frame.width), height: Int(frame.height))),
            transcription: transcription,
            counts: .init(frames: 0, clicks: input.clicks.count, words: 0),
            tokenEstimate: 0)
        try writeJSON(manifest, "manifest")
        try writeJSON(input.clicks, "clicks")
        try writeJSON(input.cursor, "cursor")
        log.info("Stopped \(self.id, privacy: .public): \(self.elapsed)s, \(self.input.clicks.count) clicks")
        return dir
    }

    /// The meeting's raw manifest (037): status `processing`, no frames or words yet; Audio only has mode `none` and no
    /// `rect` or `frameSize`. `audio.systemApp` only when one app is Others.
    static func meetingManifest(id: String, start: Date, elapsed: Double, target: CaptureTarget, globalRect: CGRect,
                                displayScale: Double, transcription: Manifest.Transcription) -> MeetingManifest {
        let audioOnly = target.meeting?.audioOnly ?? false
        let frame = TokenEstimator.frameSize(for: target.rect.size)
        let capture = MeetingManifest.Capture(
            mode: audioOnly ? .audioOnly : MeetingManifest.Capture.Mode(rawValue: target.mode.rawValue) ?? .screen,
            rect: audioOnly ? nil : .init(x: globalRect.minX, y: globalRect.minY, width: globalRect.width, height: globalRect.height),
            displayScale: displayScale,
            frameSize: audioOnly ? nil : .init(width: Int(frame.width), height: Int(frame.height)))
        return MeetingManifest(
            schemaVersion: Manifest.currentSchemaVersion, id: id, title: "Untitled meeting", createdAt: start,
            durationSec: (elapsed * 10).rounded() / 10, status: .processing, capture: capture, transcription: transcription,
            audio: .init(microphone: true, system: true, systemApp: target.meeting?.others.map { .init(name: $0.name, bundleId: $0.bundleID) }),
            counts: .init(frames: 0, clicks: 0, words: 0), tokenEstimate: 0)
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
/// both on ScreenCaptureKit's queues. A meeting (037): every buffer goes to its writer, system audio sets the Others level,
/// and a stream that stops with an error calls `stopped`.
private final class StreamSink: NSObject, SCStreamOutput, SCStreamDelegate, SCRecordingOutputDelegate, @unchecked Sendable {
    let queue: DispatchQueue
    let writer: MeetingWriter?
    /// Set on the main actor before capture and cleared at Stop; read on ScreenCaptureKit's queue.
    var stopped: ((Error) -> Void)?
    private let lock = NSLock()
    private let start: Date
    private var _level: Float = 0
    private var _othersLevel: Float = 0
    private var check = VoiceCheck()
    private var _voice: Set<VoiceProblem> = []
    private var result: Result<Void, Error>?
    private var waiter: CheckedContinuation<Void, Error>?

    var level: Float { lock.withLock { _level } }
    var othersLevel: Float { lock.withLock { _othersLevel } }
    var voice: Set<VoiceProblem> { lock.withLock { _voice } }

    init(start: Date, writer: MeetingWriter? = nil) {
        self.start = start
        self.writer = writer
        queue = writer?.queue ?? DispatchQueue(label: "io.github.vadlogan.recorder.audio")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if let writer {
            switch type {
            case .screen: writer.append(buffer, to: .video)
            case .microphone: writer.append(buffer, to: .me)
            case .audio:
                writer.append(buffer, to: .others)
                if let (rms, _) = Self.measure(buffer) { lock.withLock { _othersLevel = Self.meter(rms) } }
            @unknown default: break
            }
        }
        guard type == .microphone, let (rms, peak) = Self.measure(buffer) else { return }
        let time = Date().timeIntervalSince(start)
        lock.withLock {
            _level = Self.meter(rms)
            _voice = check.add(time: time, rmsDb: rms, peakDb: peak)
        }
    }

    /// RMS and peak in dBFS of the first channel.
    // ponytail: assumes Float32 PCM, which is what SCStream delivers for the microphone and system audio.
    private static func measure(_ buffer: CMSampleBuffer) -> (rms: Float, peak: Float)? {
        let measured = try? buffer.withAudioBufferList { list, _ -> (rms: Float, peak: Float)? in
            guard let first = list.first, let data = first.mData else { return nil }
            return VoiceCheck.measure(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self),
                                                          count: Int(first.mDataByteSize) / MemoryLayout<Float>.size))
        }
        return measured ?? nil
    }

    /// -50 dB … 0 dB onto the level bar.
    private static func meter(_ rms: Float) -> Float { min(1, max(0, (rms + 50) / 50)) }

    func stream(_ stream: SCStream, didStopWithError error: Error) { stopped?(error) }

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
