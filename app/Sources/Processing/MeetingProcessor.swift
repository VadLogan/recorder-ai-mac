@preconcurrency import AVFoundation
import Foundation

/// Turns a meeting's `.<id>.partial` folder (037) into a ready package and renames it to `<id>`, as PackageWriter does
/// for a recording (006): key frames where the shared screen changed, one transcript with Me and Others, manifest last.
/// On failure the manifest says `failed` and the folder is still renamed.
enum MeetingProcessor {
    /// Transcript of each audio track of `media`, in track order: Me, then Others (037).
    typealias Transcribe = @Sendable (_ media: URL, _ settings: Manifest.Transcription) async throws -> [[TranscriptSegment]]

    /// `progress` gets 006's events as results exist (039's window); no `.matching` step or `.marks`.
    static func process(partial dir: URL, transcribe: Transcribe,
                        progress: @MainActor (PackageWriter.Event) -> Void = { _ in }) async throws -> URL {
        var manifest = try MeetingManifest.load(from: dir)
        let final = dir.deletingLastPathComponent().appendingPathComponent(manifest.id, isDirectory: true)
        do {
            let shared = manifest.capture.mode != .audioOnly
            let media = dir.appendingPathComponent(shared ? "video.mp4" : "audio.m4a")
            // First frame and scene changes only: no interval frames after the first, no clicks.
            await progress(.step(.frames))
            let frames = shared ? try await KeyFrames.extract(video: media, clicks: [], into: dir, interval: .infinity)
                                : KeyFrames.Output(frames: [], imageTokens: 0)
            await progress(.frames(frames.frames))
            await progress(.step(.transcript))
            let tracks = try await transcribe(media, manifest.transcription)
            let transcript = MeetingTranscript.merge(me: tracks.first ?? [], others: tracks.dropFirst().first ?? [])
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
    static func merge(me: [TranscriptSegment], others: [TranscriptSegment]) -> [TranscriptSegment] {
        let others = others.map { var s = $0; s.speaker = "others"; return s }
        let me = me.filter { !isEcho($0, of: others) }.map { var s = $0; s.speaker = "me"; return s }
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
