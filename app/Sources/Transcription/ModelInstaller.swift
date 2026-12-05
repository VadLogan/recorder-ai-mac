@preconcurrency import AVFoundation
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
        return results.flatMap(\.segments).compactMap { s in
            let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return TranscriptSegment(start: (Double(s.start) * 100).rounded() / 100, end: (Double(s.end) * 100).rounded() / 100, text: text)
        }
    }
}
