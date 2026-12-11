@preconcurrency import AVFoundation
import Foundation

/// Turns a `.<id>.partial` folder from RecordingSession into a finished package and renames it to `<id>`,
/// so readers never see a half-written one. On failure the manifest says `failed` and the folder is still renamed,
/// so the user can find and delete it.
enum PackageWriter {
    enum Step: Int, CaseIterable { case frames, transcript, package }

    /// Progress and results as soon as each exists, so the window can show them before the package is written.
    enum Event: Equatable, Sendable {
        case step(Step)
        case frames([KeyFrame])
        case transcript([TranscriptSegment])
    }

    typealias Transcribe = @Sendable (_ video: URL, _ settings: Manifest.Transcription) async throws -> [TranscriptSegment]

    static func process(partial dir: URL, transcribe: Transcribe,
                        progress: @MainActor (Event) -> Void = { _ in }) async throws -> URL {
        var manifest = try Manifest.load(from: dir)
        let final = dir.deletingLastPathComponent().appendingPathComponent(manifest.id, isDirectory: true)
        do {
            let clicks: [Click] = try readJSON(dir, "clicks")
            let video = dir.appendingPathComponent("video.mp4")

            await progress(.step(.frames))
            let frames = try await KeyFrames.extract(video: video, clicks: clicks, into: dir)
            await progress(.frames(frames.frames))

            await progress(.step(.transcript))
            let transcript = try await transcribe(video, manifest.transcription)
            await progress(.transcript(transcript))

            await progress(.step(.package))
            try writeJSON(frames.frames, dir, "frames")
            try writeJSON(transcript, dir, "transcript")
            let duration = try await AVURLAsset(url: video).load(.duration).seconds
            let chars = transcript.reduce(0) { $0 + $1.text.count }
            manifest.title = title(from: transcript, createdAt: manifest.createdAt)
            manifest.durationSec = (duration * 10).rounded() / 10
            manifest.counts = .init(frames: frames.frames.count, clicks: clicks.count,
                                    words: transcript.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count })
            manifest.tokenEstimate = Int((frames.imageTokens + Double(chars) / 4).rounded())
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
