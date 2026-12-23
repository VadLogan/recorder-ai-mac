import Foundation

/// Package format v1. Written by hand against schema/package-v1.schema.json.
/// Unknown JSON fields are ignored by Codable, so newer minor additions don't break reading.
struct Manifest: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    enum Status: String, Codable, Sendable { case processing, ready, failed }

    struct Capture: Codable, Equatable, Sendable {
        enum Mode: String, Codable, Sendable { case screen, window, area }
        struct Rect: Codable, Equatable, Sendable { var x, y, width, height: Double }
        struct Size: Codable, Equatable, Sendable { var width, height: Int }
        var mode: Mode
        var rect: Rect
        var displayScale: Double
        var frameSize: Size
    }

    struct Transcription: Codable, Equatable, Sendable { var model, language: String }
    struct Counts: Codable, Equatable, Sendable {
        var frames, clicks, words: Int
        /// Marks in marks.json; nil or 0 when there are none.
        var marks: Int?
    }

    var schemaVersion: Int
    var id: String
    var title: String
    var createdAt: Date
    var durationSec: Double
    var status: Status
    var capture: Capture
    var transcription: Transcription
    var counts: Counts
    var tokenEstimate: Int
    var redactions: [Redaction]?
}

/// 047: how many different values of one type Make Secure hid. In a manifest, nil means never checked and [] checked, nothing
/// hidden. `type` is a string, so a rename keeps a type this app doesn't know.
struct Redaction: Codable, Equatable, Sendable {
    var type: String
    var count: Int
}

/// Manifest of a meeting (036): a recording's manifest plus `audio`. `capture.mode` `none` (Audio only) has no `rect`
/// or `frameSize`, and `counts.frames` is 0. Has no clicks, cursor or marks.
struct MeetingManifest: Codable, Equatable, Sendable {
    struct Capture: Codable, Equatable, Sendable {
        enum Mode: String, Codable, Sendable { case audioOnly = "none", screen, window, area }
        var mode: Mode
        var rect: Manifest.Capture.Rect?
        var displayScale: Double
        var frameSize: Manifest.Capture.Size?
    }

    /// Microphone is Me, system audio is Others.
    struct Audio: Codable, Equatable, Sendable {
        struct App: Codable, Equatable, Sendable { var name, bundleId: String }
        var microphone, system: Bool
        /// The one app whose sound is Others; nil means every app's sound.
        var systemApp: App?
    }

    var schemaVersion: Int
    var kind = PackageKind.meeting
    var id: String
    var title: String
    var createdAt: Date
    var durationSec: Double
    var status: Manifest.Status
    var capture: Capture
    var transcription: Manifest.Transcription
    var audio: Audio
    /// 044: the other voices in order of first speaking; nil when Others isn't split by voice (before 044, or diarization failed).
    var speakers: [Speaker]?
    var counts: Manifest.Counts
    var tokenEstimate: Int
    var redactions: [Redaction]?

    /// One other voice: `id` is the transcript's `speaker` ("s1", …); `name` nil means `Speaker <n>`.
    struct Speaker: Codable, Equatable, Sendable {
        var id: String
        var name: String?
        var talkSec: Double
    }

    /// Throws `.notA(.meeting)` for a recording or a guide.
    static func load(from dir: URL) throws -> MeetingManifest { try loadManifest(dir, kind: .meeting) }
}

struct TranscriptSegment: Codable, Equatable, Sendable {
    var start, end: Double
    var text: String
    /// Meetings: `"me"` (microphone), `"others"` (system audio not split by voice) or a speaker id (044); any string.
    var speaker: String? = nil
    /// Word times of a meeting line while it is processed (044 splits lines by them); never written.
    var words: [Word]? = nil

    struct Word: Equatable, Sendable { var start, end: Double; var text: String }
    private enum CodingKeys: String, CodingKey { case start, end, text, speaker }
}

struct Click: Codable, Equatable, Sendable {
    enum Button: String, Codable, Sendable { case left, right, other }
    var t, x, y: Double
    var button: Button
}

