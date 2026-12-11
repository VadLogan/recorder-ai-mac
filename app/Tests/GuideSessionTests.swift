import XCTest
@testable import Recorder

/// Spec 015: mark model, token estimate, coordinates, and the package it writes.
@MainActor
final class GuideSessionTests: XCTestCase {
    let window = CaptureTarget(mode: .window, displayID: 1, rect: CGRect(x: 100, y: 50, width: 760, height: 560))
    let area = CaptureTarget(mode: .area, displayID: 1, rect: CGRect(x: 300, y: 200, width: 400, height: 300))

    /// A blank still the size the real capture would make.
    func session(probe: @escaping GuideSession.Probe = { _ in nil }) -> GuideSession {
        GuideSession(snap: { target in
            let size = TokenEstimator.frameSize(for: target.rect.size)
            let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(gray: 0.9, alpha: 1)
            ctx.fill(CGRect(origin: .zero, size: size))
            return ctx.makeImage()!
        }, probe: probe)
    }

    func testAddUndoAndNumbering() {
        let s = session()
        let a = s.addPoint(CGPoint(x: 200, y: 100), target: window)
        let b = s.addDrawing([CGPoint(x: 300, y: 300), CGPoint(x: 340, y: 320)], target: window)!
        XCTAssertEqual(s.marks.map(\.kind), [.click, .drawing])
        XCTAssertEqual(s.number(of: b.id), 2)
        s.undo()
        XCTAssertEqual(s.marks.map(\.id), [a.id])
        let c = s.addLabel(CGPoint(x: 400, y: 400), target: window)
        XCTAssertEqual(s.number(of: c.id), 2, "numbering continues from the marks left after undo")
        XCTAssertEqual(c.accessibilityLabel(2), "Mark 2, label")
        XCTAssertEqual(b.accessibilityLabel(2), "Mark 2, drawing")
        XCTAssertEqual(a.accessibilityLabel(1), "Mark 1, point")
        s.remove(c.id)
        XCTAssertEqual(s.marks.count, 1, "Esc on a label being typed removes it")
        XCTAssertNil(s.addDrawing([], target: window))
    }

    func testTokenEstimateIncludingUndo() {
        let s = session()
        XCTAssertEqual(s.tokens, 0)
        let w: Double = 760 * 560 / 750, a: Double = 400 * 300 / 750
        s.addPoint(CGPoint(x: 200, y: 100), target: window)
        XCTAssertEqual(s.tokens, w, accuracy: 0.01)
        let label = s.addLabel(CGPoint(x: 400, y: 400), target: area)
        s.setText("Make it green", of: label.id)  // 13 characters
        XCTAssertEqual(s.tokens, w + a + 13.0 / 4, accuracy: 0.01)
        s.undo()
        XCTAssertEqual(s.tokens, w, accuracy: 0.01)
    }

    func testCoordinatesAreTargetPointsAlsoAfterATargetChange() {
        let s = session()
        let a = s.addPoint(CGPoint(x: 480, y: 360), target: window)
        XCTAssertEqual(a.point, CGPoint(x: 380, y: 310))
        let b = s.addDrawing([CGPoint(x: 310, y: 434), CGPoint(x: 510, y: 470), CGPoint(x: 400, y: 450)], target: window)!
        XCTAssertEqual(b.bounds, CGRect(x: 210, y: 384, width: 200, height: 36))
        // New target: the same screen point is now relative to the area.
        let c = s.addPoint(CGPoint(x: 480, y: 360), target: area)
        XCTAssertEqual(c.point, CGPoint(x: 180, y: 160))
        let d = s.addDrawing([CGPoint(x: 290, y: 190), CGPoint(x: 350, y: 260)], target: area)!
        XCTAssertEqual(d.bounds, CGRect(x: 0, y: 0, width: 50, height: 60), "kept inside the target")
        XCTAssertEqual(s.marks[0].point, CGPoint(x: 380, y: 310), "earlier marks keep their own target")
        XCTAssertEqual(d.displayPoint, CGPoint(x: 350, y: 200))
    }

