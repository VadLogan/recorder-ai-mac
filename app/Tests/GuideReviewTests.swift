import XCTest
@testable import Recorder

/// Spec 017: leave rules, review, What to fix written as `fix`, and the window bookkeeping.
@MainActor
extension GuideSessionTests {
    private func key(_ code: UInt16, _ char: String) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                         characters: char, charactersIgnoringModifiers: char, isARepeat: false, keyCode: code)!
    }

    private func picker(_ s: GuideSession) -> (PickerModel, Box) {
        let picker = PickerModel(screen: NSScreen.screens[0])
        picker.guide = s
        let box = Box()
        picker.finish = { box.finished = true; box.outcome = $0 }
        picker.terminate = { box.terminated = true }
        picker.saveGuide = { box.saved = $0; return Task {} }
        return (picker, box)
    }

    final class Box {
        var finished = false, terminated = false
        var outcome: PickOutcome?
        var saved: GuideSession?
    }

    func testLeavingWithoutADraftClosesAtOnce() {
        for how in [GuideLeave.video, .cancel, .quit, .targetClosed] {
            let (p, box) = picker(session())
            p.leave(how)
            XCTAssertNil(p.leaving, "\(how): no alert without marks")
            switch how {
            case .video, .targetClosed: XCTAssertNil(p.guide, "back to Video")
            case .cancel: XCTAssertTrue(box.finished)
            case .quit: XCTAssertTrue(box.terminated)
            }
        }
    }

    func testLeavingWithADraftAsksFirstAndPausesTheMic() {
        for how in [GuideLeave.video, .cancel, .quit, .targetClosed] {
            let s = session()
            let (p, box) = picker(s)
            s.addPoint(CGPoint(x: 200, y: 100), target: window)
            XCTAssertTrue(mic.running)
            p.leave(how)
            XCTAssertEqual(p.leaving, how)
            XCTAssertFalse(mic.running, "the microphone is off while the alert is open")
            XCTAssertNotNil(p.guide)
            XCTAssertFalse(box.finished || box.terminated)
            // ↵ and Esc keep guiding.
            XCTAssertTrue(p.key(key(36, "\r")))
            XCTAssertNil(p.leaving)
            p.leave(how)
            XCTAssertTrue(p.key(key(53, "\u{1b}")))
            XCTAssertNil(p.leaving)
            XCTAssertEqual(s.marks.count, 1, "keep guiding loses nothing")
            // Discard and switch.
            p.leave(how)
            p.discardAndLeave()
            switch how {
            case .video, .targetClosed: XCTAssertNil(p.guide)
            case .cancel: XCTAssertTrue(box.finished); XCTAssertNil(box.outcome)
            case .quit: XCTAssertTrue(box.terminated)
            }
        }
    }

    func testSaveThenSwitchHandsTheGuideOver() async {
        let s = session()
        let (p, box) = picker(s)
        s.addPoint(CGPoint(x: 200, y: 100), target: window)
        p.leave(.video)
        p.saveAndLeave()
        XCTAssertTrue(box.saved === s)
        XCTAssertNil(p.guide, "back to Video")
        XCTAssertNil(p.leaving)

        let s2 = session()
        let (q, box2) = picker(s2)
        s2.addPoint(CGPoint(x: 200, y: 100), target: window)
        q.leave(.quit)
        q.saveAndLeave()
        XCTAssertTrue(box2.saved === s2)
        for _ in 0..<20 where !box2.terminated { await Task.yield() }
        XCTAssertTrue(box2.terminated, "quits once saved")
    }

    func testTargetWindowClosingIsLeaving() {
        let s = session()
        let (p, _) = picker(s)
        p.mode = .window
        p.picked = ([999_999], 999_999, CGRect(x: 0, y: 0, width: 400, height: 300))
        p.watchTarget([[String: Any]]())
        XCTAssertNil(p.guide, "no draft: guiding closes at once")

        let s2 = session()
        let (q, _) = picker(s2)
        q.mode = .window
        q.picked = ([999_999], 999_999, CGRect(x: 0, y: 0, width: 400, height: 300))
        s2.addPoint(CGPoint(x: 200, y: 100), target: window)
        q.watchTarget([[String: Any]]())
        XCTAssertEqual(q.leaving, .targetClosed)
    }

    func testDoneIsNotLeavingItOpensReview() {
        let s = session()
        let (p, box) = picker(s)
        let a = s.addPoint(CGPoint(x: 200, y: 100), target: window)
        s.addPoint(CGPoint(x: 300, y: 100), target: window)
        p.hotKey()
        XCTAssertTrue(p.reviewing)
        XCTAssertNil(p.leaving)
        XCTAssertFalse(mic.running, "Done stops the microphone")
        XCTAssertFalse(box.finished, "nothing saved yet")
        p.hotKey()
        XCTAssertTrue(p.reviewing, "⌃⌥R again doesn't save behind the user's back")

        // Esc in review = Add more marks; tools are off while reviewing.
        XCTAssertTrue(p.key(key(53, "\u{1b}")))
        XCTAssertFalse(p.reviewing)
        p.done()

        // Edit words, remove a mark, save.
        p.reviewText[a.id] = "  Make it red  "
        p.delete(s.marks[1].id)
        p.saveReview()
        XCTAssertTrue(box.finished)
        guard case .guide(let saved)? = box.outcome else { return XCTFail("saved as a guide") }
        XCTAssertEqual(saved.marks.map(\.fix), ["Make it red"])
    }

    func testReviewDiscardDiscards() {
        let s = session()
        let (p, box) = picker(s)
        s.addPoint(CGPoint(x: 200, y: 100), target: window)
        p.done()
        p.discardReview()
        XCTAssertTrue(box.finished)
        XCTAssertNil(box.outcome)
    }

    // MARK: Ready window

    func testEditingFixWritesThePackageBeforeAndAfterReady() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let s = session(transcribe: { _ in "Make the cloud green" })
        s.addPoint(CGPoint(x: 200, y: 100), target: window)
        s.addPoint(CGPoint(x: 300, y: 100), target: window)
        let job = GuideJob(session: s)
        XCTAssertFalse(job.isReady)
        XCTAssertEqual(job.header, "Step 1 of 4")

        job.setFix("Make it red", of: 1)  // before ready: kept, written once saved
        await job.run(root: root)
        XCTAssertTrue(job.isReady)
        XCTAssertEqual(job.header, "Ready")
        XCTAssertEqual(job.rows.map(\.state), [.done, .done, .done, .done])
        let dir = try XCTUnwrap(job.url)
        var pkg = try GuidePackage.load(from: dir)
        XCTAssertEqual(pkg.guide.marks.map(\.fix), ["Make it red", "Make the cloud green"])
        XCTAssertEqual(pkg.guide.marks.map(\.said), ["Make the cloud green", "Make the cloud green"], "what was said is kept")
        XCTAssertTrue(job.summary.hasSuffix("2 marks · 7 words"), job.summary)

        let before = pkg.guide
        job.setFix("Green or red", of: 2)  // after ready: only `fix` of mark 2 changes
        pkg = try GuidePackage.load(from: dir)
        var expected = before
        expected.marks[1].fix = "Green or red"
        XCTAssertEqual(pkg.guide, expected)
        XCTAssertNil(job.fixError)
        job.setFix("  ", of: 2)
        XCTAssertNil(try GuidePackage.load(from: dir).guide.marks[1].fix, "an empty fix falls back to what was said")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".") }, [], "no temp file left")
        try validate(dir)
    }

    func testSaveReportsStepsInOrder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let s = session()
        s.addPoint(CGPoint(x: 200, y: 100), target: window)
        var steps: [GuideSession.Step] = []
        _ = try await s.save(root: root) { steps.append($0) }
        XCTAssertEqual(steps, [.stills, .transcript, .matching, .package])
    }

    func testAGuideSaveOpensOneWindowReused() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        let capture = CaptureController(library: library, installer: ModelInstaller(), agent: AgentMonitor(dir: library.agentDir))

        let s = session()
        s.addPoint(CGPoint(x: 200, y: 100), target: window)
        let first = GuideJob(session: s)
        capture.showGuide(first)
        let window = try XCTUnwrap(capture.afterRecording)
        XCTAssertTrue(window.guide === first)
        XCTAssertTrue(window.isVisible)
        await first.run(root: root)
        library.refresh()

        // Open Guide… on the saved guide: same window.
        library.openGuide(try XCTUnwrap(first.id))
        XCTAssertTrue(capture.afterRecording === window, "one window, reused")
        XCTAssertEqual(window.guide?.id, first.id)
        XCTAssertEqual(NSApp.windows.filter { $0 is AfterRecordingWindow }.count, 1)

        // A recording's Stop takes the window over.
        capture.showProcessing(ProcessingJob(partial: root.appendingPathComponent(".a.partial")))
        XCTAssertNil(window.guide)
        XCTAssertNotNil(window.job)
        window.close()
    }
}
