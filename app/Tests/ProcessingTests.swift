@preconcurrency import AVFoundation
import AppKit
import XCTest
@testable import Recorder

final class ProcessingTests: XCTestCase {
    let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("schema/fixtures/sample-recording")
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// What RecordingSession leaves after Stop: video, clicks, cursor and a `processing` manifest.
    func makePartial(video: URL? = nil) throws -> (dir: URL, id: String) {
        let id = ULID.make()
        let dir = root.appendingPathComponent(".\(id).partial")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["clicks.json", "cursor.json"] {
            try FileManager.default.copyItem(at: fixture.appendingPathComponent(name), to: dir.appendingPathComponent(name))
        }
        try FileManager.default.copyItem(at: video ?? fixture.appendingPathComponent("video.mp4"), to: dir.appendingPathComponent("video.mp4"))
        var manifest = try Manifest.load(from: fixture)
        manifest.id = id
        manifest.status = .processing
        manifest.title = "Untitled recording"
        manifest.counts = .init(frames: 0, clicks: 2, words: 0)
        manifest.tokenEstimate = 0
        try PackageWriter.writeJSON(manifest, dir, "manifest")
        return (dir, id)
    }

    func testPlanMergesCandidatesAndPrefersClicks() {
        let plan = KeyFrames.plan(duration: 24, clicks: [8.9, 12.4], scenes: [12.5, 30])
        XCTAssertEqual(plan.map(\.t), [0, 9.2, 10, 12.7, 20].map { $0 }, accuracy: 0.001)
        XCTAssertEqual(plan.map(\.reason), [.interval, .click, .interval, .click, .interval])
    }

    func testTitleIsFirstPhraseCutAtWordBoundary() {
        let date = Date(timeIntervalSince1970: 0)
        func seg(_ text: String) -> [TranscriptSegment] { [TranscriptSegment(start: 0, end: 1, text: text)] }
        XCTAssertEqual(PackageWriter.title(from: seg(" The sign-up form shows undefined. "), createdAt: date), "The sign-up form shows undefined")
        let long = PackageWriter.title(from: seg("Pagination skips page two in the orders table whenever the filter panel is open"), createdAt: date)
        XCTAssertEqual(long, "Pagination skips page two in the orders table whenever the")
        XCTAssertLessThanOrEqual(long.count, 60)
        XCTAssertEqual(PackageWriter.title(from: seg("the sign up form"), createdAt: date), "The sign up form")
        XCTAssertTrue(PackageWriter.title(from: [], createdAt: date).hasPrefix("Recording, "))
    }

