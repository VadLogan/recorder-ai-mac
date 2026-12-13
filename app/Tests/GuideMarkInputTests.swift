import XCTest
@testable import Recorder

/// Spec 025: the mark input, marks with no note, Done straight to Ready, stills with their mark, the full-screen view.
@MainActor
extension GuideSessionTests {
    private func esc() -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                         characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
    }

    private func guiding(_ s: GuideSession) -> (PickerModel, () -> PickOutcome??) {
        let p = PickerModel(screen: NSScreen.screens[0])
        p.guide = s
        var outcome: PickOutcome??
        p.finish = { outcome = .some($0) }
        return (p, { outcome })
    }

    // MARK: Input

    func testInputStatePerMark() {
        let s = session()
        let (p, _) = guiding(s)
        let a = s.addPoint(CGPoint(x: 200, y: 100), target: window)
        XCTAssertEqual(s.input, a.id, "a Point opens its input")
        XCTAssertNil(s.listening, "not listening: the mic is off until Speak (B-031)")
        XCTAssertFalse(mic.running, "nothing recorded, no microphone permission asked")

        // Speak listens; typing doesn't stop listening; typed is the mark's typed and fix.
        p.speak(a.id)
        XCTAssertEqual(s.listening, a.id)
        XCTAssertTrue(mic.running)
        s.type("Make it blue", of: a.id)
        XCTAssertEqual(s.listening, a.id)
        XCTAssertEqual(s.marks[0].typed, "Make it blue")
        XCTAssertEqual(s.marks[0].fix, "Make it blue")

        // Stop listening: the mic goes off, the input stays open.
        p.stopListening()
        XCTAssertNil(s.listening)
        XCTAssertFalse(mic.running)
        XCTAssertEqual(s.input, a.id, "Stop listening keeps the input open")

        // ↵ (onSubmit) finishes the mark and closes the input.
        p.speak(a.id)
        p.finishMark()
        XCTAssertNil(s.input)
        XCTAssertNil(s.listening)
        XCTAssertFalse(mic.running)

        // A new mark finishes the previous one; only the latest has an input.
        let b = s.addPoint(CGPoint(x: 300, y: 100), target: window)
        p.speak(b.id)
        let c = s.addPoint(CGPoint(x: 400, y: 100), target: window)
        XCTAssertEqual(s.input, c.id)
        XCTAssertNil(s.listening, "the new mark opens not listening")
        XCTAssertFalse(mic.running)

        // Esc finishes it too.
        XCTAssertTrue(p.key(esc()))
        XCTAssertNil(s.input)
        XCTAssertNil(p.leaving, "Esc with an input open finishes the mark, it doesn't leave")
    }

    /// B-031: a Draw stroke opens no input; its pin does, not listening.
    func testDrawOpensNoInputUntilItsPinIsClicked() {
        let s = session()
        let (p, _) = guiding(s)
        let a = s.addPoint(CGPoint(x: 200, y: 100), target: window)
        let d = s.addDrawing([CGPoint(x: 300, y: 300), CGPoint(x: 340, y: 320)], target: window)!
        XCTAssertNil(s.input, "finishing a stroke opens no input, and finishes the Point before it")
        XCTAssertNil(s.listening)
        XCTAssertTrue(s.noNote(s.marks[1]), "a Draw never opened has no note")
        XCTAssertNil(p.card)

        p.tapPin(d.id)
        XCTAssertEqual(s.input, d.id, "clicking a Draw pin opens its input")
        XCTAssertNil(s.listening, "not listening")
        XCTAssertFalse(s.noNote(s.marks[1]), "open: not shown as skipped")
        s.type("Make it bigger", of: d.id)
        p.finishMark()
        XCTAssertFalse(s.noNote(s.marks[1]), "with a description the pin turns orange")

        // A Point pin opens its card, as before.
        p.tapPin(a.id)
        XCTAssertEqual(p.card, a.id)
        XCTAssertNil(s.input)
        XCTAssertEqual(GuideMarksLayer.pinHelp(s.marks[0], 1, noNote: false), "Mark 1 · Point")
        XCTAssertEqual(GuideMarksLayer.pinHelp(s.marks[1], 2, noNote: false), "Mark 2 · Draw")
        XCTAssertEqual(GuideMarksLayer.pinHelp(s.marks[1], 2, noNote: true), "Click on me to add description")
    }

    func testToolbarHasNoLabelTool() {
        XCTAssertEqual(GuideTool.allCases.map(\.rawValue), ["Point", "Draw"])
        let p = PickerModel(screen: NSScreen.screens[0])
        p.guide = session()
        let l = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                 characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37)!
        XCTAssertFalse(p.key(l), "no L key")
        XCTAssertEqual(p.tool, .point)
    }

    func testMicThatDoesNotStartLeavesTheInputOpenToSpeak() async {
        let s = GuideSession(snap: { _ in throw CancellationError() }, probe: { _ in nil }, mic: BrokenMic())
        let a = s.addPoint(CGPoint(x: 200, y: 100), target: window)
        s.listen(to: a.id)
        XCTAssertEqual(s.input, a.id)
        XCTAssertNil(s.listening, "not listening: the mic offers Speak")
        s.stop()
        await s.transcripts()
        XCTAssertTrue(s.noNote(s.marks[0]), "nothing heard")
    }

    func testInputPlacementBesideTheMarkInsideTheTarget() {
        let size = MarkInput.size
        let target = CGRect(x: 100, y: 100, width: 800, height: 600)
        let pin = CGRect(x: 300, y: 300, width: 28, height: 28)
        let right = GuideMarksLayer.inputFrame(around: pin, size: size, in: target)
        XCTAssertEqual(right.minX, pin.maxX + 8)
        XCTAssertFalse(right.intersects(pin))
        XCTAssertTrue(target.contains(right))
        // At the right edge: left of the mark.
        let edge = CGRect(x: 850, y: 300, width: 28, height: 28)
        let left = GuideMarksLayer.inputFrame(around: edge, size: size, in: target)
        XCTAssertEqual(left.maxX, edge.minX - 8)
        XCTAssertTrue(target.contains(left))
        // A wide stroke: below it, never over it.
        let stroke = CGRect(x: 110, y: 200, width: 780, height: 60)
        let below = GuideMarksLayer.inputFrame(around: stroke, size: size, in: target)
        XCTAssertFalse(below.intersects(stroke))
        XCTAssertTrue(target.contains(below))
    }

    // MARK: No note

    func testNoNoteRule() async {
        let heard = ["", "", "Make it red"]
        let count = Counter()
        let s = session(transcribe: { _ in heard[await count.next()] })
        let silent = s.addPoint(CGPoint(x: 200, y: 100), target: window)
        s.listen(to: silent.id)
        let typed = s.addPoint(CGPoint(x: 300, y: 100), target: window)
        s.listen(to: typed.id)
        s.type("Blue", of: typed.id)
        XCTAssertFalse(s.noNote(s.marks[0]), "not before its transcript is in")
        s.stop()
        await s.transcripts()
        XCTAssertTrue(s.noNote(s.marks[0]), "no speech and no typing: no note")
        XCTAssertFalse(s.noNote(s.marks[1]), "typing is a note")
        s.type("   ", of: typed.id)
        XCTAssertTrue(s.noNote(s.marks[1]), "only spaces is no note")

        // Add a note: the input reopens, not listening; once it has words it is a note again.
        let (p, _) = guiding(s)
        p.edit(silent.id)
        XCTAssertEqual(s.input, silent.id)
        XCTAssertNil(s.listening, "Add a note opens with the mic off")
        XCTAssertFalse(mic.running)
        XCTAssertFalse(s.noNote(s.marks[0]), "open again: not shown as skipped")
        p.speak(silent.id)
        s.stop()
        await s.transcripts()
        XCTAssertEqual(s.marks[0].said, "Make it red")
        XCTAssertFalse(s.noNote(s.marks[0]))
    }

    /// B-029: what Whisper hears in silence or noise is not a note; real words and typing always are.
    func testFillerTranscriptIsNoNote() async {
        let rows: [(heard: String, typed: String?, note: Bool)] = [
            ("Thank you.", nil, false), ("  you ", nil, false), ("[BLANK_AUDIO]", nil, false), ("(music)", nil, false),
            ("…", nil, false), ("...", nil, false), ("?!", nil, false), ("[Music] (coughs)", nil, false),
            ("Thanks for watching!", nil, false), ("THANK YOU", nil, false), ("*sighs*", nil, false),
            ("Make it red", nil, true), ("Thank you, make it bigger", nil, true), ("No", nil, true), ("OK.", nil, true),
            ("Thank you.", "Thank you.", true), ("", "you", true),
        ]
        for row in rows {
            let s = session(transcribe: { _ in row.heard })
            let mark = s.addPoint(CGPoint(x: 200, y: 100), target: window)
            s.listen(to: mark.id)
            if let typed = row.typed { s.type(typed, of: mark.id) }
            s.stop()
            await s.transcripts()
            XCTAssertEqual(s.marks[0].hasNote, row.note, "heard \(row.heard.debugDescription), typed \(String(describing: row.typed))")
            XCTAssertEqual(s.noNote(s.marks[0]), !row.note, "heard \(row.heard.debugDescription)")
        }
    }

    func testDoneLeavesOutMarksWithoutANote() async throws {
        let s = session()
        let (p, outcome) = guiding(s)
        s.addPoint(CGPoint(x: 200, y: 100), target: window)
        let b = s.addPoint(CGPoint(x: 300, y: 100), target: window)
        s.type("Make it blue", of: b.id)
        s.addPoint(CGPoint(x: 400, y: 100), target: window)
        await p.done()
        XCTAssertFalse(mic.running, "Done stops the microphone")
        guard case .guide(let saved)?? = outcome() else { return XCTFail("Done goes straight to saving the guide") }
        XCTAssertEqual(saved.marks.map(\.id), [b.id], "marks without a note are left out")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let written = try await saved.save(root: root)
        let dir = try XCTUnwrap(written)
        XCTAssertEqual(try GuidePackage.load(from: dir).guide.marks.map(\.n), [1], "renumbered")
        try validate(dir)
    }

    func testDoneWithOnlyNoNoteMarksSavesNothing() async throws {
        let s = session()
        let (p, outcome) = guiding(s)
        s.addPoint(CGPoint(x: 200, y: 100), target: window)
        s.addDrawing([CGPoint(x: 300, y: 300), CGPoint(x: 340, y: 320)], target: window)
        await p.done()
        XCTAssertTrue(outcome() == nil, "nothing saved")
        XCTAssertTrue(p.nothingToSave, "Nothing to save: no mark has a note.")
        XCTAssertNotNil(p.guide, "guiding goes on")
        XCTAssertEqual(s.marks.count, 2, "the marks stay, to add a note")
        p.mode = .area
        p.place(at: CGPoint(x: p.rect.midX, y: p.rect.midY))
        XCTAssertFalse(p.nothingToSave, "the next mark clears the notification")

        // Saving from the leave alert leaves them out too: nothing written.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = try await s.save(root: root)
        XCTAssertNil(saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "nothing written")
    }

    func testHotKeyIsDone() async {
        let s = session()
        let (p, outcome) = guiding(s)
        s.type("Blue", of: s.addPoint(CGPoint(x: 200, y: 100), target: window).id)
        p.hotKey()
        for _ in 0..<50 where outcome() == nil { await Task.yield() }
        guard case .guide?? = outcome() else { return XCTFail("⌃⌥R saves and opens Ready") }
    }

    // MARK: Stills

    func testMarkGeometryOnAStillOfADifferentPixelSize() {
        // A 760 × 560 pt target, its still 1520 × 1120 px, shown in Ready's 160 × 100 thumbnail.
        let size = CGSize(width: 760, height: 560)
        let rect = StillGeometry.fit(CGSize(width: 1520, height: 1120), in: CGSize(width: 160, height: 100))
        XCTAssertEqual(rect.height, 100, accuracy: 0.001)
        XCTAssertEqual(rect.width, 100 * 760 / 560, accuracy: 0.001)
        XCTAssertEqual(rect.minX, (160 - rect.width) / 2, accuracy: 0.001)
        let p = StillGeometry.map(CGPoint(x: 380, y: 310), from: size, onto: rect)
        XCTAssertEqual(p.x, 80, accuracy: 0.001, "the exact point, centred")
        XCTAssertEqual(p.y, 310.0 / 560 * 100, accuracy: 0.001)
        // A stroke maps point by point.
        let stroke = [CGPoint(x: 0, y: 0), CGPoint(x: 760, y: 560)].map { StillGeometry.map($0, from: size, onto: rect) }
        XCTAssertEqual(stroke[0], rect.origin)
        XCTAssertEqual(stroke[1].x, rect.maxX, accuracy: 0.001)
        XCTAssertEqual(stroke[1].y, rect.maxY, accuracy: 0.001)
        // The badge sits beside the click, not on it, inside the still.
        let mark = StillMark(n: 1, kind: .click, point: CGPoint(x: 380, y: 310), size: size)
        let badge = try! XCTUnwrap(StillGeometry.badgeCentre(mark, in: rect))
        XCTAssertGreaterThan(hypot(badge.x - p.x, badge.y - p.y), StillGeometry.ring(rect.width) / 2)
        XCTAssertTrue(rect.contains(badge))
    }

    func testReadyItemsCarryTheExactPointAndStroke() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let s = session()
        s.type("Blue", of: s.addPoint(CGPoint(x: 480, y: 360), target: window).id)
        let stroke = [CGPoint(x: 310, y: 434), CGPoint(x: 510, y: 470)]
        s.type("Legend", of: s.addDrawing(stroke, target: window)!.id)
        let job = GuideJob(session: s)
        XCTAssertEqual(job.items.map(\.mark.point), [CGPoint(x: 380, y: 310), nil])
        await job.run(root: root)
        XCTAssertTrue(job.isReady)
        XCTAssertEqual(job.items[0].mark.point, CGPoint(x: 380, y: 310), "from guide.json")
        XCTAssertEqual(job.items[1].mark.strokes, [[CGPoint(x: 210, y: 384), CGPoint(x: 410, y: 420)]], "from strokes/2.json")
        let library = Library(root: root)
        library.refreshGuides()
        let reopened = GuideJob(item: try XCTUnwrap(library.guides.first))
        XCTAssertEqual(reopened.items[1].mark.strokes, job.items[1].mark.strokes)
    }

    func testFullScreenSelection() {
        let s = session()
        for x in [100.0, 200, 300] { s.addPoint(CGPoint(x: x, y: 100), target: window) }
        let job = GuideJob(session: s)
        XCTAssertEqual(job.selected, 1)
        job.openFullScreen(2)
        XCTAssertTrue(job.fullScreen)
        XCTAssertEqual(job.selected, 2)
        job.next(); XCTAssertEqual(job.selected, 3)
        job.next(); XCTAssertEqual(job.selected, 1, "wraps at the end")
        job.previous(); XCTAssertEqual(job.selected, 3, "wraps at the start")
        job.select(2)
        job.closeFullScreen()
        XCTAssertFalse(job.fullScreen)
        XCTAssertEqual(job.selected, 2, "Ready keeps the still last shown")
    }
}

@MainActor
final class BrokenMic: GuideMic {
    var voice: Set<VoiceProblem> = []
    func start(_ file: URL) throws { throw CocoaError(.featureUnsupported) }
    func stop() {}
}
