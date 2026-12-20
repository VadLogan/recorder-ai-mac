import XCTest
@testable import Recorder

/// 039: meetings in the menu, the after-recording window and the Recordings window's lists.
@MainActor
final class MeetingMenuTests: XCTestCase {
    let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("schema/fixtures")
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("recordings"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    var recordings: URL { root.appendingPathComponent("recordings") }

    /// Copies a fixture into the library as `name` and overrides manifest fields.
    @discardableResult
    func add(_ fixture: String, _ name: String, _ changes: [String: Any] = [:]) throws -> URL {
        let dir = recordings.appendingPathComponent(name)
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent(fixture), to: dir)
        let url = dir.appendingPathComponent("manifest.json")
        var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        manifest.merge(changes) { $1 }
        try JSONSerialization.data(withJSONObject: manifest).write(to: url)
        return dir
    }

    func id(_ n: Int) -> String { "01JEMX7Q2B4C6D8E9F0G1H2JM\(n)" }
    func day(_ d: Int) -> String { "2026-12-0\(d)T10:00:00Z" }

    // MARK: Menu

    func testNoReadyItemsHidesRecent() throws {
        try add("sample-meeting", "failed", ["id": id(5), "status": "failed"])
        let library = Library(root: recordings)
        XCTAssertEqual(MenuModel.recent(library: library, agent: AgentMonitor(dir: library.agentDir, isAlive: { _ in false })), [])
    }

    /// 046: the 3 newest ready items, recordings and meetings mixed; failed and processing ones left out.
    func testRecentIsTheThreeNewestReadyItemsMixed() throws {
        for n in 1...3 { try add("sample-meeting", "m\(n)", ["id": id(n), "createdAt": day(n * 2), "title": "Meeting \(n)"]) }
        try add("sample-meeting", "failed", ["id": id(5), "createdAt": day(9), "status": "failed"])
        try add("sample-meeting", "processing", ["id": id(6), "createdAt": day(9), "status": "processing"])
        try add("sample-recording", "r", ["createdAt": day(5), "title": "Login flow fixes"])
        let library = Library(root: recordings)
        let recent = MenuModel.recent(library: library, agent: AgentMonitor(dir: library.agentDir, isAlive: { _ in false }))

        XCTAssertEqual(recent.map(\.title), ["Meeting 3", "Login flow fixes", "Meeting 2"], "newest first, kinds mixed")
        XCTAssertEqual(recent.map(\.icon), [.meeting, .marks("circle.lefthalf.filled"), .meeting], "the fixture recording has 3 marks, 1 done")
        XCTAssertEqual(recent[1].text, "Login flow fixes  0:24 · 1 of 3 done")
        XCTAssertEqual(recent.map(\.destination), [.item(id(3)), .item(library.recordings[0].id), .item(id(2))])
    }

    func testRowShowsLengthAndReadMark() throws {
        try add("sample-meeting", "m1", ["id": id(1)])
        try add("sample-meeting", "m2", ["id": id(2), "createdAt": day(9)])
        let agentDir = root.appendingPathComponent("agent")
        try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
        try #"{"id":"\#(id(1))","at":"2026-12-08T10:05:00Z","frames":3}"#
            .appending("\n").write(to: agentDir.appendingPathComponent("reads.jsonl"), atomically: true, encoding: .utf8)
        let library = Library(root: recordings)
        let agent = AgentMonitor(dir: library.agentDir, isAlive: { _ in false })

        let rows = MenuModel.recent(library: library, agent: agent).map(\.text)
        let title = "Thanks for joining. Can you share the sign-up page?"
        XCTAssertEqual(rows, ["\(title)  1:02", "\(title)  1:02 · Read"])
    }