    func testProcessesFixtureVideoIntoReadyPackage() async throws {
        let (dir, id) = try makePartial()
        let transcript = try JSONDecoder().decode([TranscriptSegment].self, from: Data(contentsOf: fixture.appendingPathComponent("transcript.json")))

        let final = try await PackageWriter.process(partial: dir, transcribe: { _, _ in transcript })

        XCTAssertEqual(final.lastPathComponent, id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        let pkg = try RecordingPackage.load(from: final)
        XCTAssertEqual(pkg.manifest.status, .ready)
        XCTAssertEqual(pkg.manifest.title, "The sign-up form shows undefined instead of an error")
        XCTAssertEqual(pkg.manifest.counts.frames, pkg.frames.count)
        XCTAssertEqual(pkg.manifest.counts.words, 44)
        XCTAssertEqual(pkg.manifest.durationSec, 24, accuracy: 0.2)
        XCTAssertEqual(pkg.frames.first?.t, 0)
        XCTAssertEqual(pkg.frames.filter { $0.reason == .click }.map(\.t), [9.2, 12.7])
        for frame in pkg.frames {
            XCTAssertTrue(FileManager.default.fileExists(atPath: final.appendingPathComponent(frame.file).path), frame.file)
        }
        let chars = transcript.reduce(0) { $0 + $1.text.count }
        XCTAssertEqual(pkg.manifest.tokenEstimate, Int((Double(pkg.frames.count) * 760 * 560 / 750 + Double(chars) / 4).rounded()))
        XCTAssertEqual(Library.scan(root).map(\.id), [id])
    }

    /// Spec 013: the window gets the key frames before transcription and the transcript before the package step.
    @MainActor
    func testJobGetsResultsBeforeThePackageIsWritten() async throws {
        let (dir, id) = try makePartial()
        let transcript = [TranscriptSegment(start: 0, end: 2, text: "Hello there")]
        let job = ProcessingJob(partial: dir)
        XCTAssertEqual(job.clicks.count, 2)
        XCTAssertEqual(job.manifest?.id, id)

        var seen: [(PackageWriter.Event, frames: Bool, transcript: Bool)] = []
        let final = try await PackageWriter.process(partial: dir, transcribe: { _, _ in transcript }) { event in
            job.apply(event)
            seen.append((event, job.frames != nil, job.transcript != nil))
        }

        let steps = seen.compactMap { e -> (PackageWriter.Step, Bool, Bool)? in
            if case .step(let s) = e.0 { (s, e.frames, e.transcript) } else { nil }
        }
        XCTAssertEqual(steps.map(\.0), [.frames, .transcript, .matching, .package])
        XCTAssertEqual(steps.map(\.1), [false, true, true, true], "frames arrive before the transcript step")
        XCTAssertEqual(steps.map(\.2), [false, false, true, true], "transcript arrives before the matching step")
        XCTAssertEqual(job.transcript, transcript)
        XCTAssertEqual(job.frames, try RecordingPackage.load(from: final).frames)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(job.frames![0].file).path) == false,
                      "partial folder is gone after the rename")
    }

    @MainActor
    func testJobRunEndsWithFinalURL() async throws {
        let (dir, id) = try makePartial()
        let job = ProcessingJob(partial: dir)
        XCTAssertEqual(job.folder, dir)
        await job.run(transcribe: { _, _ in [] })
        XCTAssertTrue(job.isReady)
        XCTAssertEqual(job.folder, root.appendingPathComponent(id, isDirectory: true))
        XCTAssertEqual(job.manifest?.status, .ready)
        XCTAssertEqual(job.transcript, [])

        let (dir2, id2) = try makePartial()
        let failed = ProcessingJob(partial: dir2)
        struct Boom: Error {}
        await failed.run(transcribe: { _, _ in throw Boom() })
        XCTAssertFalse(failed.isReady)
        XCTAssertNotNil(failed.error)
        XCTAssertEqual(failed.url?.lastPathComponent, id2)
        XCTAssertNotNil(failed.frames, "frames picked before the failure stay visible")
    }

    /// 033: marks made while recording are matched to words and written per 032; the package validates.
    @MainActor
    func testPackageWithMarksValidates() async throws {
        let (dir, _) = try makePartial()
        let transcript = try JSONDecoder().decode([TranscriptSegment].self, from: Data(contentsOf: fixture.appendingPathComponent("transcript.json")))
        let marks = RecordingMarks()
        marks.click(Click(t: 8.9, x: 380, y: 310, button: .left), onOwnWindow: false)   // nothing said: kept without words (042)
        marks.click(Click(t: 12.4, x: 300, y: 172, button: .left), onOwnWindow: false)  // said: "Right here…"
        marks.addDrawing([CGPoint(x: 210, y: 400), CGPoint(x: 410, y: 384), CGPoint(x: 300, y: 420)], t: 15.6)
        let job = ProcessingJob(partial: dir, marks: marks.marks)
        await job.run(transcribe: { _, _ in transcript })
        XCTAssertTrue(job.isReady, job.error ?? "")
        let final = try XCTUnwrap(job.url)
        let pkg = try RecordingPackage.load(from: final)
        XCTAssertEqual(pkg.marks.map(\.n), [1, 2, 3])
        XCTAssertEqual(pkg.marks.map(\.type), [.click, .click, .drawing])
        XCTAssertEqual(pkg.marks[1].said, "Right here, under the button, it just says undefined.")
        XCTAssertEqual([pkg.marks[0].said, pkg.marks[0].fix], ["", ""])
        XCTAssertNil(pkg.marks[0].typed)
        XCTAssertEqual(pkg.marks[2].path, "strokes/3.json")
        XCTAssertEqual(pkg.manifest.counts.marks, 3)
        XCTAssertEqual(job.keptMarks, 3)
        XCTAssertEqual(StepsCard.marksDetail(job), "3 marks")
        let chars = transcript.reduce(0) { $0 + $1.text.count }
        XCTAssertEqual(pkg.manifest.tokenEstimate, Int((Double(pkg.frames.count + 3) * 760 * 560 / 750 + Double(chars) / 4).rounded()),
                       "the estimate counts the stills")
        let still = try XCTUnwrap(NSImage(contentsOf: final.appendingPathComponent("stills/1.jpg")))
        XCTAssertEqual(still.representations.first?.pixelsWide, 760)
        try validate(final)
    }

    @MainActor
    func testMarkWithOnlyFillerSurvivesStopWithoutWords() async throws {
        let (dir, _) = try makePartial()
        let marks = RecordingMarks()
        marks.click(Click(t: 8.9, x: 380, y: 310, button: .left), onOwnWindow: false)
        let job = ProcessingJob(partial: dir, marks: marks.marks)
        await job.run(transcribe: { _, _ in [TranscriptSegment(start: 10, end: 11, text: "Thanks for watching!")] })
        let final = try XCTUnwrap(job.url)
        let pkg = try RecordingPackage.load(from: final)
        XCTAssertEqual(pkg.marks.map(\.n), [1])
        XCTAssertEqual([pkg.marks[0].said, pkg.marks[0].fix], ["", ""], "filler is blanked, the mark is kept")
        XCTAssertNil(pkg.marks[0].typed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: final.appendingPathComponent("stills/1.jpg").path))
        XCTAssertEqual(pkg.manifest.counts.marks, 1)
        XCTAssertEqual(StepsCard.marksDetail(job), "1 mark")
        try validate(final)
    }

    /// `python3 schema/validate.py <package>` passes.
    func validate(_ pkg: URL) throws {
        let p = Process()
        let script = fixture.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("validate.py").path
        // validate.py needs jsonschema; uv brings it along when the system Python lacks it.
        if let uv = ["/opt/homebrew/bin/uv", "/usr/local/bin/uv"].first(where: FileManager.default.isExecutableFile) {
            p.executableURL = URL(fileURLWithPath: uv)
            p.arguments = ["run", "-q", "--with", "jsonschema", "python3", script, pkg.path]
        } else {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["python3", script, pkg.path]
        }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(p.terminationStatus, 0, text)
    }

    func testFailureMarksPackageFailedAndStillRenames() async throws {
        let (dir, id) = try makePartial()
        struct Boom: Error {}
        do {
            _ = try await PackageWriter.process(partial: dir, transcribe: { _, _ in throw Boom() })
            XCTFail("expected an error")
        } catch is Boom {}
        let manifest = try Manifest.load(from: root.appendingPathComponent(id))
        XCTAssertEqual(manifest.status, .failed)
        XCTAssertEqual(Library.scan(root).map(\.manifest.status), [.failed])
    }

    /// Real WhisperKit on spoken audio. Downloads base.en (~140 MB) the first time.
    /// Run with: TEST_RUNNER_RECORDER_E2E=1 xcodebuild test …
    @MainActor
    func testEndToEndTranscribesSpeech() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RECORDER_E2E"] == "1", "set RECORDER_E2E=1")
        let speech = root.appendingPathComponent("speech.aiff")
        let say = try Process.run(URL(fileURLWithPath: "/usr/bin/say"), arguments: ["-o", speech.path, "The sign-up form shows undefined instead of an error."])
        say.waitUntilExit()

        // Fixture video + spoken audio → one mp4, like SCRecordingOutput writes.
        let composition = AVMutableComposition()
        let video = AVURLAsset(url: fixture.appendingPathComponent("video.mp4"))
        let audio = AVURLAsset(url: speech)
        let range = CMTimeRange(start: .zero, duration: try await video.load(.duration))
        let audioRange = CMTimeRange(start: .zero, duration: min(try await audio.load(.duration), range.duration))
        try composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
            .insertTimeRange(range, of: try await video.loadTracks(withMediaType: .video)[0], at: .zero)
        try composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
            .insertTimeRange(audioRange, of: try await audio.loadTracks(withMediaType: .audio)[0], at: .zero)
        let mp4 = root.appendingPathComponent("with-speech.mp4")
        try await AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality)!.export(to: mp4, as: .mp4)

        let (dir, _) = try makePartial(video: mp4)
        let installer = ModelInstaller()
        let final = try await PackageWriter.process(partial: dir, transcribe: { video, settings in
            let folder = try await installer.ensure(settings.model)
            return try await Transcriber.transcribe(audio: video, modelFolder: folder, language: settings.language)
        })

        let pkg = try RecordingPackage.load(from: final)
        let text = pkg.transcript.map(\.text).joined(separator: " ").lowercased()
        XCTAssertTrue(text.contains("undefined"), text)
        XCTAssertEqual(pkg.manifest.status, .ready)
        XCTAssertGreaterThan(pkg.manifest.counts.words, 5)
        // RECORDER_E2E_OUT=<dir> keeps the package, e.g. for schema/validate.py.
        if let out = ProcessInfo.processInfo.environment["RECORDER_E2E_OUT"] {
            try FileManager.default.copyItem(at: final, to: URL(fileURLWithPath: out).appendingPathComponent(final.lastPathComponent))
        }
    }
}

