import Foundation

/// State of one post-Stop run: the partial folder, the results as they arrive, then the final folder.
@Observable @MainActor
final class ProcessingJob {
    let partialURL: URL
    /// RecordingSession's manifest (date, length, clicks) until the package is ready, then the final one. Nil for a meeting.
    private(set) var manifest: Manifest?
    /// A meeting's manifest (039), as `manifest` is a recording's.
    private(set) var meeting: MeetingManifest?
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
    /// B-040: from Stop until the capture is finalized and the raw manifest written (`finished()`), so the window
    /// can show at once.
    private(set) var isFinishing: Bool
    /// A meeting, known at Stop before its manifest exists.
    private let meetingKind: Bool

    init(partial: URL, marks: [RecordingMarks.Mark] = [], finishing: Bool = false, meeting: Bool = false) {
        partialURL = partial
        self.marks = marks
        isFinishing = finishing
        meetingKind = meeting
        load()
    }

    /// 046: a finished package from the library, shown in the main window's detail as a done job.
    init(package dir: URL) {
        partialURL = dir
        marks = []
        isFinishing = false
        meetingKind = false
        load()
        frames = try? JSONDecoder().decode([KeyFrame].self, from: Data(contentsOf: dir.appendingPathComponent("frames.json")))
        transcript = try? JSONDecoder().decode([TranscriptSegment].self, from: Data(contentsOf: dir.appendingPathComponent("transcript.json")))
        keptMarks = manifest?.counts.marks
        url = dir
        if (manifest?.status ?? meeting?.status) == .failed {
            error = "Processing failed, so this \(isMeeting ? "meeting" : "recording") has no key frames or transcript. Delete it and record again."
        }
    }

    /// The item's id in the main window's list: the manifest's id, or read from the folder's name (`.<id>.partial`)
    /// while the capture is still being finalized.
    var itemID: String {
        id ?? String(partialURL.lastPathComponent.drop(while: { $0 == "." }).prefix { $0 != "." })
    }

    private func load() {
        manifest = try? Manifest.load(from: partialURL)
        meeting = try? MeetingManifest.load(from: partialURL)
        clicks = (try? JSONDecoder().decode([Click].self, from: Data(contentsOf: partialURL.appendingPathComponent("clicks.json")))) ?? []
    }

    /// B-040: the capture is finalized; reads the raw manifest and clicks.
    func finished() {
        load()
        isFinishing = false
    }

    /// B-040: finalizing failed; shown on the first step, which stays the current one. A meeting's folder is gone (saved whole or not at all, 037).
    func finishFailed(_ title: String, _ error: Error) {
        self.error = "\(title): \(error.localizedDescription)"
        url = FileManager.default.fileExists(atPath: partialURL.path) ? partialURL : nil
    }

    var isReady: Bool { url != nil && error == nil }
    var isFinished: Bool { url != nil }
    /// Where the files are now; key-frame images resolve against this.
    var folder: URL { url ?? partialURL }

    /// Made from this very package. The status aside: Make Secure changes it for as long as it runs (047).
    func isPackage(_ recording: Manifest?, _ meeting: MeetingManifest?) -> Bool {
        guard isReady else { return false }
        var mine = manifest, myMeeting = self.meeting
        if let recording { mine?.status = recording.status }
        if let meeting { myMeeting?.status = meeting.status }
        return (recording != nil || meeting != nil) && mine == recording && myMeeting == meeting
    }

    var isMeeting: Bool { meeting != nil || meetingKind }
    /// A meeting with nothing shared: `audio.m4a`, no frames.
    var isAudioOnly: Bool { meeting?.capture.mode == .audioOnly }
    var id: String? { manifest?.id ?? meeting?.id }
    var createdAt: Date? { manifest?.createdAt ?? meeting?.createdAt }
    var durationSec: Double { manifest?.durationSec ?? meeting?.durationSec ?? 0 }
    /// Width / height of the picture; nil for Audio only.
    var aspect: CGFloat? {
        guard let size = manifest?.capture.frameSize ?? meeting?.capture.frameSize else { return nil }
        return CGFloat(size.width) / CGFloat(max(size.height, 1))
    }
    /// What the player plays.
    var media: URL { folder.appendingPathComponent(isAudioOnly ? "audio.m4a" : "video.mp4") }

    /// 044: renames a speaker of the ready meeting and shows the new name at once.
    func renameSpeaker(_ id: String, to name: String) throws {
        guard let url, isReady else { return }
        try MeetingManifest.rename(speaker: id, to: name, in: url)
        meeting = try MeetingManifest.load(from: url)
    }

    func apply(_ event: PackageWriter.Event) {
        switch event {
        case .step(let s): step = s
        case .frames(let f): frames = f
        case .transcript(let t): transcript = t
        case .marks(let n): keptMarks = n
        }
    }

    func run(transcribe: PackageWriter.Transcribe) async {
        await finish {
            try await PackageWriter.process(partial: partialURL, marks: marks, transcribe: transcribe) { [weak self] in self?.apply($0) }
        }
    }

    /// A meeting's run (038's processing).
    func run(meeting transcribe: @escaping MeetingProcessor.Transcribe, diarize: MeetingProcessor.Diarize? = nil) async {
        await finish {
            try await MeetingProcessor.process(partial: partialURL, transcribe: transcribe, diarize: diarize) { [weak self] in self?.apply($0) }
        }
    }

    private func finish(_ process: () async throws -> URL) async {
        do {
            let final = try await process()
            manifest = (try? Manifest.load(from: final)) ?? manifest
            meeting = (try? MeetingManifest.load(from: final)) ?? meeting
            url = final
        } catch {
            self.error = error.localizedDescription
            url = id.map { partialURL.deletingLastPathComponent().appendingPathComponent($0, isDirectory: true) }
                ?? partialURL.deletingLastPathComponent()
        }
    }
}
