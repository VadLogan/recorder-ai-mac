import Foundation

/// State of one post-Stop run: the partial folder, the results as they arrive, then the final folder.
@Observable @MainActor
final class ProcessingJob {
    let partialURL: URL
    /// RecordingSession's manifest (date, length, clicks) until the package is ready, then the final one.
    private(set) var manifest: Manifest?
    private(set) var clicks: [Click] = []
    private(set) var step: PackageWriter.Step?
    private(set) var frames: [KeyFrame]?
    private(set) var transcript: [TranscriptSegment]?
    /// Marks made while recording (033), matched to words after transcription.
    let marks: [RecordingMarks.Mark]
    /// How many marks were kept, once matched.
    private(set) var keptMarks: Int?
    /// The final `<id>` folder, set once processing has finished (or failed: the folder is renamed either way).
    private(set) var url: URL?
    private(set) var error: String?

    init(partial: URL, marks: [RecordingMarks.Mark] = []) {
        partialURL = partial
        self.marks = marks
        manifest = try? Manifest.load(from: partial)
        clicks = (try? JSONDecoder().decode([Click].self, from: Data(contentsOf: partial.appendingPathComponent("clicks.json")))) ?? []
    }

    var isReady: Bool { url != nil && error == nil }
    var isFinished: Bool { url != nil }
    /// Where the files are now; key-frame images resolve against this.
    var folder: URL { url ?? partialURL }

    func apply(_ event: PackageWriter.Event) {
        switch event {
        case .step(let s): step = s
        case .frames(let f): frames = f
        case .transcript(let t): transcript = t
        case .marks(let n): keptMarks = n
        }
    }

    func run(transcribe: PackageWriter.Transcribe) async {
        do {
            let final = try await PackageWriter.process(partial: partialURL, marks: marks, transcribe: transcribe) { [weak self] in self?.apply($0) }
            manifest = (try? Manifest.load(from: final)) ?? manifest
            url = final
        } catch {
            self.error = error.localizedDescription
            url = manifest.map { partialURL.deletingLastPathComponent().appendingPathComponent($0.id, isDirectory: true) }
                ?? partialURL.deletingLastPathComponent()
        }
    }
}
