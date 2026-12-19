@preconcurrency import AVFoundation
import XCTest
@testable import Recorder

/// 038: Me / Others transcript, meeting key frames, the ready meeting package.
final class MeetingTranscriptTests: XCTestCase {
    func seg(_ start: Double, _ end: Double, _ text: String) -> TranscriptSegment { TranscriptSegment(start: start, end: end, text: text) }

    func testMergeLabelsAndSortsByStartMeFirstOnTies() {
        let merged = MeetingTranscript.merge(me: [seg(5, 6, "Sure."), seg(9, 10, "Same time")],
                                             others: [seg(0.5, 4, "Hello there."), seg(9, 11, "Other words entirely")])
        XCTAssertEqual(merged.map(\.text), ["Hello there.", "Sure.", "Same time", "Other words entirely"])
        XCTAssertEqual(merged.map(\.speaker), ["others", "me", "me", "others"])
    }

    func testEchoIsDroppedAndARealReplyIsKept() {
        let others = [seg(10, 16, "When the password is too short it just says undefined.")]
        // The other side heard through the speakers: same words, slightly later, a word missed.
        let echo = seg(10.3, 15.8, "when the password is too short it says undefined")
        // A real reply talking over them.
        let reply = seg(12, 15, "Right, I see it on my screen too.")
        let merged = MeetingTranscript.merge(me: [echo, reply], others: others)
        XCTAssertEqual(merged.map(\.text), ["When the password is too short it just says undefined.", "Right, I see it on my screen too."])
        XCTAssertEqual(merged.map(\.speaker), ["others", "me"])
    }

    func testSameWordsAtAnotherTimeAreNotEcho() {
        let others = [seg(0, 3, "Can you share the sign-up page?")]
        XCTAssertFalse(MeetingTranscript.isEcho(seg(1.5, 6, "Can you share the sign-up page?"), of: others), "overlaps less than half")
        XCTAssertTrue(MeetingTranscript.isEcho(seg(0.2, 3.1, "can you share the sign up page"), of: others))
    }

    func testEchoAcrossTwoOthersSegments() {
        let others = [seg(0, 2, "Thanks for joining."), seg(2, 5, "Can you share the sign-up page?")]
        XCTAssertTrue(MeetingTranscript.isEcho(seg(0.5, 4.5, "for joining can you share the sign-up page"), of: others))
    }

    func testMeetingFramePlanIsFirstFramePlusScenes() {
        let plan = KeyFrames.plan(duration: 62, clicks: [], scenes: [21.4, 44.8], interval: .infinity)
        XCTAssertEqual(plan.map(\.t), [0, 21.4, 44.8])
        XCTAssertEqual(plan.map(\.reason), [.interval, .scene, .scene])
        XCTAssertEqual(KeyFrames.plan(duration: 62, clicks: [], scenes: [], interval: .infinity).map(\.reason), [.interval])
    }
}

extension ProcessingTests {
    var meetingFixture: URL { fixture.deletingLastPathComponent().appendingPathComponent("sample-meeting") }

