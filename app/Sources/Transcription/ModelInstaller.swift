@preconcurrency import AVFoundation
import FluidAudio
import WhisperKit

/// Downloads WhisperKit models into ~/Library/Application Support/Recorder/models/ and tracks progress.
@Observable @MainActor
final class ModelInstaller {
    nonisolated static let base = URL.applicationSupportDirectory.appending(path: "Recorder/models", directoryHint: .isDirectory)

    private(set) var installed: Set<String>
    private(set) var progress: [String: Double] = [:]
    private(set) var errors: [String: String] = [:]

    init() {
        installed = Set(ModelCatalog.all.map(\.id).filter(Self.isInstalled))
    }

    /// Where WhisperKit's downloader puts a variant under `base`.
    nonisolated static func folder(_ id: String) -> URL {
        base.appending(path: "models/argmaxinc/whisperkit-coreml/\(id)", directoryHint: .isDirectory)
    }

    /// Written only after a download completes, so an interrupted one isn't mistaken for installed.
    nonisolated private static func marker(_ id: String) -> URL { folder(id).appending(path: ".installed") }

    nonisolated static func isInstalled(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: marker(id).path)
    }

    /// Starts a download in the background (the Install buttons).
    func install(_ id: String) {
        guard !installed.contains(id), progress[id] == nil else { return }
        Task { _ = try? await ensure(id) }
    }

    /// Returns the model folder, downloading it first if needed.
    func ensure(_ id: String) async throws -> URL {
        if Self.isInstalled(id) { return Self.folder(id) }
        progress[id] = 0
        errors[id] = nil
        defer { progress[id] = nil }
        do {
            let folder = try await WhisperKit.download(variant: id, downloadBase: Self.base) { [weak self] p in
                let fraction = p.fractionCompleted
                Task { @MainActor in if self?.progress[id] != nil { self?.progress[id] = fraction } }
            }
            try Data().write(to: folder.appending(path: ".installed"))
            installed.insert(id)
            return folder
        } catch {
            errors[id] = error.localizedDescription
            throw error
        }
    }
}

extension ModelInstaller {
    /// FluidAudio's diarization models (044), next to Whisper's.
    nonisolated static let diarizerFolder = base.appending(path: "fluidaudio", directoryHint: .isDirectory)

    /// The diarization models, downloaded the first time; loaded from disk with no network afterwards.
    nonisolated static func diarizerModels() async throws -> OfflineDiarizerModels {
        try await OfflineDiarizerModels.load(from: diarizerFolder)
    }
}

/// Who speaks when on a meeting's Others track (044): FluidAudio's offline pipeline (pyannote segmentation, WeSpeaker, VBx).
enum Diarizer {
    static func turns(media: URL) async throws -> [SpeakerTurn] {
        let asset = AVURLAsset(url: media)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard tracks.count > 1 else { return [] }
        // ponytail: reads Others again after transcription (seconds an hour); hand the samples over if it shows.
        return try await turns(samples: try Transcriber.samples(of: tracks[1], in: asset))
    }

    /// `samples`: 16 kHz mono.
    static func turns(samples: [Float]) async throws -> [SpeakerTurn] {
        let manager = OfflineDiarizerManager()
        manager.initialize(models: try await ModelInstaller.diarizerModels())
        return try await manager.process(audio: samples).segments.map {
            SpeakerTurn(start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds), speaker: $0.speakerId)
        }
    }
}

enum Transcriber {
    /// Local transcription of a recording's audio track. Segments with no text are dropped.
    // ponytail: loads the model for every recording (a few seconds); keep it loaded if that shows up in the eval.
    static func transcribe(audio: URL, modelFolder: URL, language: String) async throws -> [TranscriptSegment] {
        // A recording with no microphone track has nothing to transcribe.
        guard try await !AVURLAsset(url: audio).loadTracks(withMediaType: .audio).isEmpty else { return [] }
        let whisper = try await WhisperKit(WhisperKitConfig(modelFolder: modelFolder.path, verbose: false, load: true, download: false))
        let results = try await whisper.transcribe(
            audioPath: audio.path,
            decodeOptions: DecodingOptions(language: language, skipSpecialTokens: true))
        return segments(results)
    }

    /// A meeting (038): each audio track of `media` on its own, in track order (Me, then Others). A silent track gives none.
    static func transcribeTracks(media: URL, modelFolder: URL, language: String) async throws -> [[TranscriptSegment]] {
        let whisper = try await WhisperKit(WhisperKitConfig(modelFolder: modelFolder.path, verbose: false, load: true, download: false))
        var tracks: [[TranscriptSegment]] = []
        let asset = AVURLAsset(url: media)
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let samples = try samples(of: track, in: asset)
            guard !isSilent(samples) else { tracks.append([]); continue }
            // Word times: a segment's own start can snap back over a long silence, and Me / Others are merged by start.
            let results = try await whisper.transcribe(audioArray: samples,
                                                       decodeOptions: DecodingOptions(language: language, skipSpecialTokens: true, wordTimestamps: true))
            tracks.append(segments(results, byWords: true).filter { !isNonSpeech($0.text) })
        }
        return tracks
    }

    // ponytail: below about -80 dB is digital silence (nobody on that side); a hiss above it goes to WhisperKit's no-speech check.
    static func isSilent(_ samples: [Float]) -> Bool { !samples.contains { abs($0) > 0.0001 } }

    /// The track as WhisperKit wants it: 16 kHz mono floats from the file's start, gaps filled with silence.
    // ponytail: the whole track in memory, ~230 MB an hour; stream it in chunks if long meetings run short of memory.
    static func samples(of track: AVAssetTrack, in asset: AVAsset) throws -> [Float] {
        let rate = Double(WhisperKit.sampleRate)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            let at = Int((buffer.presentationTimeStamp.seconds * rate).rounded())
            if at > samples.count { samples += repeatElement(0, count: at - samples.count) }
            try buffer.withAudioBufferList { list, _ in
                for b in list { samples += b.mData.map { Array(UnsafeBufferPointer(start: $0.assumingMemoryBound(to: Float.self), count: Int(b.mDataByteSize) / 4)) } ?? [] }
            }
        }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        return samples
    }

    /// `byWords`: start and end from the first and last word when WhisperKit gave word times.
    private static func segments(_ results: [TranscriptionResult], byWords: Bool = false) -> [TranscriptSegment] {
        results.flatMap(\.segments).compactMap { s in
            let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let start = byWords ? s.words?.first?.start ?? s.start : s.start, end = byWords ? s.words?.last?.end ?? s.end : s.end
            var segment = TranscriptSegment(start: round(start), end: round(end), text: text)
            // 044 splits an Others line where the voice changes.
            if byWords { segment.words = s.words?.map { .init(start: round($0.start), end: round($0.end), text: $0.word) } }
            return segment
        }
    }

    private static func round(_ t: Float) -> Double { (Double(t) * 100).rounded() / 100 }

    /// Whisper's notes on a track with no talk, "[BLANK_AUDIO]", "(music)": not words anyone said.
    static func isNonSpeech(_ text: String) -> Bool {
        text.allSatisfy { !$0.isLetter } || (text.first == "[" && text.last == "]") || (text.first == "(" && text.last == ")")
    }
}
