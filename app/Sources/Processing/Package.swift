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
    struct Counts: Codable, Equatable, Sendable { var frames, clicks, words: Int }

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
}

struct TranscriptSegment: Codable, Equatable, Sendable { var start, end: Double; var text: String }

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

struct RecordingPackage: Equatable, Sendable {
    var manifest: Manifest
    var transcript: [TranscriptSegment]
    var clicks: [Click]
    var cursor: [CursorSample]
    var frames: [KeyFrame]

    enum LoadError: Error, Equatable { case newerSchema(Int), notA(PackageKind) }

    static func load(from dir: URL) throws -> RecordingPackage {
        try RecordingPackage(manifest: Manifest.load(from: dir), transcript: readJSON(dir, "transcript"),
                             clicks: readJSON(dir, "clicks"), cursor: readJSON(dir, "cursor"), frames: readJSON(dir, "frames"))
    }
}

/// `manifest.kind`. Missing means recording, so packages written before guides existed read as before.
enum PackageKind: String, Codable, Sendable { case recording, guide }

private struct ManifestHeader: Decodable { var schemaVersion: Int; var kind: PackageKind? }

/// Reads `manifest.json` as `T` after checking the version and kind first: a newer major may have
/// changed any field, and a guide is never parsed as a recording (or the other way round).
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

/// Manifest of a guide package (`kind: "guide"`): no video, one still per mark.
struct GuideManifest: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var kind: PackageKind
    var id: String
    var title: String
    var createdAt: Date
    var status: Manifest.Status

    /// Throws `.notA(.guide)` for a recording.
    static func load(from dir: URL) throws -> GuideManifest { try loadManifest(dir, kind: .guide) }
}

/// `guide.json`: written once when the guide is ready, never rewritten. Coordinates are points from the target's top-left.
struct Guide: Codable, Equatable, Sendable {
    struct Target: Codable, Equatable, Sendable {
        struct Size: Codable, Equatable, Sendable { var width, height: Double }
        var mode: Manifest.Capture.Mode
        var app: String?
        var size: Size
        var stillSize: Manifest.Capture.Size
    }

    struct Point: Codable, Equatable, Sendable { var x, y: Double }

    struct Mark: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case click, drawing, label }
        struct Bounds: Codable, Equatable, Sendable { var x, y, width, height: Double }
        struct Element: Codable, Equatable, Sendable { var role: String; var label: String? }
        var n: Int
        var type: Kind
        var at: Double
        var point: Point?
        var bounds: Bounds?
        var path: String?
        var element: Element?
        var still: String
        var said: String
        var typed: String?
        var fix: String?

        /// The desired fix: `fix`, else the label text, else the words said.
        var desiredFix: String { fix ?? typed ?? said }
    }

    var target: Target
    var marks: [Mark]
}

/// `progress.json`: which marks are done. Changes at any time (app and MCP both write it), so read it fresh.
struct GuideProgress: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        enum By: String, Codable, Sendable { case claude, user }
        var done: Bool
        var by: By
        var at: Date
    }

    /// Keyed by mark number as a string ("1", "2"...).
    var marks: [String: Entry]

    /// Missing file means nothing is done yet.
    static func load(from dir: URL) throws -> GuideProgress {
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("progress.json").path) else { return .init(marks: [:]) }
        return try readJSON(dir, "progress")
    }

    func isDone(_ n: Int) -> Bool { marks[String(n)]?.done ?? false }
}

struct GuidePackage: Equatable, Sendable {
    var manifest: GuideManifest
    var guide: Guide
    var progress: GuideProgress

    static func load(from dir: URL) throws -> GuidePackage {
        try GuidePackage(manifest: GuideManifest.load(from: dir), guide: readJSON(dir, "guide"), progress: GuideProgress.load(from: dir))
    }
}

private func readJSON<T: Decodable>(_ dir: URL, _ name: String) throws -> T {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(T.self, from: Data(contentsOf: dir.appendingPathComponent("\(name).json")))
}
