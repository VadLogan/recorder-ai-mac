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

    /// The tests run in the app, with the preferences of the Recorder on this Mac: these are put back, the rest isn't touched.
    static let kept = [MainNav.openKey, MainNav.collapsedKey, "NSWindow Frame \(MainWindow.frameName)"]
    var saved: [String: Any] = [:]
    static let assistive = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")

    override func setUp() async throws {
        try await made.setUp()
        for key in Self.kept { saved[key] = UserDefaults.standard.object(forKey: key) }
        override([:])
    }

    /// Read before the saved preferences, and never saved. Settings › Privacy at its defaults, whatever this Mac has.
    func override(_ more: [String: Any]) {
        UserDefaults.standard.setVolatileDomain([Prefs.afterFramesOpen: true, Prefs.afterTranscriptOpen: true, Prefs.privacy: PrivacySettings().rawValue].merging(more) { $1 }, forName: UserDefaults.argumentDomain)
    }

    override func tearDown() async throws {
        UserDefaults.standard.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
        NSApp.accessibilitySetValue(false, forAttribute: Self.assistive) // it changes how every window moves
        for key in Self.kept { UserDefaults.standard.set(saved[key], forKey: key) }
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

    // MARK: The page itself, through accessibility and the mouse

    struct Element { let role: NSAccessibility.Role?, label: String, value: String, enabled: Bool, frame: NSRect, object: NSObject }

    func elements(_ window: NSWindow) -> [Element] {
        var out: [Element] = [], seen = Set<ObjectIdentifier>()
        // Dynamic calls: SwiftUI's elements answer them without declaring the protocol.
        func walk(_ any: Any) {
            guard let o = any as? NSObject, seen.insert(ObjectIdentifier(o)).inserted else { return }
            let e = o as AnyObject
            if o.responds(to: #selector(NSView.accessibilityRole)) {
                let label = [e.accessibilityLabel?(), e.accessibilityTitle?()].compactMap { $0 ?? nil }.first { !$0.isEmpty } ?? ""
                let value: Any? = o.responds(to: Selector(("accessibilityValue"))) ? o.perform(Selector(("accessibilityValue")))?.takeUnretainedValue() : nil
                out.append(Element(role: e.accessibilityRole?() ?? nil, label: label, value: value.map { "\($0)" } ?? "",
                                   enabled: e.isAccessibilityEnabled?() ?? false, frame: e.accessibilityFrame?() ?? .zero, object: o))
                for child in (e.accessibilityChildren?() ?? nil) ?? [] { walk(child) }
            }
            for child in (o as? NSView)?.subviews ?? [] { walk(child) }
        }
        walk(window.contentView!)
        return out
    }

    func settle(_ seconds: Double = 0.4) async throws { try await Task.sleep(for: .seconds(seconds)) }

    func page(_ dir: URL, size: NSSize = NSSize(width: 1280, height: 900)) async throws -> NSWindow {
        // SwiftUI makes its elements only once something like VoiceOver asks for them.
        NSApp.accessibilitySetValue(true, forAttribute: Self.assistive)
        let window = capture.mainWindow() // not shown, and its size isn't remembered
        window.setFrameAutosaveName("")
        nav.destination = .item(dir.lastPathComponent)
        window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
        try await settle(1)
        return window
    }

    func element(_ window: NSWindow, _ label: String, line: UInt = #line) throws -> Element {
        try XCTUnwrap(elements(window).first { $0.label.hasPrefix(label) }, "no \(label.prefix(20))", line: line)
    }

    func press(_ window: NSWindow, _ label: String, line: UInt = #line) async throws {
        let e = try element(window, label, line: line)
        XCTAssertTrue(e.enabled, "\(label.prefix(20)) is disabled", line: line)
        _ = (e.object as AnyObject).accessibilityPerformPress?()
        try await settle()
    }

    func shows(_ window: NSWindow, _ text: String) -> Bool { elements(window).contains { $0.label.contains(text) || $0.value.contains(text) } }

    func testNothingCanBeChangedOrHandedOverOnThePageWhileItIsSecured() async throws {
        let dir = try await made.recording()
        open()
        let window = try await page(dir)
        let locked = ["Title", "Delete", "Copy /recorder:last 1", "Copy /recorder:last", "What to fix, mark 1", "Mark 1 as done",
                      "Mark 1 · ", "Mark 2, To do", "Copy Prompt for What’s Left", "Copy Prompt for All Marks"]
        func check(_ enabled: Bool, _ when: String) throws {
            let all = elements(window)
            for label in locked {
                let found = all.filter { $0.label.hasPrefix(label) && $0.role != .staticText }
                XCTAssertFalse(found.isEmpty, "no \(label) \(when)")
                XCTAssertTrue(found.allSatisfy { $0.enabled == enabled }, "\(label) \(when)")
            }
            XCTAssertTrue(try element(window, "Play recording").enabled, "watching is fine")
        }
        try check(true, "before")
        let gate = DispatchSemaphore(value: 0) // holds the blurring, which runs off the main thread
        queue.before = { step in if step == .video { _ = gate.wait(timeout: .now() + 20) } }
        try await press(window, "Make Secure")
        let job = try XCTUnwrap(queue.job(dir.lastPathComponent))
        await made.wait(job, until: .review)
        try await settle()
        try check(false, "in the review")
        XCTAssertTrue(shows(window, "Paused: Claude can’t open this recording until you finish or cancel."))
        XCTAssertTrue(shows(window, "Review needed"), "the sidebar row")
        XCTAssertFalse(elements(window).contains { $0.label.contains(SecureJobTests.password) && $0.role == .button && $0.label.hasPrefix("0:") }, "read out")
        try await press(window, "Blur ")
        XCTAssertEqual(job.state, .blurring)
        try check(false, "while blurring")
        XCTAssertTrue(shows(window, "Blurring for good"))
        XCTAssertTrue(shows(window, "Blurring \(job.done) of \(job.total)"), "the sidebar row")
        XCTAssertFalse(elements(window).contains { $0.label.hasPrefix("Key frame at") && $0.label.hasSuffix(" found") }, "no results any more")
        gate.signal()
        while job.isRunning { try await settle(0.02) }
        try await settle(1)
        guard case .secured(let hidden) = job.state else { return XCTFail("\(job.state)") }
        XCTAssertTrue(shows(window, "Secured · \(hidden) hidden"))
        try check(true, "after")
        XCTAssertFalse(shows(window, SecureJobTests.password))
    }

    func testProgressIsToldInTheSameWordsEverywhere() async throws {
        let dir = try await made.recording(), other = try await made.recording()
        open()
        let window = try await page(other)
        let job = queue.secure(dir), next = queue.secure(other)
        var told = Set<String>()
        try await settle(0.1)
        if next.state == .waiting {
            XCTAssertTrue(shows(window, "Waiting for the other check to finish"))
            XCTAssertEqual(SecureReview.status(next), "Waiting")
        }
        while [.waiting, .checking, .checkingTexts].contains(job.state) {
            told.insert(SecureReview.status(job))
            if job.state == .checking, job.total > 0 {
                XCTAssertEqual(SecureReview.status(job), "Checking \(job.done) of \(job.total)")
                XCTAssertEqual(SecureReview.line(job), "Frame \(job.done) of \(job.total)")
                XCTAssertEqual(SecureReview.fraction(job), Double(job.done) / Double(job.total), accuracy: 0.0001)
                XCTAssertEqual(SecureReview.found(job), job.found == 0 ? "Nothing found so far" : "\(job.found) found so far")
            }
            try await settle(0.01)
        }
        XCTAssertGreaterThan(told.count, 2)
        XCTAssertEqual(SecureReview.status(job), "Review needed")
        next.cancel()
        job.cancel()
    }

    // MARK: Settings › Privacy

    func testTheButtonsUseTheSettingsAsTheyAreWhenPressed() async throws {
        let dir = try await made.recording()
        open()
        func set(_ settings: PrivacySettings) { override([Prefs.privacy: settings.rawValue]) }
        set(PrivacySettings(off: [.email, .phone]))
        let window = try await page(dir)
        set(PrivacySettings(off: [.phone])) // changed while the page is open
        try await press(window, "Make Secure")
        let job = try XCTUnwrap(queue.job(dir.lastPathComponent))
        set(PrivacySettings(off: [.key, .env, .email], cover: .solid)) // too late for this one
        await made.wait(job, until: .review)
        XCTAssertEqual(Set(job.items.map(\.type)), [.key, .env, .email])
        queue.before = { _ in throw SecureJobTests.DiskFull() }
        job.finish()
        while job.isRunning { try await settle(0.02) }
        queue.before = { _ in }
        try await settle()
        try await press(window, "Try Again")
        await made.wait(job, until: .review)
        XCTAssertEqual(Set(job.items.map(\.type)), [.key, .env, .email], "Try Again keeps what it began with")
        XCTAssertEqual(job.options.cover, .blur)
        for item in job.items { job.tick(item.id, false) }
        job.finish()
        try await settle(1)
        try await press(window, "Check Again")
        let again = try XCTUnwrap(queue.job(dir.lastPathComponent))
        XCTAssertFalse(again === job)
        await made.wait(again, until: .review)
        XCTAssertEqual(again.items.map(\.type), [.phone])
        XCTAssertEqual(again.options.cover, .solid)
        again.cancel()
    }

    /// With Solid box nothing is blurred, so nothing says so.
    func testSolidBoxIsNeverCalledABlur() async throws {
        let dir = try await made.recording()
        open()
        override([Prefs.privacy: PrivacySettings(cover: .solid).rawValue])
        let window = try await page(dir), gate = DispatchSemaphore(value: 0)
        queue.before = { step in if step == .check { _ = gate.wait(timeout: .now() + 20) } }
        try await press(window, "Make Secure")
        let job = try XCTUnwrap(queue.job(dir.lastPathComponent))
        await made.wait(job, until: .review)
        try await settle()
        XCTAssertTrue(shows(window, "Ticked items are hidden for good, in the video too."))
        XCTAssertTrue(shows(window, "Draw Blur Area"), "the one name that stays")
        XCTAssertFalse(elements(window).contains { ($0.label + $0.value).localizedCaseInsensitiveContains("blur") && $0.label != "Draw Blur Area" })
        try await press(window, "Hide \(job.items.count) and Finish")
        while job.state == .blurring, job.done == 0 { try await settle(0.02) }
        try await settle()
        XCTAssertEqual(job.state, .blurring)
        XCTAssertTrue(shows(window, "Hiding for good"))
        XCTAssertTrue(shows(window, "Hiding \(job.done) of \(job.total)"), "the sidebar row")
        XCTAssertFalse(elements(window).contains { ($0.label + $0.value).localizedCaseInsensitiveContains("blur") })
        gate.signal()
        while job.isRunning { try await settle(0.02) }
    }

    /// Audio only has nothing to blur either.
    func testAudioOnlyIsNeverCalledABlur() async throws {
        let dir = try await made.meeting(shared: false, me: SecureJobTests.speech, others: [])
        open()
        let window = try await page(dir), job = queue.secure(dir)
        await made.wait(job, until: .review)
        try await settle()
        XCTAssertTrue(shows(window, "Hide \(job.items.count) and Finish"))
        XCTAssertTrue(shows(window, "Ticked items are removed for good, from the sound too."))
        XCTAssertFalse(elements(window).contains { ($0.label + $0.value).localizedCaseInsensitiveContains("blur") })
        job.cancel()
    }

    // MARK: Drawing

    func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] { (view as? T).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) } }

    /// The picture as AVKit itself draws it, in window points from the bottom left.
    func picture(_ window: NSWindow) throws -> NSRect {
        let view = try XCTUnwrap(views(AVPlayerView.self, in: window.contentView!).first)
        return view.convert(view.videoBounds, to: nil)
    }

    func drag(_ window: NSWindow, from a: NSPoint, to b: NSPoint) async throws {
        let target = try XCTUnwrap(window.contentView?.superview?.hitTest(a)) // as the window finds it
        func send(_ type: NSEvent.EventType, _ p: NSPoint) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: target.mouseDown(with: event)
            case .leftMouseDragged: target.mouseDragged(with: event)
            default: target.mouseUp(with: event)
            }
        }
        try send(.leftMouseDown, a)
        try await settle(0.05)
        try send(.leftMouseDragged, NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
        try await settle(0.05)
        try send(.leftMouseDragged, b)
        try await settle(0.05)
        try send(.leftMouseUp, b)
        try await settle(0.2)
    }

    func testAnAreaLandsWhereItWasDrawnAtAnyWindowSize() async throws {
        let dir = try await made.recording()
        open()
        let window = try await page(dir)
        let job = queue.secure(dir)
        await made.wait(job, until: .review)
        nav.detail?.player.seek(1)
        for size in [NSSize(width: 1280, height: 900), NSSize(width: 1000, height: 640), NSSize(width: 1500, height: 960)] {
            window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
            try await settle(1)
            let picture = try picture(window), count = job.areas.count
            XCTAssertEqual(picture.width / picture.height, 2, accuracy: 0.02)
            func at(_ x: Double, _ y: Double) -> NSPoint { NSPoint(x: picture.minX + x * picture.width, y: picture.maxY - y * picture.height) }
            try await press(window, "Draw Blur Area")
            XCTAssertTrue(shows(window, "Cancel Drawing"))
            // From the middle, where the Play button was, to the top left.
            try await drag(window, from: at(0.5, 0.5), to: at(0.3, 0.1))
            XCTAssertEqual(job.areas.count, count + 1, "\(size)")
            let area = try XCTUnwrap(job.areas.last)
            for (a, b) in [(area.rect.minX, 0.3), (area.rect.minY, 0.1), (area.rect.maxX, 0.5), (area.rect.maxY, 0.5)] {
                XCTAssertEqual(a, b, accuracy: 0.005, "\(size)")
            }
            XCTAssertEqual(area.start, 1, accuracy: 0.05)
            XCTAssertTrue(shows(window, "Draw Blur Area"), "drawing is over")
        }
        XCTAssertTrue(shows(window, "Drawn by you"))
        let count = job.areas.count
        try await press(window, "Delete Area 1")
        XCTAssertEqual(job.areas.count, count - 1)

        // Without the button, a drag draws nothing. Neither do a click and a drag beside the picture.
        let picture = try picture(window)
        try await drag(window, from: NSPoint(x: picture.minX + 20, y: picture.minY + 20), to: NSPoint(x: picture.minX + 90, y: picture.minY + 90))
        XCTAssertEqual(job.areas.count, count - 1)
        try await press(window, "Draw Blur Area")
        try await drag(window, from: NSPoint(x: picture.midX, y: picture.midY), to: NSPoint(x: picture.midX + 2, y: picture.midY + 2))
        XCTAssertEqual(job.areas.count, count - 1, "a click")
        // Esc ends drawing, and only that.
        XCTAssertTrue(shows(window, "Cancel Drawing"))
        let esc = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                 context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        XCTAssertTrue(window.performKeyEquivalent(with: esc))
        try await settle()
        XCTAssertTrue(shows(window, "Draw Blur Area"))
        XCTAssertEqual(job.state, .review)
        job.cancel()
    }

    // MARK: Nothing hidden

    func finish(_ job: SecureJob) async throws {
        for item in job.items { job.tick(item.id, false) }
        job.finish()
        while job.isRunning { try await settle(0.02) }
        try await settle(1)
    }

    /// B-055: only what was found can have been left visible.
    func testTheCardSaysLeftVisibleOnlyWhenSomethingWasFound() async throws {
        let left = "You left everything visible.", none = "Nothing is hidden in this recording."
        let dir = try await made.recording()
        let quiet = try await made.meeting(shared: false, me: [TranscriptSegment(start: 0, end: 1, text: "Hello there.")], others: [])
        var manifest = try MeetingManifest.load(from: quiet)
        manifest.redactions = nil // the fixture's
        try PackageWriter.writeJSON(manifest, quiet, "manifest")
        open()

        // Found, and all of it left.
        var window = try await page(dir)
        var job = queue.secure(dir)
        await made.wait(job, until: .review)
        XCTAssertFalse(job.items.isEmpty)
        try await finish(job)
        XCTAssertTrue(shows(window, "\(job.total) frames checked. \(left)"))
        XCTAssertFalse(shows(window, none))

        // A new check that found the same but was canceled left nothing.
        job = queue.secure(dir)
        await made.wait(job, until: .review)
        job.cancel()
        try await settle()
        XCTAssertTrue(shows(window, none))
        XCTAssertFalse(shows(window, left))

        // Nothing found.
        window = try await page(quiet)
        job = queue.secure(quiet)
        await made.wait(job, until: .review)
        XCTAssertTrue(job.items.isEmpty)
        try await finish(job)
        XCTAssertTrue(shows(window, "Checked · nothing hidden"))
        XCTAssertTrue(shows(window, "Nothing is hidden in this meeting."))
        XCTAssertFalse(shows(window, left))

        // Opened later: the manifest doesn't say whether anything was found.
        window.close()
        open()
        window = try await page(dir)
        XCTAssertTrue(shows(window, none))
        XCTAssertFalse(shows(window, left))
        XCTAssertFalse(shows(window, "frames checked"))
    }

    // MARK: The list

    func testTheReviewListTicksSeeksAndDoesntFinishOnReturn() async throws {
        let dir = try await made.recording()
        open()
        let window = try await page(dir)
        let job = queue.secure(dir)
        await made.wait(job, until: .review)
        try await settle()
        let item = try XCTUnwrap(job.items.first { $0.type == .password || $0.type == .env }), label = SecureReview.label(item.type)
        XCTAssertTrue(shows(window, "\(job.selected) of \(job.items.count) hidden"))
        XCTAssertFalse(shows(window, "Claude will see this"))
        try await press(window, "Hide \(label), \(item.masked)")
        XCTAssertEqual(job.items.first { $0.id == item.id }?.isTicked, false)
        // Shown and read out with its masked value, once.
        XCTAssertTrue(elements(window).contains { $0.role == .button && $0.label == "\(label), \(item.masked) · Claude will see this" })
        XCTAssertTrue(shows(window, "\(job.items.count - 1) of \(job.items.count) hidden"))
        XCTAssertTrue(shows(window, "Blur \(job.items.count - 1) and Finish"))
        nav.detail?.player.seek(0)
        try await press(window, "\(label), \(item.masked)")
        XCTAssertEqual(try XCTUnwrap(nav.detail?.player.time), item.times[0], accuracy: 0.1)
        XCTAssertGreaterThan(item.times[0], 0, "it moved")

        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        if !window.performKeyEquivalent(with: enter) { window.sendEvent(enter) }
        try await settle()
        XCTAssertEqual(job.state, .review, "Return isn't Finish")

        for item in job.items { job.tick(item.id, false) }
        try await settle()
        XCTAssertTrue(shows(window, "Finish, Hide Nothing"))
        XCTAssertTrue(elements(window).contains { $0.label.hasPrefix("Key frame at") && $0.label.hasSuffix(" found") }, "results on the strip")
        try await press(window, "Cancel")
        XCTAssertEqual(job.state, .cancelled)
        XCTAssertTrue(shows(window, "Make Secure"))
    }
}