    func testElementUnderAPointUsesGlobalPoints() {
        var asked: CGPoint?
        let s = session(probe: { p in asked = p; return .init(role: "button", label: "Create account") })
        let m = s.addPoint(CGPoint(x: 480, y: 360), target: window)
        XCTAssertEqual(m.element, .init(role: "button", label: "Create account"))
        let origin = CGDisplayBounds(1).origin
        XCTAssertEqual(asked, CGPoint(x: 480 + origin.x, y: 360 + origin.y))
    }

    /// B-017: a window drawn from several (Chrome) is captured cropped to their joint frame, for stills as for video.
    func testWindowFromSeveralWindowsIsCropped() {
        var chrome = window
        chrome.windowIDs = [11, 12]
        XCTAssertEqual(RecordingSession.configuration(for: chrome).sourceRect, chrome.rect)
        chrome.windowIDs = [11]
        XCTAssertEqual(RecordingSession.configuration(for: chrome).sourceRect.isEmpty, true, "one window: captured on its own, no crop")
    }

    func testNoMarksSavesNothing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let saved = try await session().save(root: root)
        XCTAssertNil(saved)
    }

    func testWritesAGuidePackageThatValidates() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let s = session(probe: { _ in .init(role: "button", label: "Create account") })
        s.addPoint(CGPoint(x: 480, y: 360), target: area)
        s.addDrawing([CGPoint(x: 310, y: 234), CGPoint(x: 510, y: 270)], target: area)
        let label = s.addLabel(CGPoint(x: 400, y: 300), target: area)
        s.setText("  this cloud should be green or red when the storage service is failing  ", of: label.id)

        let saved = try await s.save(root: root)
        let dir = try XCTUnwrap(saved)
        XCTAssertFalse(dir.lastPathComponent.hasPrefix("."))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".") }, [], "no .partial left")

        let pkg = try GuidePackage.load(from: dir)
        XCTAssertEqual(pkg.manifest.kind, .guide)
        XCTAssertEqual(pkg.manifest.id, dir.lastPathComponent)
        XCTAssertEqual(pkg.manifest.title, "This cloud should be green or red when the storage service")
        XCTAssertEqual(pkg.guide.target.mode, .area)
        XCTAssertEqual(pkg.guide.target.stillSize, .init(width: 400, height: 300))
        XCTAssertEqual(pkg.guide.marks.map(\.type), [.click, .drawing, .label])
        XCTAssertEqual(pkg.guide.marks[0].element?.role, "button")
        XCTAssertEqual(pkg.guide.marks[1].bounds, .init(x: 10, y: 34, width: 200, height: 36))
        XCTAssertEqual(pkg.guide.marks[2].typed, "  this cloud should be green or red when the storage service is failing  ")
        XCTAssertEqual(pkg.guide.marks[2].point, Guide.Point(x: 100, y: 100))
        for n in 1...3 { XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("stills/\(n).jpg").path)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("strokes/2.json").path))

        try validate(dir)
    }

    /// schema/validate.py on the written package. RECORDER_PYTHON (TEST_RUNNER_RECORDER_PYTHON from xcodebuild)
    /// names a python with jsonschema; otherwise python3, skipped if jsonschema is missing.
    private func validate(_ dir: URL) throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let python = ProcessInfo.processInfo.environment["RECORDER_PYTHON"] ?? "/usr/bin/env"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = (python == "/usr/bin/env" ? ["python3"] : []) + [repo.appendingPathComponent("schema/validate.py").path, dir.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if output.contains("No module named 'jsonschema'") { throw XCTSkip("jsonschema not installed: pip install jsonschema") }
        XCTAssertEqual(process.terminationStatus, 0, output)
    }
}
