import SwiftUI
import XCTest
@testable import Recorder

/// Design 021/02T–05T, light and dark, to compare with the artboards. Skipped unless RECORDER_SNAPSHOTS names an
/// output folder.
@MainActor
final class RunSnapshotTests: XCTestCase {
    let made = HandOffCardTests()
    var fake: FakeClaude!
    var out: URL!
    static let size = NSSize(width: 1000, height: 868)

    override func setUp() async throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try await made.setUp()
        fake = try FakeClaude(made.base, projects: ["shop-web", "shop-api"])
    }

    override func tearDown() async throws {
        guard out != nil else { return }
        await fake.runs.stopAll()
        try await made.tearDown()
    }

    /// The terminal draws only in a window that is on screen, so it is put behind everything for a moment.
    func shot(_ view: some View, _ name: String, _ size: NSSize = size) async throws {
        for dark in [false, true] {
            let host = NSHostingView(rootView: view.foregroundStyle(Palette.cream).background(Palette.window))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.orderBack(nil)
            try await Task.sleep(for: .seconds(0.7))
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            // `cacheDisplay` leaves out the terminal's own backing layer, so its colour goes under what was drawn.
            if let context = NSGraphicsContext(bitmapImageRep: rep) {
                context.cgContext.setBlendMode(.destinationOver)
                context.cgContext.setFillColor(NSColor(hex: dark ? 0x0B0C0E : 0xFFFFFF).cgColor)
                context.cgContext.fill(CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
                context.flushGraphics()
            }
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: out.appendingPathComponent("021-\(name)-\(dark ? "dark" : "light").png"))
            window.close()
        }
    }

    func page(_ job: ProcessingJob, _ marks: MarksModel?, paused: Bool = false) throws -> RunPage {
        RunPage(run: try XCTUnwrap(fake.runs.run(of: job.itemID)), runs: fake.runs, title: "Login flow fixes", player: PlayerModel(), marks: marks, isPaused: paused)
    }

    /// 02T, 03T and 04T's stopped terminal.
    func testTerminal() async throws {
        let job = try made.job(), runs = fake.runs, project = fake.path(1)
        let marks = try XCTUnwrap(MarksModel(dir: job.folder, size: CGSize(width: 1280, height: 800)))
        _ = await Command.run("/bin/sh", ["-c", "git init -q; echo '<Button>\n  Submit\n</Button>' > LoginForm.tsx; git add .; git -c user.name=t -c user.email=t@t commit -qm x"], in: project)
        runs.start(job.itemID, in: project, command: HandOffCard.command(job, .left([2, 3])))
        let run = try XCTUnwrap(runs.run(of: job.itemID))
        try await waitUntil("started") { !self.fake.calls.isEmpty }
        run.terminal?.view.feed(text: "\u{1b}[1mClaude Code\u{1b}[0m \u{1b}[90mv2.1.358\u{1b}[0m\r\n\r\n\u{1b}[32m●\u{1b}[0m \u{1b}[1mBash\u{1b}[0m(npm test)\r\n  └ \u{1b}[31m1 failed\u{1b}[0m, \u{1b}[34m41 passed\u{1b}[0m\r\n")
        _ = await Command.run("/bin/sh", ["-c", "echo '<Button>\n  Sign in\n</Button>' > LoginForm.tsx; printf 'a\nb\n' > useLogin.test.ts"], in: project)
        try fake.say([(run.record.session, "busy")])
        try await waitUntil("listed") { run.record.began }
        try await shot(try page(job, marks), "terminal-working")
        try fake.say([(run.record.session, "waiting")])
        try await waitUntil("waiting") { run.state == .needsInput }
        try await shot(try page(job, marks), "terminal-input")
        try fake.say([(run.record.session, "idle")])
        try await waitUntil("done") { run.state == .done }
        try await shot(try page(job, marks), "terminal-done")
        try fake.say([(run.record.session, "busy")])
        try await waitUntil("working") { run.state == .working }
        runs.stop(job.itemID)
        try await shot(try page(job, marks), "terminal-stopped")
    }

    /// 04: questions and alerts, and the sidebar rows.
    func testQuestionsAndRows() async throws {
        let launch = RunLaunch(item: "A", project: fake.path(1), command: "")
        let runs = fake.runs
        runs.find = { nil }
        runs.start("A", in: fake.path(1), command: "/recorder:last A")
        let run = try XCTUnwrap(runs.run(of: "A"))
        func row(_ title: String, _ state: RunState?) -> some View {
            SidebarRow(item: SidebarItem(id: title, kind: .recording, title: title, createdAt: .now, durationSec: 220, state: .ready, sizeBytes: 1,
                                         marks: .partial(1, of: 3), url: made.base, run: state), read: true, project: "shop-web")
        }
        let view = HStack(alignment: .top, spacing: 40) {
            VStack(spacing: 20) {
                RunQuestionCard(question: .busy(launch, other: "Settings page typo"), runs: runs)
            }
            VStack(spacing: 20) {
                RunProblemCard(problem: .notInstalled, run: run, runs: runs)
                RunProblemCard(problem: .folderGone, run: run, runs: runs)
                RunProblemCard(problem: .openElsewhere, run: run, runs: runs)
            }
            VStack(alignment: .leading, spacing: 14) {
                row("Working", .working); row("Input", .needsInput); row("Done", .done); row("Stopped", .stopped); row("No run", nil)
            }
            .frame(width: 260, alignment: .leading)
        }
        try await shot(view.padding(28), "states", NSSize(width: 1240, height: 420))
    }
}
