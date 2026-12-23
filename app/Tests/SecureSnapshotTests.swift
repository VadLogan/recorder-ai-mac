import SwiftUI
import XCTest
@testable import Recorder

/// Design 047 drawn to PNGs for review: every state of the Sensitive data card, and the window during a review (the video is blank).
/// Skipped unless RECORDER_SNAPSHOTS names an output folder, as `MainWindowSnapshotTests`.
@MainActor
final class SecureSnapshotTests: XCTestCase {
    nonisolated(unsafe) let screen = SecureScreenTests()
    var made: SecureJobTests { screen.made }
    var out: URL!

    override func setUp() async throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try await screen.setUp()
    }

    override func tearDown() async throws { if out != nil { try await screen.tearDown() } }

    func save(_ view: NSView, _ name: String) throws {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("\(name).png"))
    }

    /// The card as wide as in the window, at once: the job goes on.
    func card(_ dir: URL, _ name: String, small: Bool = false, viewport: CGFloat = 900) throws {
        let job = ProcessingJob(package: dir), player = PlayerModel(), run = screen.queue.job(dir.lastPathComponent)
        let texts = run?.state == .review ? SecureReview.Texts(run!.items, run!.options, job.transcript ?? []) : nil
        for (suffix, look) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let host = NSHostingView(rootView: SecureCard(job: job, player: player, queue: screen.queue, texts: texts, isSmall: small,
                                                          viewport: viewport, drawing: .constant(false))
                .frame(width: 320).padding(16).background(Palette.window).foregroundStyle(Palette.cream))
            host.appearance = NSAppearance(named: look)
            // The list is measured first, then the card is as tall as it needs.
            for _ in 0..<3 {
                host.frame.size = host.fittingSize
                host.layoutSubtreeIfNeeded()
                if run?.state == .review { RunLoop.main.run(until: .now + 0.05) }
            }
            try save(host, "047-card-\(name)-\(suffix)")
        }
    }

    func testTheCardInEveryState() async throws {
        // A long transcript, so that its check can be seen.
        let long = (0..<4000).map { TranscriptSegment(start: Double($0) / 1000, end: Double($0 + 1) / 1000, text: "This is line \($0) of a long talk about headers.") }
        let dir = try await made.recording(speech: SecureJobTests.speech + long), other = try await made.recording(), third = try await made.recording()
        screen.open()
        let queue = screen.queue
        try card(dir, "01-not-checked")
        try card(dir, "02-not-checked-small", small: true)
        let job = queue.secure(dir), next = queue.secure(other)
        try card(other, "03-waiting")
        XCTAssertEqual(next.state, .waiting)
        next.cancel()
        while job.state == .waiting || job.state == .checking && (job.total == 0 || job.done * 2 < job.total || job.found == 0) { await Task.yield() }
        XCTAssertEqual(job.state, .checking)
        try card(dir, "04-checking-frames")
        while job.state == .checking { await Task.yield() }
        XCTAssertEqual(job.state, .checkingTexts)
        try card(dir, "05-checking-transcript")
        await made.wait(job, until: .review)
        job.tick(job.items.last!.id, false)
        job.add(SecureArea(rect: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), start: 1, end: 3))
        try card(dir, "06-review")
        try card(dir, "07-review-small", small: true)

        let gate = DispatchSemaphore(value: 0)
        queue.before = { step in if step == .check { _ = gate.wait(timeout: .now() + 20) } }
        job.finish()
        while job.state == .blurring, job.done * 2 < job.total { await Task.yield() }
        try card(dir, "08-blurring")
        gate.signal()
        while job.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        try card(dir, "09-secured")

        queue.before = { _ in throw SecureJobTests.DiskFull() }
        let failing = queue.secure(other)
        await made.wait(failing, until: .review)
        failing.finish()
        while failing.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        try card(other, "10-error")
        queue.before = { _ in }

        let visible = queue.secure(third)
        await made.wait(visible, until: .review)
        for item in visible.items { visible.tick(item.id, false) }
        try card(third, "11-review-hide-nothing")
        visible.finish()
        while visible.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        try card(third, "12-nothing-hidden")
    }

    func testNothingFound() async throws {
        let dir = try await made.meeting(shared: false, me: [TranscriptSegment(start: 0, end: 1, text: "Hello there.")], others: [])
        var manifest = try MeetingManifest.load(from: dir)
        manifest.redactions = nil // the fixture's
        try PackageWriter.writeJSON(manifest, dir, "manifest")
        screen.open()
        try card(dir, "13-audio-only-not-checked")
        let job = screen.queue.secure(dir)
        await made.wait(job, until: .review)
        XCTAssertTrue(job.items.isEmpty)
        try card(dir, "14-nothing-found")
        job.finish()
        while job.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        try card(dir, "15-nothing-found-finished")
    }

    func testTheWindowInReview() async throws {
        let dir = try await made.recording()
        // A long list: a new address on every line of the talk.
        let many = (0..<24).map { TranscriptSegment(start: Double($0) / 8, end: Double($0 + 1) / 8, text: "Write to person\($0).test" + "@example.com please.") }
        let long = try await made.recording(speech: many)
        screen.open()
        for look in ["dark", "light"] {
            screen.override([Prefs.appearance: look])
            for (id, name, size) in [(dir, "20-window-review", NSSize(width: 1280, height: 1560)), (long, "21-narrow-long-list", NSSize(width: 900, height: 600))] {
                let window = try await screen.page(id, size: size)
                (window as? MainWindow)?.applyAppearance()
                let job = screen.queue.secure(id)
                await made.wait(job, until: .review)
                job.tick(job.items.first { $0.type == .phone || $0.type == .email }!.id, false)
                job.add(SecureArea(rect: CGRect(x: 0.6, y: 0.1, width: 0.25, height: 0.2), start: 1, end: 4))
                screen.nav.detail?.player.seek(3)
                try await screen.settle(1.2)
                try save(try XCTUnwrap(window.contentView?.superview), "047-\(name)-\(look)")
                let button = try screen.element(window, "Blur "), cancel = try screen.elements(window).filter { $0.label == "Cancel" }
                XCTAssertGreaterThanOrEqual(button.frame.minY, window.frame.minY, "the buttons are in view")
                XCTAssertTrue(cancel.allSatisfy { $0.frame.minY >= window.frame.minY }, "Cancel too")
                job.cancel()
                screen.nav.updateDetail()
            }
        }
    }
}