    /// `samples` (mono) as an AAC file.
    func makeAudio(_ name: String, _ samples: [Float], rate: Double = 48_000) throws -> URL {
        let url = root.appendingPathComponent("\(name).m4a")
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1])
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = buffer.frameCapacity
        for (i, x) in samples.enumerated() { buffer.floatChannelData![0][i] = x }
        try file.write(from: buffer)
        return url
    }

    /// What MeetingWriter leaves (037): the sample meeting's video, if shared, then Me (a tone), then Others (silence).
    func makeMeetingMedia(shared: Bool) async throws -> URL {
        let composition = AVMutableComposition()
        var duration = CMTime(seconds: 3, preferredTimescale: 600)
        if shared {
            let video = AVURLAsset(url: meetingFixture.appendingPathComponent("video.mp4"))
            duration = try await video.load(.duration)
            try composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
                .insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: try await video.loadTracks(withMediaType: .video)[0], at: .zero)
        }
        let tone = (0..<144_000).map { 0.3 * sin(Float($0) * 2 * .pi * 440 / 48_000) }
        for (name, samples) in [("me", tone), ("others", [Float](repeating: 0, count: 144_000))] {
            let audio = AVURLAsset(url: try makeAudio(name, samples))
            try composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
                .insertTimeRange(CMTimeRange(start: .zero, duration: try await audio.load(.duration)),
                                 of: try await audio.loadTracks(withMediaType: .audio)[0], at: .zero)
        }
        let out = root.appendingPathComponent(shared ? "media.mp4" : "media.m4a")
        try await AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)!
            .export(to: out, as: shared ? .mp4 : .m4a)
        return out
    }

    /// What Stop leaves for a meeting (037): the media and a `processing` manifest.
    func makeMeetingPartial(shared: Bool) async throws -> (dir: URL, id: String) {
        let id = ULID.make()
        let dir = root.appendingPathComponent(".\(id).partial")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: try await makeMeetingMedia(shared: shared),
                                         to: dir.appendingPathComponent(shared ? "video.mp4" : "audio.m4a"))
        var manifest = try MeetingManifest.load(from: meetingFixture)
        manifest.id = id
        manifest.status = .processing
        manifest.title = "Untitled meeting"
        manifest.counts = .init(frames: 0, clicks: 0, words: 0)
        manifest.tokenEstimate = 0
        manifest.speakers = nil  // 044: written by processing
        if !shared { manifest.capture = .init(mode: .audioOnly, displayScale: 2) }
        try PackageWriter.writeJSON(manifest, dir, "manifest")
        return (dir, id)
    }

    func readJSON<T: Decodable>(_ dir: URL, _ name: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(contentsOf: dir.appendingPathComponent("\(name).json")))
    }

    /// The real track reader: Me then Others, 16 kHz mono; a silent track counts as silent.
    func testMeetingTracksAreReadInOrder() async throws {
        let media = try await makeMeetingMedia(shared: true)
        let asset = AVURLAsset(url: media)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 2)
        let me = try Transcriber.samples(of: tracks[0], in: asset), others = try Transcriber.samples(of: tracks[1], in: asset)
        XCTAssertEqual(Double(me.count) / 16_000, 3, accuracy: 0.1)
        XCTAssertFalse(Transcriber.isSilent(me))
        XCTAssertTrue(Transcriber.isSilent(others))
        XCTAssertTrue(Transcriber.isNonSpeech("[BLANK_AUDIO]"))
        XCTAssertTrue(Transcriber.isNonSpeech("(upbeat music)"))
        XCTAssertFalse(Transcriber.isNonSpeech("Sure (I think) it works."))
    }

    func testMeetingBecomesReadyPackage() async throws {
        let (dir, id) = try await makeMeetingPartial(shared: true)
        let others = [TranscriptSegment(start: 0.6, end: 4.8, text: "Thanks for joining. Can you share the sign-up page?")]
        let me = [TranscriptSegment(start: 0.7, end: 4.6, text: "thanks for joining can you share the sign up page"),  // echo
                  TranscriptSegment(start: 5.4, end: 10.2, text: "Sure, sharing the Safari window now.")]
        let final = try await MeetingProcessor.process(partial: dir, transcribe: { media, _ in
            XCTAssertEqual(media.lastPathComponent, "video.mp4")
            return [me, others]
        })

        XCTAssertEqual(final.lastPathComponent, id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        let manifest = try MeetingManifest.load(from: final)
        let transcript: [TranscriptSegment] = try readJSON(final, "transcript")
        let frames: [KeyFrame] = try readJSON(final, "frames")
        XCTAssertEqual(manifest.status, .ready)
        XCTAssertEqual(manifest.title, "Thanks for joining. Can you share the sign-up page")
        XCTAssertEqual(transcript.map(\.speaker), ["others", "me"], "the echo is gone")
        XCTAssertEqual(manifest.counts.words, 15)
        XCTAssertEqual(manifest.counts.frames, frames.count)
        XCTAssertEqual(manifest.durationSec, 24, accuracy: 0.2)
        XCTAssertEqual(frames.first, KeyFrame(file: "frames/0001.jpg", t: 0, reason: .interval))
        XCTAssertEqual(Set(frames.dropFirst().map(\.reason)), frames.count > 1 ? [.scene] : [])
        let chars = transcript.reduce(0) { $0 + $1.text.count }
        XCTAssertEqual(manifest.tokenEstimate, Int((Double(frames.count) * 760 * 560 / 750 + Double(chars) / 4).rounded()))
        try validate(final)
    }

    func testAudioOnlyMeetingWithNoSpeechIsReady() async throws {
        let (dir, id) = try await makeMeetingPartial(shared: false)
        let final = try await MeetingProcessor.process(partial: dir, transcribe: { _, _ in [[], []] })
        XCTAssertEqual(final.lastPathComponent, id)
        let manifest = try MeetingManifest.load(from: final)
        XCTAssertEqual(manifest.status, .ready)
        XCTAssertTrue(manifest.title.hasPrefix("Meeting, "))
        XCTAssertEqual(manifest.counts, .init(frames: 0, clicks: 0, words: 0))
        XCTAssertEqual(manifest.tokenEstimate, 0)
        XCTAssertEqual(manifest.durationSec, 3, accuracy: 0.2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: final.appendingPathComponent("frames").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: final.appendingPathComponent("frames.json").path))
        let transcript: [TranscriptSegment] = try readJSON(final, "transcript")
        XCTAssertEqual(transcript, [])
        try validate(final)
    }

    /// 044: the Others lines get speakers and the manifest lists them; Me's lines are unchanged.
    func testMeetingWithTwoOtherVoicesHasSpeakers() async throws {
        let (dir, _) = try await makeMeetingPartial(shared: true)
        let others = [TranscriptSegment(start: 0.6, end: 4.8, text: "Thanks for joining."), TranscriptSegment(start: 11, end: 17.6, text: "It says undefined.")]
        let me = [TranscriptSegment(start: 5.4, end: 10.2, text: "Sure, sharing now.")]
        let final = try await MeetingProcessor.process(partial: dir, transcribe: { _, _ in [me, others] },
                                                       diarize: { _ in [SpeakerTurn(start: 0.5, end: 5, speaker: "b"), SpeakerTurn(start: 10.8, end: 18, speaker: "a")] })
        let manifest = try MeetingManifest.load(from: final)
        let transcript: [TranscriptSegment] = try readJSON(final, "transcript")
        XCTAssertEqual(transcript.map(\.speaker), ["s1", "me", "s2"])
        XCTAssertEqual(manifest.speakers, [.init(id: "s1", talkSec: 4.5), .init(id: "s2", talkSec: 7.2)])
        try validate(final)
    }

    /// 044: a failed diarizer leaves plain Others lines and a ready meeting; a silent Others track is not diarized.
    func testDiarizationFailureLeavesOthersAndSilenceGivesNoSpeakers() async throws {
        struct Boom: Error {}
        var (dir, _) = try await makeMeetingPartial(shared: true)
        var final = try await MeetingProcessor.process(partial: dir, transcribe: { _, _ in [[], [TranscriptSegment(start: 0, end: 2, text: "Hi.")]] },
                                                       diarize: { _ in throw Boom() })
        var manifest = try MeetingManifest.load(from: final)
        XCTAssertEqual(manifest.status, .ready)
        XCTAssertNil(manifest.speakers)
        XCTAssertEqual((try readJSON(final, "transcript") as [TranscriptSegment]).map(\.speaker), ["others"])
        try validate(final)

        (dir, _) = try await makeMeetingPartial(shared: false)
        final = try await MeetingProcessor.process(partial: dir, transcribe: { _, _ in [[TranscriptSegment(start: 0, end: 2, text: "Hello?")], []] },
                                                   diarize: { _ in XCTFail("nothing to diarize"); return [] })
        manifest = try MeetingManifest.load(from: final)
        XCTAssertEqual(manifest.speakers, [])
        try validate(final)
    }

    func testFailedMeetingIsMarkedFailedAndRenamed() async throws {
        let (dir, id) = try await makeMeetingPartial(shared: false)
        struct Boom: Error {}
        do {
            _ = try await MeetingProcessor.process(partial: dir, transcribe: { _, _ in throw Boom() })
            XCTFail("expected an error")
        } catch is Boom {}
        XCTAssertEqual(try MeetingManifest.load(from: root.appendingPathComponent(id)).status, .failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }

    /// Real WhisperKit on two spoken tracks: Others at 0 s, Me from 5 s. Run with RECORDER_E2E=1 (see testEndToEndTranscribesSpeech).
    func testEndToEndMeetingTranscript() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RECORDER_E2E"] == "1", "set RECORDER_E2E=1")
        /// Spoken `text`, 48 kHz mono.
        func say(_ name: String, _ text: String) throws -> [Float] {
            let caf = root.appendingPathComponent("\(name).caf")
            try Process.run(URL(fileURLWithPath: "/usr/bin/say"), arguments: ["-o", caf.path, "--data-format=LEF32@48000", text]).waitUntilExit()
            let file = try AVAudioFile(forReading: caf)
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: buffer)
            return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        }
        // 037's writer, both tracks from 0 s in 0.1 s buffers as a live capture sends them; Me speaks from 5 s.
        // Both tracks keep their real times: the writer fills gaps with silence (B-033).
        let (dir, _) = try await makeMeetingPartial(shared: false)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("audio.m4a"))
        let writer = try MeetingWriter(dir: dir, videoSize: nil)
        let me = [Float](repeating: 0, count: 5 * 48_000) + (try say("me", "Sure, sharing the Safari window now."))
        var others = try say("others", "Thanks for joining. Can you share the sign-up page?")
        others += [Float](repeating: 0, count: me.count - others.count)
        for frame in stride(from: 0, to: me.count, by: 4_800) {
            let end = min(frame + 4_800, me.count)
            writer.queue.sync {
                writer.append(pcm(others[frame..<end], at: frame), to: .others)
                writer.append(pcm(me[frame..<end], at: frame), to: .me)
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        try await writer.finish()

        let installer = await ModelInstaller()
        let final = try await MeetingProcessor.process(partial: dir, transcribe: { media, settings in
            let folder = try await installer.ensure(settings.model)
            return try await Transcriber.transcribeTracks(media: media, modelFolder: folder, language: settings.language)
        })
        if let out = ProcessInfo.processInfo.environment["RECORDER_E2E_OUT"] {
            try FileManager.default.copyItem(at: final, to: URL(fileURLWithPath: out).appendingPathComponent(final.lastPathComponent))
        }
        let transcript: [TranscriptSegment] = try readJSON(final, "transcript")
        print("E2E meeting transcript:", transcript)
        XCTAssertEqual(transcript.last?.speaker, "me", "merged by start: Me spoke last")
        let mine = transcript.filter { $0.speaker == "me" }, theirs = transcript.filter { $0.speaker == "others" }
        XCTAssertTrue(theirs.map(\.text).joined().lowercased().contains("sign"))
        XCTAssertEqual(mine.map(\.text), ["Sure, sharing the Safari window now."])
        XCTAssertEqual(mine.first?.start ?? 0, 5, accuracy: 0.5, "word times, not the window's start")
        try validate(final)
    }
}

