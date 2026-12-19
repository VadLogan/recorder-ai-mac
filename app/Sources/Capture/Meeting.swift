import AppKit
import AVFoundation
import CoreAudio
@preconcurrency import ScreenCaptureKit

/// The capture bar's switch (024). The bar opens in Video every time.
enum CaptureKind: String, CaseIterable {
    case video, meeting
    var title: String { self == .video ? "Video" : "Meeting" }
}

/// The one app whose sound is the meeting's Others track (037). Nil wherever it is optional means every app's sound.
struct OthersApp: Equatable, Hashable, Sendable {
    var name: String
    var bundleID: String
}

extension CaptureTarget {
    /// A meeting's choices on top of the target (037). Audio only records no picture: the target is then the whole
    /// display, used only to pick the display.
    struct Meeting: Equatable {
        var audioOnly = false
        var others: OthersApp?
    }
}

extension MeetingManifest.Capture.Mode {
    /// The capture bar's segment, B-018's names for the shared targets.
    var title: String {
        switch self {
        case .audioOnly: "Audio only"
        case .screen: Manifest.Capture.Mode.screen.title
        case .window: Manifest.Capture.Mode.window.title
        case .area: Manifest.Capture.Mode.area.title
        }
    }
}

/// What the meeting HUD and the bar's label say (037).
enum MeetingText {
    /// "mic and all apps’ sound", "mic and Zoom’s sound".
    static func sources(_ others: OthersApp?) -> String {
        "mic and \(others.map { "\($0.name)’s" } ?? "all apps’") sound"
    }

    /// The Others level's label: "Others", "Others · Zoom", or "Zoom quit" once the app has quit.
    /// `notice`: Area's first seconds (043), which app's sound is recorded.
    static func othersLabel(_ others: OthersApp?, quit: Bool, notice: Bool = false) -> String {
        if notice { return others.map { "Recording \($0.name)’s sound" } ?? "No app in front: recording all apps’ sound" }
        guard let others else { return "Others" }
        return quit ? "\(others.name) quit" : "Others · \(others.name)"
    }

    /// What is shared: "Audio only", "This screen", "App window · Zoom", "Area".
    static func sharing(_ target: CaptureTarget) -> String {
        if target.meeting?.audioOnly == true { return "Audio only" }
        if target.mode == .window, let app = target.appName { return "\(target.mode.title) · \(app)" }
        return target.mode.title
    }
}

/// The Others pop-up's apps (037): running apps with a window, Recorder never among them, apps playing sound first.
enum OthersMenu {
    struct Entry: Equatable, Identifiable {
        var app: OthersApp
        var pid: pid_t
        /// Nil when Core Audio can't tell (then the list is alphabetical, with no marks).
        var playing: Bool?
        var id: String { app.bundleID }
    }

    struct Running { var pid: pid_t; var bundleID: String?; var name: String? }

    /// Pure, for the tests. `playing` holds the bundle ids of processes playing sound, nil when unknown.
    static func entries(_ running: [Running], windowPIDs: Set<pid_t>, playing: Set<String>?, ownBundleID: String?) -> [Entry] {
        var seen = Set<String>()
        let entries: [Entry] = running.compactMap { r in
            guard let id = r.bundleID, id != ownBundleID, windowPIDs.contains(r.pid), seen.insert(id).inserted else { return nil }
            return Entry(app: OthersApp(name: r.name ?? id, bundleID: id), pid: r.pid, playing: playing.map { isPlaying(id, $0) })
        }
        return entries.sorted {
            let a = $0.playing == true, b = $1.playing == true
            return a != b ? a : $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending
        }
    }

    /// An app plays sound itself or through one of its helpers (`OthersSource.isPart`).
    static func isPlaying(_ bundleID: String, _ playing: Set<String>) -> Bool {
        playing.contains { OthersSource.isPart($0, of: bundleID, own: nil) }
    }

    /// The remembered app if it is running now, else nil (All apps).
    static func remembered(_ bundleID: String?, in entries: [Entry]) -> OthersApp? {
        entries.first { $0.app.bundleID == bundleID }?.app
    }

