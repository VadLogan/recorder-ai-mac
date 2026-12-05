import XCTest
@testable import Recorder

final class LibraryTests: XCTestCase {
    let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("schema/fixtures/sample-recording")
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// Copies the fixture into `root/name` and overrides manifest fields.
    func addPackage(_ name: String, _ changes: [String: Any]) throws {
        let dir = root.appendingPathComponent(name)
        try FileManager.default.copyItem(at: fixture, to: dir)
        let url = dir.appendingPathComponent("manifest.json")
        var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        manifest.merge(changes) { $1 }
        try JSONSerialization.data(withJSONObject: manifest).write(to: url)
    }

    func testListsReadyPackagesNewestFirst() throws {
        try addPackage("old", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1Z1", "createdAt": "2026-12-01T10:00:00Z"])
        try addPackage("new", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1Z2", "createdAt": "2026-12-05T10:00:00Z"])
        try addPackage(".01JEB5R2X0Q8M4N7T9V3W6Y1Z3.partial", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1Z3"])
        try addPackage("processing", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1Z4", "status": "processing"])
        try addPackage("future", ["id": "01JEB5R2X0Q8M4N7T9V3W6Y1Z5", "schemaVersion": 2])
        try FileManager.default.createDirectory(at: root.appendingPathComponent("junk"), withIntermediateDirectories: true)

        let list = Library.scan(root)

        XCTAssertEqual(list.map(\.id), ["01JEB5R2X0Q8M4N7T9V3W6Y1Z2", "01JEB5R2X0Q8M4N7T9V3W6Y1Z1"])
        XCTAssertEqual(list[0].sizeBytes, Library.size(of: fixture), accuracy: 200)  // manifest re-serialised
        XCTAssertGreaterThan(list[0].sizeBytes, 50_000)
    }

    func testEmptyOrMissingFolder() {
        XCTAssertEqual(Library.scan(root), [])
        XCTAssertEqual(Library.scan(root.appendingPathComponent("missing")), [])
    }

    func testLengthLevels() {
        XCTAssertEqual(LengthLevel(seconds: 299), .ok)
        XCTAssertEqual(LengthLevel(seconds: 300), .warn)
        XCTAssertEqual(LengthLevel(seconds: 599), .warn)
        XCTAssertEqual(LengthLevel(seconds: 600), .over)
        XCTAssertEqual(formatDuration(412.9), "6:52")
        XCTAssertEqual(formatDuration(0), "0:00")
    }

    func testModelRecommendation() {
        XCTAssertEqual(ModelCatalog.recommended(forLanguage: "en"), ModelCatalog.baseEn)
        XCTAssertEqual(ModelCatalog.recommended(forLanguage: "uk"), ModelCatalog.largeTurbo)
        XCTAssertTrue(ModelCatalog.supports(ModelCatalog.baseEn, language: "en"))
        XCTAssertFalse(ModelCatalog.supports(ModelCatalog.baseEn, language: "uk"))
        XCTAssertTrue(ModelCatalog.supports(ModelCatalog.small, language: "uk"))
        for code in ModelCatalog.languages.map(\.code) {
            XCTAssertTrue(ModelCatalog.supports(ModelCatalog.recommended(forLanguage: code), language: code))
        }
    }
}