/// 48 kHz mono float samples as a sample buffer at `frame`.
private func pcm(_ samples: ArraySlice<Float>, at frame: Int) -> CMSampleBuffer {
    var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                                           mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 4,
                                           mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                   extensions: nil, formatDescriptionOut: &format)
    let bytes = samples.count * 4
    var block: CMBlockBuffer?
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
                                       offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    samples.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes) }
    var buffer: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: samples.count,
                                                         presentationTimeStamp: CMTime(value: CMTimeValue(frame), timescale: 48_000),
                                                         packetDescriptions: nil, sampleBufferOut: &buffer)
    return buffer!
}

/// 044: Others lines get diarized speakers, numbered by first appearance; a line is split where the speaker changes.
final class MeetingSpeakersTests: XCTestCase {
    func seg(_ start: Double, _ end: Double, _ text: String, words: [TranscriptSegment.Word]? = nil) -> TranscriptSegment {
        TranscriptSegment(start: start, end: end, text: text, words: words)
    }
    func turn(_ start: Double, _ end: Double, _ speaker: String) -> SpeakerTurn { SpeakerTurn(start: start, end: end, speaker: speaker) }
    func word(_ start: Double, _ end: Double, _ text: String) -> TranscriptSegment.Word { .init(start: start, end: end, text: text) }