    /// 046: the idle menu is flat, in the spec's order.
    func testMenuRowsInOrderWithNoSubmenus() throws {
        try add("sample-meeting", "m1", ["id": id(1)])
        let library = Library(root: recordings)
        let agent = AgentMonitor(dir: library.agentDir, isAlive: { _ in false })
        let recent = MenuModel.recent(library: library, agent: agent)
        XCTAssertEqual(MenuModel.rows(library: library, agent: agent, onboardingDone: false),
                       [.agent, .connect, .divider, .finishSetup, .divider, .startRecording, .caption, .divider,
                        .recentHeader, .recent(recent[0]), .page(.openRecorder), .divider, .page(.permissions), .page(.settings),
                        .divider, .quit])
        XCTAssertFalse(MenuModel.rows(library: library, agent: agent, onboardingDone: true).contains(.finishSetup))
    }

    /// 046: Open Recorder…, Permissions and Settings… open the main window at the list and at their pages.
    func testPageRowsOpenTheirDestinations() {
        XCTAssertEqual(MenuModel.Page.allCases.map(\.destination), [.list, .permissions, .settings])
        let permissions = Permissions()
        XCTAssertEqual(MenuModel.permissionsText(permissions),
                       "Permissions · \(permissions.grantedCount) of \(Permissions.Kind.allCases.count) allowed")
    }

    func testSubmenuLineSaysWhatWasSharedAndWhoseSound() throws {
        let m = try MeetingManifest.load(from: fixtures.appendingPathComponent("sample-meeting"))
        let date = shortDate(m.createdAt)
        XCTAssertEqual(m.menuMeta, "\(date) · 1:02 · Me + 2 others (Zoom) · App window")
        var one = m
        one.speakers = [.init(id: "s1", talkSec: 3)]
        XCTAssertEqual(one.people, "Me + 1 other (Zoom)")
        one.speakers = []
        XCTAssertEqual(one.people, "Me only (Zoom)")

        var all = m
        all.speakers = nil  // a meeting from before 044
        all.audio.systemApp = nil
        let shared: [(MeetingManifest.Capture.Mode, String)] = [(.audioOnly, "Audio only"), (.screen, "This screen"), (.window, "App window"), (.area, "Area")]
        for (mode, text) in shared {
            all.capture.mode = mode
            XCTAssertEqual(all.menuMeta, "\(date) · 1:02 · Me + Others · \(text)")
        }
    }

    /// 046 (03): Record next meeting's tooltip names the target the bar opens with.
    func testRecordNextMeetingTooltip() throws {
        var m = try MeetingManifest.load(from: fixtures.appendingPathComponent("sample-meeting"))
        XCTAssertEqual(m.recordNextHelp, "Opens the capture bar in Meeting, Zoom window")
        m.capture.mode = .audioOnly
        XCTAssertEqual(m.recordNextHelp, "Opens the capture bar in Meeting, Audio only")
    }

    func testCopyPromptNamesTheMeeting() throws {
        let dir = try add("sample-meeting", "m1", ["id": id(1)])
        let meeting = try XCTUnwrap(Library.scanMeetings(recordings).first)
        XCTAssertEqual(meeting.prompt, "/recorder:meeting \(id(1))")
        XCTAssertEqual(meeting.url.lastPathComponent, dir.lastPathComponent)  // Show in Finder
    }

    // MARK: After-recording window

    /// A meeting's `.partial` folder as 037 leaves it: manifest (processing) and media.
    func partialMeeting(audioOnly: Bool, app: Bool = true) throws -> URL {
        let fixture = fixtures.appendingPathComponent("sample-meeting")
        let dir = recordings.appendingPathComponent(".\(id(7)).partial")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var m = try MeetingManifest.load(from: fixture)
        m.id = id(7)
        m.status = .processing
        m.speakers = nil  // 044: written by processing
        if !app { m.audio.systemApp = nil }
        if audioOnly {
            m.capture = .init(mode: .audioOnly, displayScale: 2)
        } else {
            try FileManager.default.copyItem(at: fixture.appendingPathComponent("video.mp4"), to: dir.appendingPathComponent("video.mp4"))
        }
        try PackageWriter.writeJSON(m, dir, "manifest")
        return dir
    }

