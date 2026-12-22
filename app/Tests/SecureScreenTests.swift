@preconcurrency import AVFoundation
import AVKit
import SwiftUI
import XCTest
@testable import Recorder

/// 047: the main window around a Make Secure run, on the generated recordings of `SecureJobTests`.
@MainActor
final class SecureScreenTests: XCTestCase {
    nonisolated(unsafe) let made = SecureJobTests()
    var capture: CaptureController!
    var nav: MainNav { capture.nav }
    var queue: SecureQueue { capture.secure }

    override func setUp() async throws { try await made.setUp() }
    override func tearDown() async throws {
        capture?.main?.close()
        capture = nil
        try await made.tearDown()
    }

    /// The app's own wiring over the test's recordings.
    func open() {
        let library = Library(root: made.recordings)
        capture = CaptureController(library: library, installer: ModelInstaller(), agent: AgentMonitor(dir: made.root.appendingPathComponent("agent")))
    }

    var rows: [SidebarItem] {
        SidebarModel.sections(SidebarModel.items(recordings: queue.recordings, meetings: queue.meetings, jobs: capture.jobs, securing: queue.jobs)).flatMap(\.items)
    }

    // MARK: Navigation

    func testTheItemStaysOpenAndListedWhileItIsSecured() async throws {
        let older = try await made.recording(), dir = try await made.recording()
        var manifest = try Manifest.load(from: older)
        manifest.createdAt -= 60
        try PackageWriter.writeJSON(manifest, older, "manifest")
        open()
        let id = dir.lastPathComponent, before = rows.map(\.id)
        nav.destination = .item(id)
        let detail = try XCTUnwrap(nav.detail)
        detail.player.seek(2)
        let job = queue.secure(dir)
        XCTAssertFalse(capture.secure.library.recordings.contains { $0.id == id }, "the library leaves it out")
        nav.updateDetail() // as the window does when the library changes
        XCTAssertTrue(nav.detail === detail, "the same page, player included")
        XCTAssertEqual(rows.map(\.id), before, "in its place")
        XCTAssertEqual(rows.filter { $0.secure != nil }.map(\.id), [id])

        nav.destination = .settings
        nav.destination = .item(id)
        XCTAssertEqual(nav.detail?.id, id, "opened again from the list")
        XCTAssertEqual(nav.kindOf(id), .recording)
        nav.destination = .list
        XCTAssertEqual(nav.selectedID, id, "Open Recorder… keeps it")

        await made.wait(job, until: .review)
        nav.destination = .item(older.lastPathComponent)
        nav.destination = .item(id)
        let open = try XCTUnwrap(nav.detail)
        open.player.seek(1.5)
        job.cancel()
        nav.updateDetail()
        XCTAssertTrue(nav.detail === open, "Cancel changed nothing, so the player stays where it is")
        XCTAssertEqual(rows.map(\.id), before)
        XCTAssertTrue(rows.allSatisfy { $0.secure == nil })
    }

    func testASecuredMeetingStaysInItsSection() async throws {
        let dir = try await made.meeting(shared: true, me: SecureJobTests.speech, others: [])
        open()
        nav.destination = .item(dir.lastPathComponent)
        let job = queue.secure(dir)
        nav.updateDetail()
        XCTAssertEqual(nav.detail?.id, dir.lastPathComponent)
        XCTAssertEqual(nav.kindOf(dir.lastPathComponent), .meeting)
        XCTAssertEqual(rows.map(\.kind), [.meeting])
        await made.wait(job, until: .review)
        job.cancel()
    }

    // MARK: What is locked

