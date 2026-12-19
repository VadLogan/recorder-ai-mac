import AVFoundation
import XCTest
@testable import Recorder

/// 037: the capture bar's Video | Meeting switch, the Others choice, the meeting token projection and manifest.
@MainActor
final class MeetingCaptureTests: XCTestCase {
    /// Its own defaults: the test host shares the app's bundle id, so `.standard` is the owner's settings.
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        suite = "MeetingCaptureTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func model() -> PickerModel {
        PickerModel(size: CGSize(width: 1440, height: 900), displayID: CGMainDisplayID(), defaults: defaults)
    }

    // MARK: Switch

    func testOpensInVideoEveryTimeWithoutAudioOnly() {
        defaults.set("none", forKey: PickerModel.meetingTargetKey)
        let m = model()
        XCTAssertEqual(m.kind, .video)
        XCTAssertFalse(m.audioOnly)
        XCTAssertEqual(m.choices, [.screen, .window, .area])
        XCTAssertNil(m.target?.meeting)
        // Audio only can't be picked in Video.
        m.choice = .audioOnly
        XCTAssertFalse(m.audioOnly)
    }

    func testMAndVKeysSwitch() {
        let m = model()
        XCTAssertTrue(m.key("m"))
        XCTAssertEqual(m.kind, .meeting)
        XCTAssertEqual(m.choices, [.audioOnly, .screen, .window, .area])
        XCTAssertTrue(m.key("V"))
        XCTAssertEqual(m.kind, .video)
        XCTAssertFalse(m.key("x"))
    }

    func testLastMeetingTargetIsRememberedAndVideoKeepsItsMode() {
        defaults.set("area", forKey: "captureMode")
        let first = model()
        first.kind = .meeting
        first.choice = .audioOnly
        first.save()

        let next = model()
        XCTAssertEqual(next.mode, .area)
        next.kind = .meeting
        XCTAssertEqual(next.choice, .audioOnly)
        XCTAssertEqual(next.target?.meeting?.audioOnly, true)
        XCTAssertNil(next.target?.barAnchor, "Audio only: the HUD sits bottom centre")
        // Back to Video: Audio only goes, Video's mode comes back, Video's saved mode untouched.
        next.kind = .video
        XCTAssertFalse(next.audioOnly)
        XCTAssertEqual(next.choice, .area)
        XCTAssertEqual(defaults.string(forKey: "captureMode"), "area")
    }

    func testMeetingLabel() {
        let m = model()
        XCTAssertNil(m.meetingLabel)
        m.kind = .meeting
        m.choice = .audioOnly
        m.others = nil
        XCTAssertEqual(m.meetingLabel, "Audio only · mic and all apps’ sound")
        m.others = OthersApp(name: "Zoom", bundleID: "us.zoom.xos")
        m.choice = .area
        m.rect = CGRect(x: 10, y: 10, width: 800, height: 600)
        XCTAssertEqual(m.meetingLabel, "Area · 800 × 600 · mic and the front app’s sound", "043: Area follows the app on top")
    }

    func testHUDTexts() {
        let zoom = OthersApp(name: "Zoom", bundleID: "us.zoom.xos")
        XCTAssertEqual(MeetingText.othersLabel(nil, quit: false), "Others")
        XCTAssertEqual(MeetingText.othersLabel(zoom, quit: false), "Others · Zoom")
        XCTAssertEqual(MeetingText.othersLabel(zoom, quit: true), "Zoom quit")
        XCTAssertEqual(MeetingText.othersLabel(zoom, quit: false, noAccess: true), "No access to app sound", "B-044: audio capture denied")
        let window = CaptureTarget(mode: .window, displayID: 1, rect: .zero, appName: "Call", meeting: .init())
        XCTAssertEqual(MeetingText.sharing(window), "App window · Call")
        XCTAssertEqual(MeetingText.sharing(CaptureTarget(mode: .screen, displayID: 1, rect: .zero, meeting: .init(audioOnly: true))), "Audio only")
        XCTAssertEqual(MeetingText.sharing(CaptureTarget(mode: .area, displayID: 1, rect: .zero, meeting: .init())), "Area")
    }

    // MARK: Others source (043)

    func testAnAppAndItsHelpers() {
        let own = "io.github.vadlogan.recorder"
        let running = ["com.google.Chrome", "com.google.Chrome.helper", "com.google.Chrome.helper.Renderer", "com.google.Chromecast",
                       "com.microsoft.teams2", "com.microsoft.teams2.helper", "com.microsoft.teams2.modulehost",
                       "com.apple.Safari", "com.apple.WebKit.GPU", own, "\(own).helper"]
        func helpers(_ app: String) -> [String] { running.filter { OthersSource.isPart($0, of: app, own: own) } }
        XCTAssertEqual(helpers("com.google.Chrome"), ["com.google.Chrome", "com.google.Chrome.helper", "com.google.Chrome.helper.Renderer"],
                       "prefix plus a dot: Chromecast is another app")
        XCTAssertEqual(helpers("com.microsoft.teams2"), ["com.microsoft.teams2", "com.microsoft.teams2.helper", "com.microsoft.teams2.modulehost"])
        XCTAssertEqual(helpers("com.apple.Safari"), ["com.apple.Safari", "com.apple.WebKit.GPU"], "Safari plays through WebKit.GPU")
        XCTAssertEqual(helpers("io.github.vadlogan"), [], "Recorder never")
    }

    /// B-038: a Chromium web app (`<browser>.app.<id>`) plays through its browser's helper.
    func testAChromiumWebAppAndItsBrowsersHelpers() {
        let own = "io.github.vadlogan.recorder"
        let youtube = "com.google.Chrome.app.agimnkijcaahngcdmfeangaknmldooml"
        let edgeApp = "com.microsoft.edgemac.app.abc"
        let running = ["com.google.Chrome", "com.google.Chrome.helper", "com.google.Chrome.helper.Renderer", youtube,
                       "com.microsoft.edgemac", "com.microsoft.edgemac.helper", edgeApp, own, "\(own).helper"]
        func helpers(_ app: String) -> [String] { running.filter { OthersSource.isPart($0, of: app, own: own) } }
        XCTAssertEqual(helpers(youtube), ["com.google.Chrome.helper", "com.google.Chrome.helper.Renderer", youtube])
        XCTAssertEqual(helpers(edgeApp), ["com.microsoft.edgemac.helper", edgeApp])
        XCTAssertEqual(helpers("\(own).app.x"), [], "Recorder never")
    }

    /// B-044: which Core Audio processes the Others tap holds (one app) or leaves out (all apps).
    func testTheTapsProcesses() {
        let own = "io.github.vadlogan.recorder", ownPID: pid_t = 100
        let youtube = "com.google.Chrome.app.agimnkijcaahngcdmfeangaknmldooml"
        var list: [OthersTap.Process] = [
            .init(id: 1, bundleID: youtube, pid: 10), .init(id: 2, bundleID: "com.google.Chrome", pid: 11),
            .init(id: 3, bundleID: "us.zoom.xos", pid: 12), .init(id: 4, bundleID: own, pid: ownPID),
            .init(id: 5, bundleID: "\(own).helper", pid: 101), .init(id: 6, bundleID: nil, pid: ownPID), .init(id: 7, bundleID: nil, pid: 13),
        ]
        func tap(_ app: String?) -> OthersTap.Selection { OthersTap.selection(list, app: app, own: own, ownPID: ownPID) }
        XCTAssertEqual(tap(youtube), .only([1]), "no helper playing yet: the web app's own process only")
        list.append(.init(id: 8, bundleID: "com.google.Chrome.helper", pid: 14))
        XCTAssertEqual(tap(youtube), .only([1, 8]), "the browser helper that starts on play is added")
        XCTAssertEqual(tap("us.zoom.xos"), .only([3]))
        XCTAssertEqual(tap(own), .only([]), "Recorder never, even picked")
        XCTAssertEqual(tap(nil), .allBut([4, 5, 6]), "all apps: every process but Recorder's")
    }

    func testTheAppOnTopOfTheArea() {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let other = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let windows: [OthersSource.Window] = [
            .init(pid: 9, layer: 25, frame: display),                                 // a panel above everything
            .init(pid: 1, layer: 0, frame: CGRect(x: 1600, y: 100, width: 800, height: 600)), // on the other display
            .init(pid: 4, layer: 0, frame: CGRect(x: 100, y: 100, width: 800, height: 600)),  // Recorder
            .init(pid: 2, layer: 0, frame: CGRect(x: 300, y: 300, width: 800, height: 600)),
            .init(pid: 3, layer: 0, frame: CGRect(x: 0, y: 0, width: 1440, height: 900)),
        ]
        XCTAssertEqual(OthersSource.frontPID(windows, display: display, ownPID: 4), 2)
        XCTAssertEqual(OthersSource.frontPID(windows, display: other, ownPID: 4), 1)
        XCTAssertNil(OthersSource.frontPID(Array(windows.prefix(3)), display: display, ownPID: 4), "only the desktop: all apps")
    }

    func testWhichOthersEachTargetGets() {
        let zoom = OthersApp(name: "Zoom", bundleID: "us.zoom.xos")
        let chrome = OthersApp(name: "Google Chrome", bundleID: "com.google.Chrome")
        let m = model()
        m.kind = .meeting
        m.others = zoom
        m.choice = .audioOnly
        XCTAssertEqual(m.target?.meeting?.others, zoom, "Audio only: the pop-up's app")
        m.choice = .screen
        XCTAssertEqual(m.target?.meeting?.others, zoom, "This screen: the pop-up's app")
        m.others = nil
        XCTAssertNil(m.target?.meeting?.others, "This screen: all apps by default")
        m.others = zoom
        m.choice = .area
        m.rect = CGRect(x: 10, y: 10, width: 800, height: 600)
        XCTAssertNil(m.target?.meeting?.others, "Area: picked at Start, not from the pop-up")
        XCTAssertEqual(m.meetingLabel, "Area · 800 × 600 · mic and the front app’s sound")
        XCTAssertEqual(OthersSource.others(mode: .window, audioOnly: false, picked: zoom, window: chrome), chrome, "App window: its app")
        XCTAssertNil(OthersSource.others(mode: .window, audioOnly: false, picked: zoom, window: nil), "no window yet")
        XCTAssertEqual(OthersSource.others(mode: .window, audioOnly: true, picked: zoom, window: chrome), zoom, "Audio only over a window mode")
        XCTAssertEqual(MeetingText.othersLabel(zoom, quit: false, notice: true), "Recording Zoom’s sound")
        XCTAssertEqual(MeetingText.othersLabel(nil, quit: false, notice: true), "No app in front: recording all apps’ sound")
    }

    // MARK: Others

    private let running = [
        OthersMenu.Running(pid: 1, bundleID: "com.apple.Notes", name: "Notes"),
        OthersMenu.Running(pid: 2, bundleID: "us.zoom.xos", name: "Zoom"),
        OthersMenu.Running(pid: 3, bundleID: "com.google.Chrome", name: "Google Chrome"),
        OthersMenu.Running(pid: 4, bundleID: "io.github.vadlogan.recorder", name: "Recorder"),
        OthersMenu.Running(pid: 5, bundleID: "com.apple.Music", name: "Music"),
        OthersMenu.Running(pid: 6, bundleID: "com.example.NoWindow", name: "No Window"),
    ]

    func testOthersListsAppsWithAWindowPlayingFirstWithoutRecorder() {
        let entries = OthersMenu.entries(running, windowPIDs: [1, 2, 3, 4, 5], playing: ["us.zoom.xos", "com.google.Chrome.helper"],
                                         ownBundleID: "io.github.vadlogan.recorder")
        XCTAssertEqual(entries.map(\.app.name), ["Google Chrome", "Zoom", "Music", "Notes"])
        XCTAssertEqual(entries.map(\.playing), [true, true, false, false])
    }

    func testOthersIsAlphabeticalWithoutMarksWhenPlayingIsUnknown() {
        let entries = OthersMenu.entries(running, windowPIDs: [1, 2, 5], playing: nil, ownBundleID: nil)
        XCTAssertEqual(entries.map(\.app.name), ["Music", "Notes", "Zoom"])
        XCTAssertEqual(entries.map(\.playing), [nil, nil, nil])
    }

    func testOthersRememberedByBundleIDWithFallbackToAllApps() {
        let entries = OthersMenu.entries(running, windowPIDs: [1, 2], playing: [], ownBundleID: nil)
        XCTAssertNil(OthersMenu.remembered(nil, in: entries), "All apps by default")
        XCTAssertEqual(OthersMenu.remembered("us.zoom.xos", in: entries), OthersApp(name: "Zoom", bundleID: "us.zoom.xos"))
        XCTAssertNil(OthersMenu.remembered("com.apple.Music", in: entries), "not running with a window: All apps")
    }

    func testOthersChoiceIsSavedWithTheMeetingAndKeptAcrossTargets() {
        let m = model()
        m.kind = .meeting
        XCTAssertNil(m.others)
        let app = OthersApp(name: "Zoom", bundleID: "us.zoom.xos")
        m.others = app
        m.choice = .window
        m.choice = .screen
        XCTAssertEqual(m.others, app, "picking a target doesn't change Others")
        XCTAssertEqual(m.target?.meeting?.others, app)
        m.save()
        XCTAssertEqual(defaults.string(forKey: PickerModel.meetingOthersKey), "us.zoom.xos")
    }

    // MARK: Tokens

    func testMeetingTokenProjection() {
        XCTAssertEqual(TokenEstimator.meetingPerMinuteText, "0.2k")
        XCTAssertEqual(TokenEstimator.meetingProjected(seconds: 60, area: nil), 200, accuracy: 0.001)
        XCTAssertEqual(TokenEstimator.meetingProjected(seconds: 0, area: nil), 0)
        let area = CGSize(width: 760, height: 560)
        XCTAssertEqual(TokenEstimator.meetingProjected(seconds: 120, area: area), TokenEstimator.frameTokens(area) + 400, accuracy: 0.001)
    }

    // MARK: Manifest

    private func manifest(_ target: CaptureTarget) throws -> (MeetingManifest, [String: Any]) {
        let m = RecordingSession.meetingManifest(id: "01TEST", start: Date(timeIntervalSince1970: 0), elapsed: 62.04, target: target,
                                                 globalRect: target.rect.offsetBy(dx: 100, dy: 0), displayScale: 2,
                                                 transcription: .init(model: "openai_whisper-base", language: "en"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try PackageWriter.writeJSON(m, dir, "manifest")
        XCTAssertEqual(try MeetingManifest.load(from: dir), m)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("manifest.json"))) as! [String: Any]
        return (m, json)
    }

    func testManifestAudioOnly() throws {
        let (m, json) = try manifest(CaptureTarget(mode: .screen, displayID: 1, rect: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                                    meeting: .init(audioOnly: true)))
        XCTAssertEqual(json["kind"] as? String, "meeting")
        XCTAssertEqual(m.status, .processing)
        XCTAssertEqual(m.durationSec, 62)
        let capture = try XCTUnwrap(json["capture"] as? [String: Any])
        XCTAssertEqual(capture["mode"] as? String, "none")
        XCTAssertEqual(Set(capture.keys), ["mode", "displayScale"])
        let audio = try XCTUnwrap(json["audio"] as? [String: Any])
        XCTAssertEqual(audio["microphone"] as? Bool, true)
        XCTAssertEqual(audio["system"] as? Bool, true)
        XCTAssertNil(audio["systemApp"], "All apps: no systemApp")
        XCTAssertEqual(m.counts, .init(frames: 0, clicks: 0, words: 0))
    }

    func testManifestPerSharedTarget() throws {
        let zoom = OthersApp(name: "Zoom", bundleID: "us.zoom.xos")
        for mode in [Manifest.Capture.Mode.screen, .window, .area] {
            let (m, _) = try manifest(CaptureTarget(mode: mode, displayID: 1, rect: CGRect(x: 240, y: 140, width: 760, height: 560),
                                                     meeting: .init(others: zoom)))
            XCTAssertEqual(m.capture.mode.rawValue, mode.rawValue)
            XCTAssertEqual(m.capture.rect, .init(x: 340, y: 140, width: 760, height: 560))
            XCTAssertEqual(m.capture.frameSize, .init(width: 760, height: 560))
            XCTAssertEqual(m.audio.systemApp, .init(name: "Zoom", bundleId: "us.zoom.xos"))
        }
    }

    // MARK: Writer

    /// B-033: each track keeps its time on the session clock, silence where nothing came. Me starts at 5 s (a late mic);
    /// Others, in system audio's format (stereo, non-interleaved), plays 0–2 s and 6–8 s (its app quit and came back).
    func testWriterKeepsEachTrackOnTheSessionClock() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let writer = try MeetingWriter(dir: dir, videoSize: nil)
        let step = 4_800, rate = 48_000
        // Host-clock-like times: the session starts at the first buffer, 1000 s here.
        let offset = 1_000 * rate
        func tone(_ count: Int) -> ArraySlice<Float> { ArraySlice((0..<count).map { sin(Float($0) * 0.06) * 0.5 }) }
        for frame in stride(from: 0, to: 8 * rate, by: step) {
            let t = frame / rate
            writer.queue.sync {
                if t < 2 || t >= 6 { writer.append(stereo(tone(step), at: offset + frame), to: .others) }
                if t >= 5 { writer.append(mono(tone(step), at: offset + frame), to: .me) }
            }
            try await Task.sleep(for: .milliseconds(1))
        }
        try await writer.finish()

        let asset = AVURLAsset(url: dir.appendingPathComponent("audio.m4a"))
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 2)
        /// Seconds from the file's start to the first sound at or after `from` seconds.
        func sound(_ samples: [Float], from: Double = 0) -> Double? {
            let start = Int(from * 16_000)
            guard start < samples.count else { return nil }
            return samples[start...].firstIndex { abs($0) > 0.1 }.map { Double($0) / 16_000 }
        }
        let me = try samples(tracks[0], asset), others = try samples(tracks[1], asset)
        XCTAssertEqual(sound(me) ?? -1, 5, accuracy: 0.15, "Me starts at 5 s, not at the file's start")
        XCTAssertEqual(sound(others) ?? -1, 0, accuracy: 0.15)
        XCTAssertEqual(sound(others, from: 2.5) ?? -1, 6, accuracy: 0.15, "Others comes back at 6 s, after its pause")
        XCTAssertEqual(Double(me.count) / 16_000, 8, accuracy: 0.2)
    }

    /// B-044: the Others tap never delivered (access off, no output device), yet the file still holds Me then Others,
    /// Others silent to the end: tracks are read by position, so a missing Others would leave Me alone and a missing Me
    /// would read Others as Me.
    func testATrackThatGotNothingIsSilenceToTheEnd() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let writer = try MeetingWriter(dir: dir, videoSize: nil)
        let step = 4_800, rate = 48_000, offset = 1_000 * rate
        for frame in stride(from: 0, to: 3 * rate, by: step) {
            let tone = ArraySlice((0..<step).map { sin(Float($0) * 0.06) * 0.5 })
            writer.queue.sync { writer.append(mono(tone, at: offset + frame), to: .me) }
            try await Task.sleep(for: .milliseconds(1))
        }
        try await writer.finish()

        let asset = AVURLAsset(url: dir.appendingPathComponent("audio.m4a"))
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 2, "Others is in the file even though nothing came")
        guard tracks.count == 2 else { return }
        let me = try samples(tracks[0], asset), others = try samples(tracks[1], asset)
        XCTAssertGreaterThan(me.map(abs).max() ?? 0, 0.1, "the first track is still Me")
        XCTAssertEqual(others.map(abs).max() ?? 1, 0, accuracy: 0.001)
        XCTAssertEqual(Double(others.count) / 16_000, 3, accuracy: 0.2, "Others is silence to the end")
    }
}

