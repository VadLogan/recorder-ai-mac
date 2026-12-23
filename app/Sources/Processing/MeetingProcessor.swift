@preconcurrency import AVFoundation
import Foundation
import os

/// Turns a meeting's `.<id>.partial` folder (037) into a ready package and renames it to `<id>`, as PackageWriter does
/// for a recording (006): key frames where the shared screen changed, one transcript with Me and Others, manifest last.
/// On failure the manifest says `failed` and the folder is still renamed.
enum MeetingProcessor {
    /// Transcript of each audio track of `media`, in track order: Me, then Others (037).
    typealias Transcribe = @Sendable (_ media: URL, _ settings: Manifest.Transcription) async throws -> [[TranscriptSegment]]
    /// Who speaks when on the Others track of `media` (044).
    typealias Diarize = @Sendable (_ media: URL) async throws -> [SpeakerTurn]

    /// `progress` gets 006's events as results exist (039's window); no `.matching` step or `.marks`.
    /// `diarize` nil: Others isn't split by voice (no `speakers`).
    static func process(partial dir: URL, transcribe: Transcribe, diarize: Diarize? = nil,
                        progress: @MainActor (PackageWriter.Event) -> Void = { _ in }) async throws -> URL {
        var manifest = try MeetingManifest.load(from: dir)
        let final = dir.deletingLastPathComponent().appendingPathComponent(manifest.id, isDirectory: true)
        do {
            let shared = manifest.capture.mode != .audioOnly
            let media = dir.appendingPathComponent(shared ? "video.mp4" : "audio.m4a")
            // First frame and scene changes only: no interval frames after the first, no clicks.
            await progress(.step(.frames))
            var frames = KeyFrames.Output(frames: [], imageTokens: 0)
            if shared, let size = manifest.capture.frameSize { // always there when something was shared
                frames = try await KeyFrames.extract(video: media, clicks: [], size: size, into: dir, interval: .infinity)
            }
            await progress(.frames(frames.frames))
            await progress(.step(.transcript))
            let tracks = try await transcribe(media, manifest.transcription)
            var others = tracks.dropFirst().first ?? []
            manifest.speakers = nil
            if let diarize {
                await progress(.step(.speakers))
                (others, manifest.speakers) = await MeetingSpeakers.split(others, media: media, diarize: diarize)
            }
            let transcript = MeetingTranscript.merge(me: tracks.first ?? [], others: others)
            await progress(.transcript(transcript))
            await progress(.step(.package))

            if shared { try PackageWriter.writeJSON(frames.frames, dir, "frames") }
            try PackageWriter.writeJSON(transcript, dir, "transcript")
            let duration = try await AVURLAsset(url: media).load(.duration).seconds
            let chars = transcript.reduce(0) { $0 + $1.text.count }
            manifest.title = PackageWriter.title(transcript.first?.text ?? "",
                                                 fallback: "Meeting, \(manifest.createdAt.formatted(date: .abbreviated, time: .shortened))")
            manifest.durationSec = (duration * 10).rounded() / 10
            manifest.counts = .init(frames: frames.frames.count, clicks: 0,
                                    words: transcript.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count })
            manifest.tokenEstimate = Int((frames.imageTokens + Double(chars) / 4).rounded())
            manifest.status = .ready
            try PackageWriter.writeJSON(manifest, dir, "manifest")  // last, then the rename
            try FileManager.default.moveItem(at: dir, to: final)
            return final
        } catch {
            manifest.status = .failed
            try? PackageWriter.writeJSON(manifest, dir, "manifest")
            try? FileManager.default.moveItem(at: dir, to: final)
            throw error
        }
    }
}

/// Me and Others in one transcript (038).
enum MeetingTranscript {
    /// Labels both lists, drops Me segments that are the Others track heard through the speakers, sorts by start (ties: Me first).
    /// Others lines that already have a speaker (044) keep it. Word times are dropped.
    static func merge(me: [TranscriptSegment], others: [TranscriptSegment]) -> [TranscriptSegment] {
        let others = others.map { var s = $0; s.speaker = s.speaker ?? "others"; s.words = nil; return s }
        let me = me.filter { !isEcho($0, of: others) }.map { var s = $0; s.speaker = "me"; s.words = nil; return s }
        // Stable: Me comes first in the input, so it stays first on equal starts.
        return (me + others).enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }

    /// A microphone segment is echo when the Others segments it overlaps cover at least half its length
    /// and at least 80% of its words are in their text.
    static func isEcho(_ mine: TranscriptSegment, of others: [TranscriptSegment]) -> Bool {
        let length = mine.end - mine.start
        let overlapping = others.filter { min($0.end, mine.end) > max($0.start, mine.start) }
        let covered = overlapping.reduce(0) { $0 + min($1.end, mine.end) - max($1.start, mine.start) }
        guard length > 0, covered >= length / 2 else { return false }
        return wordOverlap(mine.text, overlapping.map(\.text).joined(separator: " ")) >= 0.8
    }

