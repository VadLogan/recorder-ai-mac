import XCTest
@testable import Recorder

final class PackageTests: XCTestCase {
    /// repo/schema/fixtures/sample-recording, found from this file's path so it works locally and in CI.
    let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("schema/fixtures/sample-recording")

    func testLoadsGoldenFixture() throws {
        let pkg = try RecordingPackage.load(from: fixture)
        XCTAssertEqual(pkg.manifest.schemaVersion, 1)
        XCTAssertEqual(pkg.manifest.status, .ready)
        XCTAssertEqual(pkg.manifest.capture.mode, .area)
        XCTAssertEqual(pkg.manifest.counts.frames, pkg.frames.count)
        XCTAssertEqual(pkg.manifest.counts.clicks, pkg.clicks.count)
        XCTAssertEqual(pkg.transcript.first?.start, 0.4)
        XCTAssertEqual(pkg.frames.map(\.reason), [.interval, .click, .click, .interval])
        for frame in pkg.frames {
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.appendingPathComponent(frame.file).path))
        }
    }

    func testRejectsNewerSchemaVersion() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: fixture, to: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let manifestURL = dir.appendingPathComponent("manifest.json")
        let text = try String(contentsOf: manifestURL, encoding: .utf8)
            .replacingOccurrences(of: "\"schemaVersion\": 1", with: "\"schemaVersion\": 2")
        try text.write(to: manifestURL, atomically: true, encoding: .utf8)

        XCTAssertThrowsError(try RecordingPackage.load(from: dir)) { error in
            XCTAssertEqual(error as? RecordingPackage.LoadError, .newerSchema(2))
        }
    }

    func testIgnoresUnknownFields() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: fixture, to: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let manifestURL = dir.appendingPathComponent("manifest.json")
        let text = try String(contentsOf: manifestURL, encoding: .utf8)
            .replacingOccurrences(of: "\"schemaVersion\": 1,", with: "\"schemaVersion\": 1, \"futureField\": true,")
        try text.write(to: manifestURL, atomically: true, encoding: .utf8)

        XCTAssertEqual(try RecordingPackage.load(from: dir), try RecordingPackage.load(from: fixture))
    }

    // MARK: Recording marks (032)

    func testLoadsRecordingMarksAndProgress() throws {
        let pkg = try RecordingPackage.load(from: fixture)
        XCTAssertEqual(pkg.manifest.counts.marks, 2)
        XCTAssertEqual(pkg.marks.map(\.type), [.click, .drawing])
        XCTAssertEqual(pkg.marks[0].point, RecordingMark.Point(x: 380, y: 310))
        XCTAssertEqual(pkg.marks[0].element?.label, "Create account")
        XCTAssertTrue(pkg.clicks.contains { $0.t == pkg.marks[0].t && $0.x == 380 && $0.y == 310 })
        XCTAssertEqual(pkg.marks[1].path, "strokes/2.json")
        XCTAssertEqual(pkg.marks[1].fix, pkg.marks[1].typed)
        XCTAssertEqual(pkg.progress.isDone(1), true)
        XCTAssertEqual(pkg.progress.isDone(2), false)
        for mark in pkg.marks {
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.appendingPathComponent(mark.still).path))
        }
    }

    func testRecordingWithoutMarksIsUnchanged() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: fixture, to: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["marks.json", "progress.json", "stills", "strokes"] {
            try FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
        let manifestURL = dir.appendingPathComponent("manifest.json")
        let text = try String(contentsOf: manifestURL, encoding: .utf8).replacingOccurrences(of: ",\n    \"marks\": 2", with: "")
        try text.write(to: manifestURL, atomically: true, encoding: .utf8)

        let pkg = try RecordingPackage.load(from: dir)
        XCTAssertNil(pkg.manifest.counts.marks)
        XCTAssertEqual(pkg.marks, [])
        XCTAssertEqual(pkg.progress, MarkProgress(marks: [:]))
        XCTAssertEqual(pkg.frames, try RecordingPackage.load(from: fixture).frames)
    }

    // MARK: Old guides (014): still on disk, never read as recordings (031)

    var guideFixture: URL { fixture.deletingLastPathComponent().appendingPathComponent("sample-guide") }

    func testMissingKindIsARecording() throws {
        let text = try String(contentsOf: fixture.appendingPathComponent("manifest.json"), encoding: .utf8)
        XCTAssertFalse(text.contains("\"kind\""))
        XCTAssertNoThrow(try Manifest.load(from: fixture))
    }

    func testGuideIsNeverReadAsARecording() {
        XCTAssertThrowsError(try Manifest.load(from: guideFixture)) { error in
            XCTAssertEqual(error as? RecordingPackage.LoadError, .notA(.recording))
        }
        XCTAssertTrue(Library.scan(guideFixture.deletingLastPathComponent()).allSatisfy { $0.manifest.id != "01JEB7A3K5M2P8R4T6V9W1X3YZ" })
    }

    func testMissingProgressMeansNothingDone() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: fixture, to: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.removeItem(at: dir.appendingPathComponent("progress.json"))
        XCTAssertEqual(try RecordingPackage.load(from: dir).progress, MarkProgress(marks: [:]))
    }
}