struct CursorSample: Codable, Equatable, Sendable { var t, x, y: Double }

struct KeyFrame: Codable, Equatable, Sendable {
    enum Reason: String, Codable, Sendable { case interval, click, scene }
    var file: String
    var t: Double
    var reason: Reason
}

/// One entry of a recording's `marks.json` (031). Written once when the recording is ready; after that only `fix` changes.
/// Coordinates are points from the capture area's top-left, as in `clicks.json`.
struct RecordingMark: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case click, drawing }
    struct Point: Codable, Equatable, Sendable { var x, y: Double }
    struct Bounds: Codable, Equatable, Sendable { var x, y, width, height: Double }
    struct Element: Codable, Equatable, Sendable { var role: String; var label: String? }
    var n: Int
    var type: Kind
    var t: Double
    var point: Point?
    var bounds: Bounds?
    var path: String?
    var element: Element?
    var still: String
    var said: String
    var typed: String?
    var fix: String

    /// `marks.json`; empty when the recording has none.
    static func load(from dir: URL) throws -> [RecordingMark] {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent("marks.json").path) ? try readJSON(dir, "marks") : []
    }
}

struct RecordingPackage: Equatable, Sendable {
    var manifest: Manifest
    var transcript: [TranscriptSegment]
    var clicks: [Click]
    var cursor: [CursorSample]
    var frames: [KeyFrame]
    /// Empty when the recording has no `marks.json`.
    var marks: [RecordingMark] = []
    var progress = MarkProgress(marks: [:])

    enum LoadError: Error, Equatable { case newerSchema(Int), notA(PackageKind) }

    static func load(from dir: URL) throws -> RecordingPackage {
        try RecordingPackage(manifest: Manifest.load(from: dir), transcript: readJSON(dir, "transcript"),
                                    clicks: readJSON(dir, "clicks"), cursor: readJSON(dir, "cursor"), frames: readJSON(dir, "frames"),
                                    marks: RecordingMark.load(from: dir), progress: MarkProgress.load(from: dir))
    }
}

/// `manifest.kind`. Missing means recording. The app no longer writes guides (031); `guide` stays so old guide
/// packages on disk are recognised and skipped, never parsed as recordings.
enum PackageKind: String, Codable, Sendable { case recording, guide, meeting }

private struct ManifestHeader: Decodable { var schemaVersion: Int; var kind: PackageKind? }

/// Reads `manifest.json` as `T` after checking the version and kind first: a newer major may have
/// changed any field, and no kind is ever parsed as another.
private func loadManifest<T: Decodable>(_ dir: URL, kind: PackageKind) throws -> T {
    let header: ManifestHeader = try readJSON(dir, "manifest")
    guard header.schemaVersion <= Manifest.currentSchemaVersion else {
        throw RecordingPackage.LoadError.newerSchema(header.schemaVersion)
    }
    guard (header.kind ?? .recording) == kind else { throw RecordingPackage.LoadError.notA(kind) }
    return try readJSON(dir, "manifest")
}

extension Manifest {
    /// A recording's manifest. Throws `.notA(.recording)` for a guide.
    static func load(from dir: URL) throws -> Manifest { try loadManifest(dir, kind: .recording) }
}

/// `progress.json` of a recording with marks: which marks are done.
/// Changes at any time (app and MCP both write it), so read it fresh.
struct MarkProgress: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        enum By: String, Codable, Sendable { case claude, user }
        var done: Bool
        var by: By
        var at: Date
    }

    /// Keyed by mark number as a string ("1", "2"...).
    var marks: [String: Entry]

    /// Missing file means nothing is done yet.
    static func load(from dir: URL) throws -> MarkProgress {
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("progress.json").path) else { return .init(marks: [:]) }
        return try readJSON(dir, "progress")
    }

    func isDone(_ n: Int) -> Bool { marks[String(n)]?.done ?? false }
}

private func readJSON<T: Decodable>(_ dir: URL, _ name: String) throws -> T {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(T.self, from: Data(contentsOf: dir.appendingPathComponent("\(name).json")))
}
