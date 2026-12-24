@preconcurrency import AVFoundation
import Foundation

/// Turns a `.<id>.partial` folder from RecordingSession into a finished package and renames it to `<id>`,
/// so readers never see a half-written one. On failure the manifest says `failed` and the folder is still renamed,
/// so the user can find and delete it.
enum PackageWriter {
    /// `speakers` is a meeting's only (044), `matching` a recording's.
    enum Step: Int, CaseIterable { case frames, transcript, matching, speakers, package }

    /// Progress and results as soon as each exists, so the window can show them before the package is written.
    enum Event: Equatable, Sendable {
        case step(Step)
        case frames([KeyFrame])
        case transcript([TranscriptSegment])
        /// Marks kept after matching words (033).
        case marks(Int)
    }

    typealias Transcribe = @Sendable (_ video: URL, _ settings: Manifest.Transcription) async throws -> [TranscriptSegment]

    static func process(partial dir: URL, marks: [RecordingMarks.Mark] = [], transcribe: Transcribe,
                        progress: @MainActor (Event) -> Void = { _ in }) async throws -> URL {
        var manifest = try Manifest.load(from: dir)
        let final = dir.deletingLastPathComponent().appendingPathComponent(manifest.id, isDirectory: true)
        do {
            let clicks: [Click] = try readJSON(dir, "clicks")
            let video = dir.appendingPathComponent("video.mp4")

            await progress(.step(.frames))
            let frames = try await KeyFrames.extract(video: video, clicks: clicks, size: manifest.capture.frameSize, into: dir)
            await progress(.frames(frames.frames))

            await progress(.step(.transcript))
            let transcript = try await transcribe(video, manifest.transcription)
            await progress(.transcript(transcript))

            await progress(.step(.matching))
            let kept = try await writeMarks(MarkWords.match(marks, transcript), video: video, into: dir,
                                          size: CGSize(width: manifest.capture.rect.width, height: manifest.capture.rect.height),
                                          frameSize: manifest.capture.frameSize)
            await progress(.marks(kept.count))

            await progress(.step(.package))
            try writeJSON(frames.frames, dir, "frames")
            try writeJSON(transcript, dir, "transcript")
            let duration = try await AVURLAsset(url: video).load(.duration).seconds
            let chars = transcript.reduce(0) { $0 + $1.text.count }
            manifest.title = title(from: transcript, createdAt: manifest.createdAt)
            manifest.durationSec = (duration * 10).rounded() / 10
            manifest.counts = .init(frames: frames.frames.count, clicks: clicks.count,
                                    words: transcript.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count },
                                    marks: kept.isEmpty ? nil : kept.count)
            let stillTokens = Double(kept.count * manifest.capture.frameSize.width * manifest.capture.frameSize.height) / 750
            manifest.tokenEstimate = Int((frames.imageTokens + stillTokens + Double(chars) / 4).rounded())
            manifest.status = .ready
            try writeJSON(manifest, dir, "manifest")  // last, then the rename
            try FileManager.default.moveItem(at: dir, to: final)
            return final
        } catch {
            manifest.status = .failed
            try? writeJSON(manifest, dir, "manifest")
            try? FileManager.default.moveItem(at: dir, to: final)
            throw error
        }
    }

    /// `marks.json`, `stills/<n>.jpg` and `strokes/<n>.json` (032) for the kept marks; nothing when none is kept.
    /// A click's still is the last frame before the click (what was clicked, not its result); a drawing's, the frame at its end.
    /// Each still has its mark drawn in (B-037); `size` is the capture area in points, which marks count in;
    /// `frameSize` the stills' pixels, like the key frames' (the video is larger, 047).
    static func writeMarks(_ kept: [(mark: RecordingMarks.Mark, entry: RecordingMark)], video: URL, into dir: URL,
                           size: CGSize, frameSize: Manifest.Capture.Size) async throws -> [RecordingMark] {
        guard !kept.isEmpty else { return [] }
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("stills"), withIntermediateDirectories: true)
        let asset = AVURLAsset(url: video)
        let duration = try await asset.load(.duration).seconds
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = .zero
        for ((mark, entry), still) in zip(kept, stillMarks(kept, size: size)) {
            let t = stillTime(entry, duration: duration)
            let image = try KeyFrames.scaled(await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image, to: frameSize)
            let drawn = StillMarker.draw(still, on: image)
            try KeyFrames.writeJPEG(drawn, to: dir.appendingPathComponent(entry.still))
            if let path = entry.path {
                try fm.createDirectory(at: dir.appendingPathComponent("strokes"), withIntermediateDirectories: true)
                try writeJSON([mark.stroke.map { RecordingMark.Point(x: $0.x, y: $0.y) }], dir, String(path.dropLast(5)))
            }
        }
        let entries = kept.map(\.entry)
        try writeJSON(entries, dir, "marks")
        return entries
    }

    /// The video time a mark's still is taken at.
    // ponytail: mark times count from Record, the video from its first frame a moment later; 0.1 s back covers that gap.
    static func stillTime(_ entry: RecordingMark, duration: Double) -> Double {
        min(max(0, entry.type == .click ? entry.t - 0.1 : entry.t), max(0, duration - 0.05))
    }

    /// Each kept mark as drawn on its still: its own point or stroke, plus the strokes of every earlier kept drawing mark
    /// (B-043), so the last still shows the whole drawing, each where its content was when this mark was made and left out while
    /// that was scrolled out of sight (B-066). Only kept marks count, so every stroke is in some strokes/<n>.json.
    static func stillMarks(_ kept: [(mark: RecordingMarks.Mark, entry: RecordingMark)], size: CGSize) -> [StillMark] {
        var earlier: [RecordingMarks.Mark] = []
        return kept.map { mark, entry in
            let own = mark.stroke.isEmpty ? [] : [mark.stroke]
            defer { if !mark.stroke.isEmpty { earlier.append(mark) } }
            let before = earlier.compactMap { e in (mark.earlier == nil ? .zero : mark.earlier?[e.id]).map { e.shifted(by: $0).stroke } }
            return StillMark(n: entry.n, kind: entry.type, point: mark.point, strokes: own, earlier: before, size: size)
        }
    }

    /// First transcript phrase, cut to 60 characters at a word boundary.
    static func title(from transcript: [TranscriptSegment], createdAt: Date) -> String {
        title(transcript.first?.text ?? "", fallback: "Recording, \(createdAt.formatted(date: .abbreviated, time: .shortened))")
    }

    /// `text` cut to 60 characters at a word boundary, capitalised; `fallback` when nothing is left.
    static func title(_ text: String, fallback: String) -> String {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var title = text
        if title.count > 60 {
            let cut = String(title.prefix(60))
            title = cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? cut
        }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:!?…-—"))
        return title.isEmpty ? fallback : title.prefix(1).uppercased() + title.dropFirst()
    }

    private static func readJSON<T: Decodable>(_ dir: URL, _ name: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(contentsOf: dir.appendingPathComponent("\(name).json")))
    }

    static func writeJSON<T: Encodable>(_ value: T, _ dir: URL, _ name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(value).write(to: dir.appendingPathComponent("\(name).json"), options: .atomic)
    }
}
