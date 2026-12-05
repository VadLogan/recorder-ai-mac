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
}
