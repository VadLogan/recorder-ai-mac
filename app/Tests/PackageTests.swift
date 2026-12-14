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
        XCTAssertEqual(pkg.marks[0].point, Guide.Point(x: 380, y: 310))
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

    // MARK: Guides (014)

    var guideFixture: URL { fixture.deletingLastPathComponent().appendingPathComponent("sample-guide") }

    func testMissingKindIsARecording() throws {
        let text = try String(contentsOf: fixture.appendingPathComponent("manifest.json"), encoding: .utf8)
        XCTAssertFalse(text.contains("\"kind\""))
        XCTAssertNoThrow(try Manifest.load(from: fixture))
        XCTAssertThrowsError(try GuideManifest.load(from: fixture)) { error in
            XCTAssertEqual(error as? RecordingPackage.LoadError, .notA(.guide))
        }
    }

    func testLoadsGuideFixture() throws {
        let pkg = try GuidePackage.load(from: guideFixture)
        XCTAssertEqual(pkg.manifest.kind, .guide)
        XCTAssertEqual(pkg.manifest.status, .ready)
        XCTAssertEqual(pkg.guide.target.mode, .window)
        XCTAssertEqual(pkg.guide.target.app, "Safari")
        XCTAssertEqual(pkg.guide.marks.map(\.type), [.click, .drawing])
        XCTAssertEqual(pkg.guide.marks[0].point, Guide.Point(x: 380, y: 310))
        XCTAssertEqual(pkg.guide.marks[1].path, "strokes/2.json")
        XCTAssertEqual(pkg.progress.isDone(1), true)
        XCTAssertEqual(pkg.progress.isDone(2), false)
        XCTAssertEqual(pkg.progress.marks["1"]?.by, .claude)
        for mark in pkg.guide.marks {
            XCTAssertTrue(FileManager.default.fileExists(atPath: guideFixture.appendingPathComponent(mark.still).path))
        }
    }

    func testGuideIsNeverReadAsARecording() {
        XCTAssertThrowsError(try Manifest.load(from: guideFixture)) { error in
            XCTAssertEqual(error as? RecordingPackage.LoadError, .notA(.recording))
        }
    }

    func testMissingProgressMeansNothingDone() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: guideFixture, to: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.removeItem(at: dir.appendingPathComponent("progress.json"))
        XCTAssertEqual(try GuidePackage.load(from: dir).progress, MarkProgress(marks: [:]))
    }

    func testFixDefaultsToTypedThenSaid() {
        var mark = Guide.Mark(n: 1, type: .label, at: 0, still: "stills/1.jpg", said: "said")
        XCTAssertEqual(mark.desiredFix, "said")
        mark.typed = "typed"
        XCTAssertEqual(mark.desiredFix, "typed")
        mark.fix = "fix"
        XCTAssertEqual(mark.desiredFix, "fix")
    }
}