    func testTwoVoicesInTurnAreNumberedByFirstSpeaking() {
        // The diarizer's own labels mean nothing: "7" speaks first, so it is s1.
        let (lines, speakers) = MeetingSpeakers.assign(
            [seg(0.5, 3.5, "Hello."), seg(5.5, 8.5, "Hi, it's me."), seg(10, 11.5, "Welcome.")],
            turns: [turn(0, 4, "7"), turn(5, 9, "3"), turn(10, 12, "7")])
        XCTAssertEqual(lines.map(\.speaker), ["s1", "s2", "s1"])
        XCTAssertEqual(lines.map(\.text), ["Hello.", "Hi, it's me.", "Welcome."])
        XCTAssertEqual(speakers, [.init(id: "s1", talkSec: 6), .init(id: "s2", talkSec: 4)])
    }

    func testALineGoesToTheVoiceThatTalksMostInIt() {
        let (lines, _) = MeetingSpeakers.assign([seg(0, 10, "A long line.")], turns: [turn(0, 3, "A"), turn(3, 10, "B")])
        XCTAssertEqual(lines.map(\.speaker), ["s1"])
        XCTAssertEqual(lines.map(\.text), ["A long line."])
    }

    func testALineIsSplitAtTheWordWhereTheSpeakerChanges() {
        let words = [word(0, 0.5, " Yes,"), word(0.5, 1, " I"), word(1, 2, " agree."),
                     word(2.5, 3, " Next"), word(3, 4, " point"), word(4, 5, " please.")]
        let (lines, speakers) = MeetingSpeakers.assign([seg(0, 5, "Yes, I agree. Next point please.", words: words)],
                                                       turns: [turn(0, 2.2, "A"), turn(2.3, 5, "B")])
        XCTAssertEqual(lines, [TranscriptSegment(start: 0, end: 2, text: "Yes, I agree.", speaker: "s1"),
                               TranscriptSegment(start: 2.5, end: 5, text: "Next point please.", speaker: "s2")])
        XCTAssertEqual(speakers.map(\.id), ["s1", "s2"])
    }