    func testWindowTextsForASharedMeeting() throws {
        let job = ProcessingJob(partial: try partialMeeting(audioOnly: false))
        XCTAssertTrue(job.isMeeting)
        XCTAssertEqual(AfterRecordingView.heading(job), "Meeting finished")
        let summary = AfterRecordingView.summary(job, marks: 0)
        XCTAssertTrue(summary.hasSuffix(" · 1:02 · Me + Others (Zoom) · App window"), summary)
        XCTAssertFalse(summary.contains("click"))
        XCTAssertEqual(AfterRecordingView.prompt(job, latestID: nil), "/recorder:meeting \(id(7))")
        XCTAssertEqual(AfterRecordingView.prompt(job, latestID: id(7)), "/recorder:meeting \(id(7))", "always named, even when latest")
        XCTAssertEqual(job.media.lastPathComponent, "video.mp4")
        XCTAssertNotNil(AfterRecordingView.framesNote(job), "waiting for frames")
        job.apply(.frames([KeyFrame(file: "frames/0001.jpg", t: 0, reason: .interval)]))
        XCTAssertNil(AfterRecordingView.framesNote(job), "the strip shows")
        XCTAssertEqual(StepsCard.header(job), "Step 2 of 5")
        job.apply(.step(.speakers))
        XCTAssertEqual(StepsCard.rows(job)[3].title, "Telling voices apart")
        XCTAssertEqual(StepsCard.rows(job).map(\.state), [.done, .done, .done, .current, .pending])
    }

    func testWindowTextsForAudioOnlyWithEveryAppsSound() throws {
        let job = ProcessingJob(partial: try partialMeeting(audioOnly: true, app: false))
        XCTAssertTrue(AfterRecordingView.summary(job, marks: 0).hasSuffix(" · Me + Others · Audio only"))
        XCTAssertEqual(AfterRecordingView.framesNote(job), "Audio only: no frames")
        job.apply(.frames([]))
        XCTAssertEqual(AfterRecordingView.framesNote(job), "Audio only: no frames")
        XCTAssertEqual(job.media.lastPathComponent, "audio.m4a")
        XCTAssertNil(job.aspect)
    }

    func testRecordingTextsUnchanged() throws {
        let fixture = fixtures.appendingPathComponent("sample-recording")
        let dir = recordings.appendingPathComponent(".partial-recording")
        try FileManager.default.copyItem(at: fixture, to: dir)
        let job = ProcessingJob(partial: dir)
        XCTAssertFalse(job.isMeeting)
        XCTAssertEqual(AfterRecordingView.heading(job), "Recording finished")
        XCTAssertTrue(AfterRecordingView.summary(job, marks: 2).contains(" clicks · 2 marks"))
        XCTAssertEqual(AfterRecordingView.prompt(job, latestID: job.id), "/recorder:last")
        XCTAssertEqual(StepsCard.header(job), "Step 2 of 5")
    }

    func testReadyMeetingShowsSpeakersAndIsListed() async throws {
        let job = ProcessingJob(partial: try partialMeeting(audioOnly: false))
        let me = TranscriptSegment(start: 5, end: 6, text: "Sure, sharing now.")
        let others = TranscriptSegment(start: 0.5, end: 4, text: "Can you share the page?")
        await job.run(meeting: { _, _ in [[me], [others]] })
        XCTAssertTrue(job.isReady, job.error ?? "")
        XCTAssertEqual(job.transcript?.map(\.speaker), ["others", "me"])
        XCTAssertEqual(job.transcript?.compactMap(\.speaker).map(Speaker.name), ["Others", "Me"])
        XCTAssertEqual(StepsCard.header(job), "Ready")
        XCTAssertEqual(Library.scanMeetings(recordings).map(\.id), [id(7)])
    }
}