    /// The live list.
    @MainActor static func current() -> [Entry] {
        let windows = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        // Normal windows (layer 0) of a usable size, on any Space or minimised.
        let pids = Set(windows.compactMap { info -> pid_t? in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict), frame.width >= 100, frame.height >= 100 else { return nil }
            return info[kCGWindowOwnerPID as String] as? pid_t
        })
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .map { Running(pid: $0.processIdentifier, bundleID: $0.bundleIdentifier, name: $0.localizedName) }
        return entries(running, windowPIDs: pids, playing: playingBundleIDs(), ownBundleID: Bundle.main.bundleIdentifier)
    }

    /// Bundle ids of the processes whose audio output is running (Core Audio, macOS 14.4+). Nil when the list can't be read.
    static func playingBundleIDs() -> Set<String>? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return nil }
        var result = Set<String>()
        for process in processes {
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            var a = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningOutput,
                                               mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(process, &a, 0, nil, &runningSize, &running) == noErr, running != 0 else { continue }
            var bundle: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            a.mSelector = kAudioProcessPropertyBundleID
            guard AudioObjectGetPropertyData(process, &a, 0, nil, &bundleSize, &bundle) == noErr,
                  let id = bundle?.takeRetainedValue() as String?, !id.isEmpty else { continue }
            result.insert(id)
        }
        return result
    }
}

/// Whose sound is Others (043): App window → the window's app, Area → the app on top at Start, This screen and
/// Audio only → the pop-up's app (nil: all apps). One app always comes with its helpers.
enum OthersSource {
    /// `id` is `app` or one of its helpers: bundle id `app` + "." (com.google.Chrome.helper); Safari also plays through
    /// WebKit.GPU, shared by every WebKit app. A Chromium web app (`<browser>.app.<id>`) plays through its browser's
    /// helper (`<browser>.helper`), shared by every tab (B-038). Recorder (`own`) and its helpers never.
    static func isPart(_ id: String, of app: String, own: String?) -> Bool {
        func extends(_ base: String) -> Bool { id == base || id.hasPrefix(base + ".") }
        let browser = app.range(of: ".app.").map { String(app[..<$0.lowerBound]) }
        return !(own.map(extends) ?? false) && (extends(app) || (app == "com.apple.Safari" && id == "com.apple.WebKit.GPU")
            || (browser.map { extends($0 + ".helper") } ?? false))
    }

    /// The capture bar's Others for a target; Area's is picked at Start (`front`), so nil here.
    static func others(mode: Manifest.Capture.Mode, audioOnly: Bool, picked: OthersApp?, window: OthersApp?) -> OthersApp? {
        if audioOnly { return picked }
        switch mode {
        case .screen: return picked
        case .window: return window
        case .area: return nil
        }
    }

    struct Window { var pid: pid_t; var layer: Int; var frame: CGRect }

    /// The owner of the topmost normal (layer 0) window on `display`, not Recorder. `windows` front to back.
    static func frontPID(_ windows: [Window], display: CGRect, ownPID: pid_t) -> pid_t? {
        windows.first { $0.layer == 0 && $0.pid != ownPID && $0.frame.intersects(display) }?.pid
    }

    /// The app on top of the display now; nil (all apps) if only the desktop is there.
    static func front(on displayID: CGDirectDisplayID) -> OthersApp? {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let windows = info.compactMap { w -> Window? in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, let layer = w[kCGWindowLayer as String] as? Int,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: dict) else { return nil }
            return Window(pid: pid, layer: layer, frame: frame)
        }
        return frontPID(windows, display: CGDisplayBounds(displayID), ownPID: getpid())
            .flatMap(NSRunningApplication.init(processIdentifier:)).flatMap(app)
    }

    static func app(_ running: NSRunningApplication) -> OthersApp? {
        running.bundleIdentifier.map { OthersApp(name: running.localizedName ?? $0, bundleID: $0) }
    }
}

/// Writes a meeting's media (037): `video.mp4` with the shared target, then Me, then Others, or, Audio only, `audio.m4a`
/// with Me, then Others. ScreenCaptureKit's recording output mixes the microphone and system audio into one track
/// (037 spike), so meetings write their own file. Every buffer is appended on `queue`.
/// AVAssetWriter closes a gap in an audio track, so the writer fills it with silence: each track stays on the session
/// clock, a mic that starts late or pauses and an Others app that quits and comes back included (B-033).
final class MeetingWriter: @unchecked Sendable {
    enum Track { case video, me, others }

    let queue = DispatchQueue(label: "io.github.vadlogan.recorder.meeting")
    let url: URL
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput?
    private let me = MeetingWriter.audioInput(channels: 1)
    private let others = MeetingWriter.audioInput(channels: 2)
    private var started = false
    /// The session's start: the first buffer of any track.
    private var start = CMTime.zero
    /// Where each audio track's last appended buffer ends.
    private var ends: [Track: CMTime] = [:]
    /// A shorter gap is buffer jitter, not silence.
    private static let gap = CMTime(value: 1, timescale: 10)

