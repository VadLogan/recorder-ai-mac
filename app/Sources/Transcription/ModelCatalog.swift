import Foundation

struct TranscriptionModel: Identifiable, Equatable {
    let id: String          // WhisperKit model name
    let name: String
    let size: String
    let languages: String
    let englishOnly: Bool
}

enum ModelCatalog {
    static let baseEn = "openai_whisper-base.en"
    static let small = "openai_whisper-small"
    static let largeTurbo = "openai_whisper-large-v3-v20240930_turbo"

    static let all = [
        TranscriptionModel(id: baseEn, name: "Whisper base.en", size: "142 MB",
                           languages: "English only. Fast, good for clear English speech.", englishOnly: true),
        TranscriptionModel(id: small, name: "Whisper small", size: "466 MB",
                           languages: "English, Spanish, German, French and about 95 more. Good balance of speed and accuracy.", englishOnly: false),
        TranscriptionModel(id: largeTurbo, name: "Whisper large-v3 turbo", size: "1.6 GB",
                           languages: "Best for non-English speech, including Ukrainian and Polish, and for mixed languages. Slower.", englishOnly: false),
    ]

    /// ISO 639-1 code and display name.
    static let languages: [(code: String, name: String)] = [
        ("en", "English"), ("uk", "Ukrainian"), ("pl", "Polish"),
        ("de", "German"), ("es", "Spanish"), ("fr", "French"),
    ]

    static func recommended(forLanguage code: String) -> String {
        code == "en" ? baseEn : largeTurbo
    }

    static func supports(_ modelID: String, language code: String) -> Bool {
        guard let model = all.first(where: { $0.id == modelID }) else { return false }
        return !model.englishOnly || code == "en"
    }
}

/// Shared UserDefaults keys, so onboarding, Settings and (later) transcription agree.
enum Prefs {
    static let onboardingDone = "onboardingDone"
    static let language = "transcriptionLanguage"
    static let model = "transcriptionModel"
    static let notifyAgentConnect = "notifyAgentConnect"
    static let notifyAgentRead = "notifyAgentRead"
    static let afterFramesOpen = "afterRecording.framesOpen"
    static let afterTranscriptOpen = "afterRecording.transcriptOpen"
    /// Settings › Appearance: "system", "light" or "dark" (046).
    static let appearance = "appearance"
    /// Settings › Privacy, as `PrivacySettings` writes it (047).
    static let privacy = "privacy"

    /// Unset reads as `true`: the agent notifications are on by default.
    static func bool(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
}