    /// Share of `text`'s words (lowercased, punctuation removed) found in `other`, each word of `other` used once.
    static func wordOverlap(_ text: String, _ other: String) -> Double {
        let mine = words(text)
        guard !mine.isEmpty else { return 0 }
        var bag = Dictionary(words(other).map { ($0, 1) }, uniquingKeysWith: +)
        let found = mine.filter { w in
            guard let n = bag[w], n > 0 else { return false }
            bag[w] = n - 1
            return true
        }
        return Double(found.count) / Double(mine.count)
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }
}

/// One stretch of one voice from the diarizer; `speaker` is its own label.
struct SpeakerTurn: Equatable, Sendable {
    var start, end: Double
    var speaker: String
}

/// 044: Others split by voice.
enum MeetingSpeakers {
    private static let log = Logger(subsystem: "io.github.vadlogan.recorder", category: "speakers")

    /// Others lines with speakers, and the speakers for the manifest. Silence on Others: none and no diarizing.
    /// A failing diarizer, or one that hears nobody under Whisper's words, leaves plain Others lines and nil.
    static func split(_ others: [TranscriptSegment], media: URL, diarize: MeetingProcessor.Diarize) async -> ([TranscriptSegment], [MeetingManifest.Speaker]?) {
        guard !others.isEmpty else { return ([], []) }
        do {
            let started = Date()
            let turns = try await diarize(media)
            log.info("Diarized \(turns.count) turns in \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) s")
            guard !turns.isEmpty else {
                log.error("Diarization heard no voice under \(others.count) Others lines; keeping Others")
                return (others, nil)
            }
            let result = assign(others, turns: turns)
            return (result.lines, result.speakers)
        } catch {
            log.error("Diarization failed, keeping Others: \(error, privacy: .public)")
            return (others, nil)
        }
    }

    /// A run of words shorter than this is the diarizer's boundary wobble, not a new speaker: it joins its neighbour.
    // ponytail: fixed 1 s, about the diarizer's own minimum segment; tune it if real calls split or merge wrongly.
    static let minRun = 1.0

    /// Each line goes to the voice with most overlap; a line with word times is split where the voice changes.
    /// Voices are numbered s1, s2, … by their first line; a voice without a line of its own is left out.
    static func assign(_ others: [TranscriptSegment], turns: [SpeakerTurn]) -> (lines: [TranscriptSegment], speakers: [MeetingManifest.Speaker]) {
        guard !turns.isEmpty else { return (others, []) }
        let labelled = others.flatMap { line -> [(TranscriptSegment, String)] in
            guard let words = line.words, !words.isEmpty else { return [(line, voice(line.start, line.end, turns))] }
            let runs = smooth(words.reduce(into: [(words: [TranscriptSegment.Word], voice: String)]()) { runs, w in
                let v = voice(w.start, w.end, turns)
                if runs.last?.voice == v { runs[runs.count - 1].words.append(w) } else { runs.append(([w], v)) }
            })
            guard runs.count > 1 else { return [(line, runs[0].voice)] }
            return runs.map { run in
                (TranscriptSegment(start: run.words[0].start, end: run.words[run.words.count - 1].end,
                                   text: run.words.map(\.text).joined().trimmingCharacters(in: .whitespaces)), run.voice)
            }
        }
        var ids: [String: String] = [:]
        for (_, v) in labelled.sorted(by: { $0.0.start < $1.0.start }) where ids[v] == nil { ids[v] = "s\(ids.count + 1)" }
        let lines = labelled.map { line, v in var l = line; l.speaker = ids[v]; return l }
        let speakers = ids.sorted { Int($0.value.dropFirst())! < Int($1.value.dropFirst())! }.map { v, id in
            MeetingManifest.Speaker(id: id, talkSec: (turns.filter { $0.speaker == v }.reduce(0) { $0 + $1.end - $1.start } * 10).rounded() / 10)
        }
        return (lines, speakers)
    }

    /// The voice talking most between `start` and `end`; with none, the nearest.
    static func voice(_ start: Double, _ end: Double, _ turns: [SpeakerTurn]) -> String {
        var talk: [String: Double] = [:]
        for t in turns { talk[t.speaker, default: 0] += max(0, min(t.end, end) - max(t.start, start)) }
        if let (v, d) = talk.max(by: { $0.value < $1.value }), d > 0 { return v }
        return turns.min { distance($0, start, end) < distance($1, start, end) }!.speaker
    }

    private static func distance(_ t: SpeakerTurn, _ start: Double, _ end: Double) -> Double { max(t.start - end, start - t.end, 0) }

    /// Runs shorter than `minRun` join the run before (the first joins the next), then equal neighbours merge.
    private static func smooth(_ runs: [(words: [TranscriptSegment.Word], voice: String)]) -> [(words: [TranscriptSegment.Word], voice: String)] {
        var out: [(words: [TranscriptSegment.Word], voice: String)] = []
        for run in runs {
            let length = run.words[run.words.count - 1].end - run.words[0].start
            if let last = out.last, last.voice == run.voice || length < minRun {
                out[out.count - 1].words += run.words
            } else {
                out.append(run)
            }
        }
        if out.count > 1, out[0].words[out[0].words.count - 1].end - out[0].words[0].start < minRun {
            out[1].words = out[0].words + out[1].words
            out.removeFirst()
        }
        return out
    }
}
