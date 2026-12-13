import XCTest
@testable import Recorder

/// Spec 015: mark model, token estimate, coordinates, and the package it writes.
@MainActor
final class GuideSessionTests: XCTestCase {
    let window = CaptureTarget(mode: .window, displayID: 1, rect: CGRect(x: 100, y: 50, width: 760, height: 560))
    let area = CaptureTarget(mode: .area, displayID: 1, rect: CGRect(x: 300, y: 200, width: 400, height: 300))

    /// A blank still the size the real capture would make.
    let mic = FakeMic()

    func session(probe: @escaping GuideSession.Probe = { _ in nil },
                 transcribe: @escaping GuideSession.Transcribe = { _ in "" }) -> GuideSession {
        GuideSession(snap: { target in
            let size = TokenEstimator.frameSize(for: target.rect.size)
            let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(gray: 0.9, alpha: 1)
            ctx.fill(CGRect(origin: .zero, size: size))
            return ctx.makeImage()!
        }, probe: probe, mic: mic, transcribe: transcribe)
    }

    func testAddUndoAndNumbering() {
        let s = session()
        let a = s.addPoint(CGPoint(x: 200, y: 100), target: window)
        let b = s.addDrawing([CGPoint(x: 300, y: 300), CGPoint(x: 340, y: 320)], target: window)!
        XCTAssertEqual(s.marks.map(\.kind), [.click, .drawing])
        XCTAssertEqual(s.number(of: b.id), 2)
        s.undo()
        XCTAssertEqual(s.marks.map(\.id), [a.id])
        let c = s.addPoint(CGPoint(x: 400, y: 400), target: window)
        XCTAssertEqual(s.number(of: c.id), 2, "numbering continues from the marks left after undo")
        XCTAssertEqual(b.accessibilityLabel(2), "Mark 2, drawing")
        XCTAssertEqual(a.accessibilityLabel(1), "Mark 1, point")
        s.remove(c.id)
        XCTAssertEqual(s.marks.count, 1)
        XCTAssertNil(s.input, "removing the open mark closes its input")
        XCTAssertNil(s.addDrawing([], target: window))
    }

    /// B-028: marks show only on their own target; numbers stay global.
    func testMarksShowOnlyOnTheirOwnTarget() {
        let s = session()
        let windowA = CaptureTarget(mode: .window, displayID: 1, rect: window.rect, windowIDs: [7])
        let windowB = CaptureTarget(mode: .window, displayID: 1, rect: window.rect, windowIDs: [8])
        let movedA = CaptureTarget(mode: .window, displayID: 2, rect: CGRect(x: 0, y: 0, width: 760, height: 560), windowIDs: [7])
        let otherDisplay = CaptureTarget(mode: .area, displayID: 2, rect: area.rect)
        let a = s.addPoint(CGPoint(x: 200, y: 100), target: windowA)
        let d = s.addDrawing([CGPoint(x: 300, y: 300), CGPoint(x: 340, y: 320)], target: windowA)!
        XCTAssertTrue(s.marks(on: windowB).isEmpty, "window A's marks don't show over window B")
        XCTAssertTrue(s.marks(on: otherDisplay).isEmpty)
        let c = s.addPoint(CGPoint(x: 10, y: 10), target: windowB)
        XCTAssertEqual(s.marks(on: windowB).map(\.id), [c.id])
        XCTAssertEqual(s.number(of: c.id), 3, "numbers stay global to the guide")
        XCTAssertEqual(s.marks(on: windowA).map(\.id), [a.id, d.id], "switching back shows them again")
        XCTAssertEqual(s.marks(on: movedA).map(\.id), [a.id, d.id], "same window wherever it moved")
        let b = s.addPoint(CGPoint(x: 10, y: 10), target: area)
        XCTAssertEqual(s.marks(on: area).map(\.id), [b.id])
        XCTAssertTrue(s.marks(on: otherDisplay).isEmpty, "same rect on another display is another target")
        XCTAssertTrue(s.marks(on: nil).isEmpty)
    }

    func testTokenEstimateIncludingUndo() {
        let s = session()
        XCTAssertEqual(s.tokens, 0)
        let w: Double = 760 * 560 / 750, a: Double = 400 * 300 / 750
        s.addPoint(CGPoint(x: 200, y: 100), target: window)
        XCTAssertEqual(s.tokens, w, accuracy: 0.01)
        let typed = s.addPoint(CGPoint(x: 400, y: 400), target: area)
        s.type("Make it green", of: typed.id)  // 13 characters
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
        XCTAssertEqual(RecordingSession.configuration(for: chrome).sourceRect, chrome.rect, "one window: cropped too, so panels over it show (B-032)")
    }

