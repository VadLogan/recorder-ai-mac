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

    enum LoadError: Error, Equatable { case newerSchema(Int) }

    static func load(from dir: URL) throws -> RecordingPackage {
        try RecordingPackage(manifest: Manifest.load(from: dir), transcript: readJSON(dir, "transcript"),
                             clicks: readJSON(dir, "clicks"), cursor: readJSON(dir, "cursor"), frames: readJSON(dir, "frames"))
    }
}

extension Manifest {
    static func load(from dir: URL) throws -> Manifest {
        // Check the version before decoding the rest: a newer major may have changed any field.
        struct Version: Decodable { var schemaVersion: Int }
        let version: Version = try readJSON(dir, "manifest")
        guard version.schemaVersion <= currentSchemaVersion else {
            throw RecordingPackage.LoadError.newerSchema(version.schemaVersion)
        }
        return try readJSON(dir, "manifest")
    }
}

private func readJSON<T: Decodable>(_ dir: URL, _ name: String) throws -> T {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(T.self, from: Data(contentsOf: dir.appendingPathComponent("\(name).json")))
}