    func testNothingElseChangesTheRecordingWhileItIsSecured() async throws {
        let dir = try await made.recording(), other = try await made.recording()
        open()
        let id = dir.lastPathComponent
        nav.trashItem = { _ in XCTFail("deleted"); throw CocoaError(.fileWriteUnknown) }
        nav.destination = .item(id)
        let marks = try XCTUnwrap(MarksModel(dir: dir, size: SecureJobTests.small))
        nav.pick(try XCTUnwrap(rows.first { $0.id == id })) // picked before Make Secure, deleted after it
        let job = queue.secure(dir)
        XCTAssertTrue(job.isLocked)
        let locked = try made.contents(dir)

        nav.confirmDelete(rows)
        XCTAssertEqual(nav.lastTrashed, [], "Move to Trash on an older pick")
        let row = try XCTUnwrap(rows.first { $0.id == id }), section = SidebarModel.sections(rows)[0]
        nav.pick(row)
        XCTAssertEqual(nav.picked, [], "its checkbox, ⌘-click")
        nav.askDelete(open: row)
        XCTAssertFalse(nav.confirming, "the Delete key")
        nav.pickRange(to: row, in: rows)
        XCTAssertFalse(nav.picked.contains(id), "⇧-click")
        nav.pickAll(section)
        XCTAssertEqual(nav.picked, [other.lastPathComponent], "All recordings")
        XCTAssertEqual(nav.pickState(section).text, "1 of 1")
        nav.trash([row], list: rows)
        XCTAssertEqual(nav.lastTrashed, [], "Delete in the page")

        XCTAssertThrowsError(try capture.secure.library.rename(at: dir, to: "New"))
        marks.setFix("New", of: 1)
        XCTAssertNotNil(marks.error)
        marks.toggleDone(1)
        XCTAssertNotNil(marks.error)
        XCTAssertFalse(marks.isDone(1))
        XCTAssertEqual(try made.contents(dir), locked, "not a byte")

        await made.wait(job, until: .review)
        XCTAssertTrue(job.isLocked, "in the review too")
        job.cancel()
        XCTAssertFalse(job.isLocked)
        try capture.secure.library.rename(at: dir, to: "New")
        marks.toggleDone(1)
        XCTAssertNil(marks.error)
        XCTAssertEqual(capture.secure.library.recordings.first { $0.id == id }?.manifest.title, "New")
        nav.pick(try XCTUnwrap(rows.first { $0.id == id }))
        XCTAssertTrue(nav.picked.contains(id))
    }

    func testASpeakerCantBeRenamedWhileTheMeetingIsSecured() async throws {
        let dir = try await made.meeting(shared: false, me: SecureJobTests.speech, others: [])
        open()
        let job = queue.secure(dir)
        XCTAssertThrowsError(try MeetingManifest.rename(speaker: "s1", to: "Bo", in: dir))
        await made.wait(job, until: .review)
        job.cancel()
        XCTAssertNoThrow(try MeetingManifest.rename(speaker: "s1", to: "Bo", in: dir))
    }

    // MARK: After Finish

    func picture(_ player: AVPlayer, at t: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: try XCTUnwrap(player.currentItem?.asset))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
    }

    func testThePageShowsTheNewFilesAfterFinish() async throws {
        let dir = try await made.recording()
        open()
        nav.destination = .item(dir.lastPathComponent)
        let old = try XCTUnwrap(nav.detail), place = SecureJobTests.keyPlace
        let shown = try await picture(old.player.player, at: 3)
        XCTAssertGreaterThan(made.spread(shown, place), 30)
        XCTAssertTrue(old.job.transcript!.contains { $0.text.contains(SecureJobTests.password) })
        let job = queue.secure(dir)
        await made.wait(job, until: .review)
        job.finish()
        while job.isRunning { try await Task.sleep(for: .milliseconds(5)) }
        guard case .secured = job.state else { return XCTFail("\(job.state)") }

        let new = try XCTUnwrap(nav.detail)
        XCTAssertFalse(new === old)
        XCTAssertNotEqual(new.token, old.token, "a new page, with nothing kept from the old one")
        XCTAssertFalse(new.player.player.currentItem === old.player.player.currentItem)
        let hidden = try await picture(new.player.player, at: 3)
        XCTAssertLessThan(made.spread(hidden, place), 15, "the player")
        XCTAssertFalse(new.job.transcript!.contains { $0.text.contains(SecureJobTests.password) }, "the transcript")
        XCTAssertFalse(rows.contains { $0.secure != nil })
        // What the strip and the marks load, from the paths they already loaded once.
        let frames = try XCTUnwrap(new.job.frames)
        for f in frames where f.t > 2 {
            let image = try XCTUnwrap(NSImage(contentsOf: new.job.folder.appendingPathComponent(f.file))?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            XCTAssertLessThan(made.spread(image, place), 15, f.file)
        }
        let still = await MarksModel(dir: dir, size: SecureJobTests.small)!.items[0].still.load()
        XCTAssertLessThan(made.spread(try XCTUnwrap(still), place), 15)
        XCTAssertGreaterThan(queue.redactions(dir)?.count ?? 0, 0)
    }

    func testAnItemProcessedInThisRunIsReadAgainAfterFinish() async throws {
        let dir = try await made.recording()
        open()
        let live = ProcessingJob(package: dir) // stands in for a finished job of a Stop
        capture.showProcessing(live)
        nav.updateDetail() // the library has it already, unlike after a real Stop
        XCTAssertTrue(nav.detail?.job === live)
        let job = queue.secure(dir)
        XCTAssertEqual(rows.map(\.id), [dir.lastPathComponent], "once")
        await made.wait(job, until: .review)
        job.finish()
        while job.isRunning { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(nav.detail?.job === live)
        XCTAssertFalse(nav.detail!.job.transcript!.contains { $0.text.contains(SecureJobTests.password) })
    }
}