    func testAWordOrTwoOfAnotherVoiceDoesNotSplitALine() {
        let words = [word(0, 1, " One"), word(1, 2, " two"), word(2, 2.3, " three"), word(2.3, 3.5, " four"), word(3.5, 4.5, " five.")]
        let (lines, speakers) = MeetingSpeakers.assign([seg(0, 4.5, "One two three four five.", words: words)],
                                                       turns: [turn(0, 2, "A"), turn(2, 2.3, "B"), turn(2.3, 4.5, "A")])
        XCTAssertEqual(lines.map(\.text), ["One two three four five."])
        XCTAssertEqual(lines.map(\.speaker), ["s1"])
        XCTAssertEqual(speakers.map(\.id), ["s1"], "a voice with no line of its own is not a speaker")
    }

    func testOneOtherVoiceIsSpeaker1AndNobodyGivesNoSpeakers() {
        let (lines, speakers) = MeetingSpeakers.assign([seg(0, 2, "Hi."), seg(3, 5, "Bye.")], turns: [turn(0, 5, "x")])
        XCTAssertEqual(lines.map(\.speaker), ["s1", "s1"])
        XCTAssertEqual(speakers, [.init(id: "s1", talkSec: 5)])
        let none = MeetingSpeakers.assign([], turns: [])
        XCTAssertEqual(none.lines, [])
        XCTAssertEqual(none.speakers, [])
    }

    func testALineOutsideEveryTurnGoesToTheNearestVoice() {
        let (lines, _) = MeetingSpeakers.assign([seg(0, 1, "First."), seg(20, 21, "Late.")], turns: [turn(0, 1, "A"), turn(10, 12, "B")])
        XCTAssertEqual(lines.map(\.speaker), ["s1", "s2"])
    }

    func testMergeKeepsSpeakerIdsAndDropsWords() {
        let merged = MeetingTranscript.merge(me: [seg(1, 2, "Me.")], others: [TranscriptSegment(start: 0, end: 1, text: "Hi.", speaker: "s1", words: [word(0, 1, "Hi.")]),
                                                                              seg(3, 4, "Plain.")])
        XCTAssertEqual(merged.map(\.speaker), ["s1", "me", "others"])
        XCTAssertNil(merged[0].words)
    }

    func testRenameSavesTheNameAndEmptyGoesBackToSpeakerN() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("schema/fixtures/sample-meeting")
        try FileManager.default.copyItem(at: fixture, to: dir)
        var m = try MeetingManifest.load(from: dir)
        XCTAssertEqual(m.speakerName("s1"), "Anna")
        XCTAssertEqual(m.speakerName("s2"), "Speaker 2")
        XCTAssertEqual(m.speakerName("me"), "Me")
        XCTAssertEqual(m.people, "Me + 2 others (Zoom)")
        try MeetingManifest.rename(speaker: "s2", to: "  Bo  ", in: dir)
        m = try MeetingManifest.load(from: dir)
        XCTAssertEqual(m.speakerName("s2"), "Bo")
        try MeetingManifest.rename(speaker: "s1", to: "   ", in: dir)
        m = try MeetingManifest.load(from: dir)
        XCTAssertNil(m.speakers?[0].name)
        XCTAssertEqual(m.speakerName("s1"), "Speaker 1")
        XCTAssertEqual(m.speakers?.map(\.talkSec), [17, 14.2], "the rest of the manifest is kept")
    }
}