private func XCTAssertEqual(_ a: [Double], _ b: [Double], accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}

/// Spec 013, moved to 046: one main window; a Stop selects the new item, a second Stop the newer one.
@MainActor
final class AfterRecordingWindowTests: XCTestCase {
    func testStopSelectsTheNewItemInOneWindow() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        let capture = CaptureController(library: library, installer: ModelInstaller(), agent: AgentMonitor(dir: library.agentDir))
        XCTAssertNil(capture.main)

        let first = ProcessingJob(partial: root.appendingPathComponent(".a.partial"))
        capture.showProcessing(first)
        let window = try XCTUnwrap(capture.main)
        XCTAssertEqual(capture.nav.destination, .item("a"))
        XCTAssertTrue(capture.nav.detail?.job === first)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.title, "Recorder AI")
        XCTAssertEqual(window.sharingType, .none, "left out of screen capture")

        let second = ProcessingJob(partial: root.appendingPathComponent(".b.partial"))
        capture.showProcessing(second)
        XCTAssertTrue(capture.main === window, "one window, reused")
        XCTAssertEqual(capture.nav.destination, .item("b"), "the newer item is selected")
        XCTAssertTrue(capture.nav.detail?.job === second)
        XCTAssertEqual(capture.jobs.map(\.itemID), ["b", "a"], "the older one keeps processing in the list")
        XCTAssertEqual(NSApp.windows.filter { $0 is MainWindow }.count, 1)

        // The menu's places open the same window.
        capture.showMain(.settings)
        XCTAssertTrue(capture.main === window)
        XCTAssertEqual(capture.nav.destination, .settings)
        XCTAssertNil(capture.nav.detail)

        XCTAssertTrue(window.hideForRecording())
        XCTAssertFalse(window.isVisible)
        window.close()
    }

    /// A finished package gets a done job built from it: ready, with its frames and transcript.
    func testFinishedItemGetsADoneJob() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("schema/fixtures/sample-recording")
        let job = ProcessingJob(package: fixture)
        XCTAssertTrue(job.isReady)
        XCTAssertNotNil(job.frames)
        XCTAssertNotNil(job.transcript)
        XCTAssertEqual(job.itemID, job.id)
        XCTAssertEqual(StepsCard.header(job), "Ready")
        XCTAssertEqual(AfterRecordingView.readyNote(job, read: false), "5 of 5 steps")
        XCTAssertEqual(AfterRecordingView.readyNote(job, read: true), "Read by the agent")
    }

    /// B-040: the window shows at Stop, before the capture is finalized, with "Finishing the recording" running;
    /// a failed finalize is shown on that step instead of an alert over nothing.
    func testWindowShowsBeforeTheCaptureIsFinalized() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        let capture = CaptureController(library: library, installer: ModelInstaller(), agent: AgentMonitor(dir: library.agentDir))
        let job = ProcessingJob(partial: root.appendingPathComponent(".a.partial"), finishing: true)
        var resume: CheckedContinuation<URL, Error>?
        capture.finish(job) { try await withCheckedThrowingContinuation { resume = $0 } }

        let window = try XCTUnwrap(capture.main, "shown before stop() returns")
        defer { window.close() }
        XCTAssertTrue(capture.nav.detail?.job === job)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(StepsCard.rows(job).map(\.state), [.current, .pending, .pending, .pending, .pending])
        XCTAssertEqual(StepsCard.rows(job)[0].detail, "Finishing the recording")
        XCTAssertEqual(StepsCard.header(job), "Step 1 of 5")

        while resume == nil { await Task.yield() }
        resume?.resume(throwing: CaptureError.notFound("finished video file"))
        for _ in 0..<1000 where job.error == nil { await Task.yield() }
        XCTAssertEqual(StepsCard.rows(job).map(\.state), [.failed, .pending, .pending, .pending, .pending])
        XCTAssertTrue(try XCTUnwrap(job.error).hasPrefix("The recording didn't finish cleanly: "))
        XCTAssertEqual(StepsCard.header(job), "Failed")
    }

    /// B-040: a meeting is a meeting from Stop, before its manifest exists; once finalized, key frames run next.
    func testMeetingFinishingStep() {
        let job = ProcessingJob(partial: URL(fileURLWithPath: "/nonexistent/.m.partial"), finishing: true, meeting: true)
        XCTAssertTrue(job.isMeeting)
        XCTAssertEqual(StepsCard.rows(job)[0].title, "Meeting saved")
        XCTAssertEqual(StepsCard.rows(job)[0].detail, "Finishing the meeting")
        XCTAssertEqual(StepsCard.rows(job).map(\.state), [.current, .pending, .pending, .pending, .pending])
        job.finished()
        XCTAssertFalse(job.isFinishing)
        XCTAssertEqual(StepsCard.rows(job).map(\.state), [.done, .current, .pending, .pending, .pending])
        XCTAssertEqual(StepsCard.header(job), "Step 2 of 5")
    }

    /// B-027: after Stop the window joins the active Space, a full-screen app's included, and still enters its own full screen.
    func testWindowJoinsActiveSpaceAndKeepsItsFullScreen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        let capture = CaptureController(library: library, installer: ModelInstaller(), agent: AgentMonitor(dir: library.agentDir))
        capture.showProcessing(ProcessingJob(partial: root.appendingPathComponent(".a.partial")))
        let window = try XCTUnwrap(capture.main)
        defer { window.close() }
        XCTAssertEqual(window.collectionBehavior, [.moveToActiveSpace, .fullScreenAuxiliary], "over the full-screen app")

        let entered = expectation(forNotification: NSWindow.didEnterFullScreenNotification, object: window)
        window.toggleFullScreen(nil)
        wait(for: [entered], timeout: 10)
        XCTAssertTrue(window.styleMask.contains(.fullScreen), "its own full screen still works")
        XCTAssertEqual(window.collectionBehavior, [.fullScreenPrimary])

        let exited = expectation(forNotification: NSWindow.didExitFullScreenNotification, object: window)
        window.toggleFullScreen(nil)
        wait(for: [exited], timeout: 10)
        XCTAssertEqual(window.collectionBehavior, [.moveToActiveSpace, .fullScreenAuxiliary], "back to joining the active Space")
    }

    /// The `.partial` folder is renamed when processing finishes: same video, new path, same position.
    func testPlayerSwitchesToFinalURLAtSamePosition() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("schema/fixtures/sample-recording/video.mp4")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let partial = dir.appendingPathComponent("partial.mp4"), final = dir.appendingPathComponent("final.mp4")
        try FileManager.default.copyItem(at: fixture, to: partial)
        try FileManager.default.copyItem(at: fixture, to: final)

        let player = PlayerModel()
        player.load(partial)
        player.seek(7.5)
        player.replace(with: final)

        XCTAssertEqual(player.url, final)
        XCTAssertEqual(player.time, 7.5)
        XCTAssertFalse(player.isPlaying)
        player.unload()
    }

    func testStepsFollowThePipeline() throws {
        let job = ProcessingJob(partial: URL(fileURLWithPath: "/nonexistent/.x.partial"))
        XCTAssertEqual(StepsCard.rows(job).map(\.state), [.done, .current, .pending, .pending, .pending])
        XCTAssertEqual(StepsCard.header(job), "Step 2 of 5")
        job.apply(.step(.frames))
        job.apply(.frames([KeyFrame(file: "frames/0001.jpg", t: 0, reason: .interval), KeyFrame(file: "frames/0002.jpg", t: 1, reason: .click)]))
        job.apply(.step(.transcript))
        XCTAssertEqual(StepsCard.rows(job).map(\.state), [.done, .done, .current, .pending, .pending])
        XCTAssertEqual(StepsCard.rows(job)[1].detail, "2 frames around your clicks")
        XCTAssertEqual(StepsCard.header(job), "Step 3 of 5")
        job.apply(.transcript([TranscriptSegment(start: 0, end: 1, text: "two words")]))
        job.apply(.step(.matching))
        XCTAssertEqual(StepsCard.rows(job)[3].title, "Matching words to marks")
        XCTAssertEqual(StepsCard.header(job), "Step 4 of 5")
        job.apply(.step(.package))
        XCTAssertEqual(StepsCard.rows(job)[2].detail, "2 words")
        XCTAssertEqual(StepsCard.rows(job)[3].detail, "No marks")
        XCTAssertEqual(StepsCard.header(job), "Step 5 of 5")
        XCTAssertEqual(FrameStrip.clickNumbers([KeyFrame(file: "", t: 0, reason: .interval), KeyFrame(file: "", t: 1, reason: .click),
                                                KeyFrame(file: "", t: 2, reason: .scene), KeyFrame(file: "", t: 3, reason: .click)]),
                       [nil, 1, nil, 2])
    }

    func testFailedStepIsRedWithTheError() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let job = ProcessingJob(partial: dir)  // no manifest: process fails at once
        await job.run(transcribe: { _, _ in [] })
        XCTAssertEqual(StepsCard.header(job), "Failed")
        let rows = StepsCard.rows(job)
        XCTAssertEqual(rows.map(\.state), [.done, .failed, .pending, .pending, .pending])
        XCTAssertEqual(rows[1].detail, job.error)
        XCTAssertFalse(job.isReady)
    }
}