    /// B-032: window mode hides other apps' normal windows but keeps their floating panels (a grammar tip over the window).
    func testWindowModeHidesOnlyOtherNormalWindows() {
        let windows: [(id: CGWindowID, layer: Int)] = [(11, 0), (20, 0), (30, 3), (31, 25), (40, -2147483624)]
        XCTAssertEqual(RecordingSession.coveringWindows(windows, picked: [11]), [20])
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
        let a = s.addPoint(CGPoint(x: 480, y: 360), target: area)
        s.type("Same blue as Sign in", of: a.id)
        let b = s.addDrawing([CGPoint(x: 310, y: 234), CGPoint(x: 510, y: 270)], target: area)!
        s.type("Bigger", of: b.id)
        let c = s.addPoint(CGPoint(x: 400, y: 300), target: area)
        s.type("  this cloud should be green or red when the storage service is failing  ", of: c.id)

        let saved = try await s.save(root: root)
        let dir = try XCTUnwrap(saved)
        XCTAssertFalse(dir.lastPathComponent.hasPrefix("."))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".") }, [], "no .partial left")

        let pkg = try GuidePackage.load(from: dir)
        XCTAssertEqual(pkg.manifest.kind, .guide)
        XCTAssertEqual(pkg.manifest.id, dir.lastPathComponent)
        XCTAssertEqual(pkg.manifest.title, "Same blue as Sign in")
        XCTAssertEqual(pkg.guide.target.mode, .area)
        XCTAssertEqual(pkg.guide.target.stillSize, .init(width: 400, height: 300))
        XCTAssertEqual(pkg.guide.marks.map(\.type), [.click, .drawing, .click], "no label marks (025)")
        XCTAssertEqual(pkg.guide.marks[0].element?.role, "button")
        XCTAssertEqual(pkg.guide.marks[1].bounds, .init(x: 10, y: 34, width: 200, height: 36))
        XCTAssertEqual(pkg.guide.marks.map(\.typed), ["Same blue as Sign in", "Bigger",
                                                      "this cloud should be green or red when the storage service is failing"],
                       "typed on click and drawing marks, trimmed")
        XCTAssertEqual(pkg.guide.marks[2].point, Guide.Point(x: 100, y: 100))
        for n in 1...3 { XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("stills/\(n).jpg").path)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("strokes/2.json").path))

        try validate(dir)
    }

    // MARK: Listening (spec 016)

    func testListeningStateMachine() {
        let s = session()
        XCTAssertNil(s.listening, "no mark: not listening")
        let a = s.addPoint(CGPoint(x: 200, y: 100), target: window)
        XCTAssertNil(s.listening, "a new mark doesn't listen until Speak (B-031)")
        s.listen(to: a.id)
        XCTAssertEqual(s.listening, a.id, "Speak: mark 1 listens")
        let b = s.addPoint(CGPoint(x: 300, y: 100), target: window)
        XCTAssertNil(s.listening, "a new mark finishes mark 1")
        s.listen(to: b.id)
        s.stop()
        XCTAssertNil(s.listening)
        XCTAssertEqual(s.notice, b.id, "Stop shows the next-still notification for mark 2")
        s.addPoint(CGPoint(x: 220, y: 120), target: window)
        XCTAssertNil(s.notice, "the next mark clears the notification")
    }

    func testEscWhileListeningIsStop() {
        let picker = PickerModel(screen: NSScreen.screens[0])
        let s = session()
        picker.guide = s
        var finished = false
        picker.finish = { _ in finished = true }
        let a = s.addPoint(CGPoint(x: 200, y: 100), target: window)
        s.listen(to: a.id)
        XCTAssertEqual(s.listening, a.id)
        let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                   characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        XCTAssertTrue(picker.key(esc))
        XCTAssertNil(s.listening, "Esc while listening = Stop")
        XCTAssertFalse(finished, "the guide stays open")
        XCTAssertTrue(picker.key(esc))
        XCTAssertEqual(picker.leaving, .cancel, "Esc with nothing listening leaves; with a draft the alert asks first (017)")
        XCTAssertFalse(finished)
    }

    func testEditListensAgainAndDeleteOfTheListeningMarkStops() async {
        let s = session(transcribe: { _ in "make it blue" })
        let a = s.addPoint(CGPoint(x: 200, y: 100), target: window)
        let b = s.addPoint(CGPoint(x: 300, y: 100), target: window)
        s.stop()
        s.listen(to: a.id)
        XCTAssertEqual(s.listening, a.id, "Edit: the mark listens again")
        XCTAssertTrue(mic.running)
        s.remove(a.id)
        XCTAssertNil(s.listening, "deleting the listening mark stops listening")
        XCTAssertFalse(mic.running)
        XCTAssertEqual(s.marks.map(\.id), [b.id])
    }

    func testAudioOnlyWhileAMarkListens() {
        let s = session()
        XCTAssertFalse(mic.running, "no audio before the first mark")
        XCTAssertEqual(mic.files.count, 0)
        let a = s.addPoint(CGPoint(x: 200, y: 100), target: window)
        XCTAssertFalse(mic.running, "a new mark doesn't record until Speak (B-031)")
        s.listen(to: a.id)
        XCTAssertTrue(mic.running)
        let b = s.addPoint(CGPoint(x: 300, y: 100), target: window)
        XCTAssertFalse(mic.running)
        s.listen(to: b.id)
        XCTAssertTrue(mic.running)
        XCTAssertEqual(mic.files.count, 2, "one take per mark")
        s.stop()
        XCTAssertFalse(mic.running, "no audio after Stop")
        s.discard()
        XCTAssertFalse(mic.running)
    }

    func testTranscriptionFillsSaidAndFix() async throws {
        let heard = ["Make the cloud green", "", "Drop Unknown"]
        let count = Counter()
        let s = session(transcribe: { _ in heard[await count.next()] })
        let w: Double = 760 * 560 / 750
        let a = s.addPoint(CGPoint(x: 200, y: 100), target: window)
        s.listen(to: a.id)
        let b = s.addPoint(CGPoint(x: 300, y: 100), target: window)
        s.listen(to: b.id)
        s.type("Typed text", of: b.id)
        XCTAssertNil(s.marks[0].said, "no words while listening, or before the transcript is ready")
        s.stop()
        await s.transcripts()
        XCTAssertEqual(s.marks[0].said, "Make the cloud green")
        XCTAssertEqual(s.marks[0].fix, "Make the cloud green", "fix defaults to said")
        XCTAssertEqual(s.marks[1].said, "")
        XCTAssertEqual(s.marks[1].fix, "Typed text", "typed wins")
        XCTAssertEqual(s.tokens, 2 * w + Double("Make the cloud green".count + "Typed text".count) / 4, accuracy: 0.01,
                       "tokens add each mark's words")

        // Said again (Edit, Speak): the new words replace the old ones.
        s.listen(to: a.id)
        s.stop()
        await s.transcripts()
        XCTAssertEqual(s.marks[0].said, "Drop Unknown")
        XCTAssertEqual(s.marks[0].fix, "Drop Unknown")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = try await s.save(root: root)
        let dir = try XCTUnwrap(saved)
        let pkg = try GuidePackage.load(from: dir)
        XCTAssertEqual(pkg.guide.marks.map(\.said), ["Drop Unknown", ""])
        XCTAssertEqual(pkg.guide.marks.map(\.fix), ["Drop Unknown", "Typed text"])
        XCTAssertEqual(pkg.manifest.title, "Drop Unknown")
        try validate(dir)
    }

    func testDoneWaitsForTheListeningMarksWords() async throws {
        let s = session(transcribe: { _ in
            try await Task.sleep(for: .milliseconds(200))
            return "Make the button blue"
        })
        s.listen(to: s.addPoint(CGPoint(x: 200, y: 100), target: window).id)
        XCTAssertNotNil(s.listening)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = try await s.save(root: root)
        let dir = try XCTUnwrap(saved)
        XCTAssertEqual(try GuidePackage.load(from: dir).guide.marks.first?.said, "Make the button blue")
        XCTAssertFalse(mic.running)
    }

    /// schema/validate.py on the written package. RECORDER_PYTHON (TEST_RUNNER_RECORDER_PYTHON from xcodebuild)
    /// names a python with jsonschema; otherwise python3, skipped if jsonschema is missing.
    func validate(_ dir: URL) throws {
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

/// Records starts and stops; writes an empty file per take.
@MainActor
final class FakeMic: GuideMic {
    private(set) var running = false
    private(set) var files: [URL] = []
    var voice: Set<VoiceProblem> = []

    func start(_ file: URL) throws {
        running = true
        files.append(file)
        FileManager.default.createFile(atPath: file.path, contents: Data())
    }

    func stop() { running = false }
}

actor Counter {
    private var n = 0
    func next() -> Int { defer { n += 1 }; return n }
}