/// A track as 16 kHz mono floats from the file's start, each buffer placed by its time (as 038's reader does).
private func samples(_ track: AVAssetTrack, _ asset: AVAsset) throws -> [Float] {
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
    ])
    reader.add(output)
    reader.startReading()
    var result: [Float] = []
    while let buffer = output.copyNextSampleBuffer() {
        let at = Int((buffer.presentationTimeStamp.seconds * 16_000).rounded())
        if at > result.count { result += repeatElement(0, count: at - result.count) }
        try buffer.withAudioBufferList { list, _ in
            for b in list { result += b.mData.map { Array(UnsafeBufferPointer(start: $0.assumingMemoryBound(to: Float.self), count: Int(b.mDataByteSize) / 4)) } ?? [] }
        }
    }
    return result
}

/// 48 kHz mono float samples at `frame`: a microphone's format.
private func mono(_ samples: ArraySlice<Float>, at frame: Int) -> CMSampleBuffer { pcmBuffer(samples, at: frame, channels: 1) }

/// 48 kHz stereo non-interleaved float samples (the same on both channels) at `frame`: system audio's format.
private func stereo(_ samples: ArraySlice<Float>, at frame: Int) -> CMSampleBuffer { pcmBuffer(samples, at: frame, channels: 2) }

private func pcmBuffer(_ samples: ArraySlice<Float>, at frame: Int, channels: AVAudioChannelCount) -> CMSampleBuffer {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: channels, interleaved: false)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
    buffer.frameLength = buffer.frameCapacity
    for channel in 0..<Int(channels) { samples.withUnsafeBufferPointer { buffer.floatChannelData![channel].update(from: $0.baseAddress!, count: samples.count) } }
    var sample: CMSampleBuffer?
    CMAudioSampleBufferCreateWithPacketDescriptions(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                                                    formatDescription: format.formatDescription, sampleCount: samples.count,
                                                    presentationTimeStamp: CMTime(value: CMTimeValue(frame), timescale: 48_000),
                                                    packetDescriptions: nil, sampleBufferOut: &sample)
    CMSampleBufferSetDataBufferFromAudioBufferList(sample!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
                                                   bufferList: buffer.audioBufferList)
    return sample!
}