    /// `videoSize` nil: Audio only.
    init(dir: URL, videoSize: CGSize?) throws {
        url = dir.appendingPathComponent(videoSize == nil ? "audio.m4a" : "video.mp4")
        writer = try AVAssetWriter(outputURL: url, fileType: videoSize == nil ? .m4a : .mp4)
        if let videoSize {
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(videoSize.width), AVVideoHeightKey: Int(videoSize.height),
            ])
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            video = input
        } else {
            video = nil
        }
        writer.add(me)
        writer.add(others)
    }

    /// AAC; the microphone's rate and channel count vary by device, the writer converts.
    private static func audioInput(channels: Int) -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: channels * 64_000,
        ])
        input.expectsMediaDataInRealTime = true
        return input
    }

    /// On `queue`. The first buffer of any track starts the file; incomplete video frames (idle, blank) are skipped.
    func append(_ buffer: CMSampleBuffer, to track: Track) {
        guard buffer.isValid, track != .video || Self.isComplete(buffer) else { return }
        if !started {
            guard writer.startWriting() else { return }
            start = buffer.presentationTimeStamp
            writer.startSession(atSourceTime: start)
            started = true
        }
        let input = switch track { case .video: video; case .me: me; case .others: others }
        guard writer.status == .writing, let input, input.isReadyForMoreMediaData else { return }
        guard track != .video else { input.append(buffer); return }
        let pts = buffer.presentationTimeStamp
        // A buffer whose gap couldn't be filled yet is dropped, so its time stays open for the next one.
        guard fillSilence(input, track, until: pts, like: buffer), input.append(buffer) else { return }
        ends[track] = pts + Self.duration(buffer)
    }

    /// Silence on `track` from where it ends (or the session's start) up to `time`, in `buffer`'s format, a second at a time.
    private func fillSilence(_ input: AVAssetWriterInput, _ track: Track, until time: CMTime, like buffer: CMSampleBuffer) -> Bool {
        guard let description = buffer.formatDescription else { return true }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        var at = ends[track] ?? start
        while time - at > Self.gap {
            let frames = AVAudioFrameCount(min(format.sampleRate, ((time - at).seconds * format.sampleRate).rounded()))
            guard frames > 0, let silence = Self.silence(format, frames: frames, at: at),
                  input.isReadyForMoreMediaData, input.append(silence) else { return false }
            at = at + Self.duration(silence)
            ends[track] = at
        }
        return true
    }

    private static func duration(_ buffer: CMSampleBuffer) -> CMTime {
        let rate = buffer.formatDescription?.audioStreamBasicDescription?.mSampleRate ?? 48_000
        return CMTime(value: CMTimeValue(buffer.numSamples), timescale: CMTimeScale(rate))
    }

    /// `frames` of zeros in `format` at `time`.
    private static func silence(_ format: AVAudioFormat, frames: AVAudioFrameCount, at time: CMTime) -> CMSampleBuffer? {
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        pcm.frameLength = frames
        for b in UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList) {
            if let data = b.mData { memset(data, 0, Int(b.mDataByteSize)) }
        }
        var buffer: CMSampleBuffer?
        guard CMAudioSampleBufferCreateWithPacketDescriptions(
                allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                formatDescription: format.formatDescription, sampleCount: CMItemCount(frames),
                presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &buffer) == noErr, let buffer,
              CMSampleBufferSetDataBufferFromAudioBufferList(buffer, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                             flags: 0, bufferList: pcm.audioBufferList) == noErr else { return nil }
        return buffer
    }

    static func isComplete(_ buffer: CMSampleBuffer) -> Bool {
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int else { return false }
        return SCFrameStatus(rawValue: raw) == .complete
    }

    /// After the streams have stopped.
    func finish() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard started, writer.status == .writing else {
                    return c.resume(throwing: writer.error ?? CaptureError.notFound("meeting's sound"))
                }
                video?.markAsFinished()
                me.markAsFinished()
                others.markAsFinished()
                writer.finishWriting { [self] in
                    if writer.status == .completed { c.resume() } else { c.resume(throwing: writer.error ?? CaptureError.notFound("meeting file")) }
                }
            }
        }
    }
}
