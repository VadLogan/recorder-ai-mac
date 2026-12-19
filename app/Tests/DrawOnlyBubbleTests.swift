import AppKit
import SwiftUI
import XCTest
@testable import Recorder

/// 045: the HUD bot's "Draw only draws" bubble after a blocked click in Draw.
@MainActor
final class DrawOnlyBubbleTests: XCTestCase {
    var clock = 100.0
    /// A throwaway store, so tests never touch the real defaults.
    let defaults = UserDefaults(suiteName: "DrawOnlyBubbleTests")!

    override func setUp() {
        super.setUp()
        defaults.removePersistentDomain(forName: "DrawOnlyBubbleTests")
    }

    func make() -> (DrawOnlyBubble, () -> [Bool]) {
        let bubble = DrawOnlyBubble(now: { [unowned self] in clock }, defaults: defaults)
        var changes: [Bool] = []
        bubble.changed = { changes.append($0) }
        return (bubble, { changes })
    }

    func testShowsForThreeSeconds() {
        let (bubble, changes) = make()
        bubble.blocked()
        XCTAssertTrue(bubble.isShowing)
        XCTAssertEqual(bubble.remaining, 3)
        clock += 2.9
        bubble.tick()
        XCTAssertTrue(bubble.isShowing)
        XCTAssertEqual(bubble.remaining, 0.1, accuracy: 1e-9)
        clock += 0.1
        bubble.tick()
        XCTAssertFalse(bubble.isShowing)
        XCTAssertEqual(changes(), [true, false])
    }

    func testAnotherBlockedClickRestartsTheThreeSeconds() {
        let (bubble, changes) = make()
        bubble.blocked()
        clock += 2
        bubble.blocked()
        XCTAssertEqual(bubble.remaining, 3)
        clock += 2.5
        bubble.tick()
        XCTAssertTrue(bubble.isShowing)
        XCTAssertEqual(changes(), [true], "shown once, not again")
    }

    func testHoverHoldsTheTime() {
        let (bubble, _) = make()
        bubble.blocked()
        clock += 1
        bubble.hover(true)
        clock += 10
        bubble.tick()
        XCTAssertTrue(bubble.isShowing)
        XCTAssertEqual(bubble.remaining, 2)
        bubble.hover(false)
        clock += 1.9
        bubble.tick()
        XCTAssertTrue(bubble.isShowing)
        clock += 0.1
        bubble.tick()
        XCTAssertFalse(bubble.isShowing)
    }

    /// ×, Point, ⌃⌥P and Stop all call `hide`; the next blocked click shows it again.
    func testHideAtOnceAndShowAgain() {
        let (bubble, changes) = make()
        bubble.blocked()
        bubble.hover(true)
        bubble.hide()
        XCTAssertFalse(bubble.isShowing)
        XCTAssertNil(bubble.held)
        bubble.hide()
        bubble.blocked()
        XCTAssertTrue(bubble.isShowing)
        XCTAssertEqual(bubble.remaining, 3)
        XCTAssertEqual(changes(), [true, false, true])
    }

    /// × turns it off for good, also for a later recording's bubble on the same store.
    func testCloseTurnsItOffForGood() {
        let (bubble, changes) = make()
        bubble.blocked()
        bubble.dismiss()
        XCTAssertFalse(bubble.isShowing)
        bubble.blocked()
        XCTAssertFalse(bubble.isShowing)
        XCTAssertEqual(changes(), [true, false])
        let (later, laterChanges) = make()
        XCTAssertTrue(later.isDismissed)
        later.blocked()
        XCTAssertFalse(later.isShowing)
        XCTAssertEqual(laterChanges(), [])
    }

    /// Time running out, Point / ⌃⌥P and Stop (all `hide`) don't turn it off.
    func testOtherHidesDontTurnItOff() {
        let (bubble, _) = make()
        bubble.blocked()
        clock += 3
        bubble.tick()
        XCTAssertFalse(bubble.isShowing)
        bubble.blocked()
        bubble.hide()
        XCTAssertFalse(bubble.isDismissed)
        let panel = DrawOnlyBubblePanel(bubble: bubble, hud: KeyPanel(frame: NSRect(x: 400, y: 400, width: 600, height: 56), level: .statusBar))
        bubble.blocked()
        panel.close()
        XCTAssertFalse(bubble.isDismissed)
        bubble.blocked()
        XCTAssertTrue(bubble.isShowing, "shows again")
    }

    func testPanelIsOutOfCaptureUnderTheHUDAndMovesWithIt() throws {
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let hud = KeyPanel(frame: NSRect(x: screen.midX, y: screen.midY, width: 600, height: 56), level: .statusBar)
        hud.orderFrontRegardless()
        defer { hud.orderOut(nil) }
        let bubble = DrawOnlyBubble(defaults: defaults)
        let panel = DrawOnlyBubblePanel(bubble: bubble, hud: hud)
        bubble.blocked()
        XCTAssertTrue(panel.panel.isVisible)
        XCTAssertEqual(panel.panel.sharingType, .none, "never in the recording")
        XCTAssertFalse(panel.panel.ignoresMouseEvents, "takes × and hover")
        XCTAssertTrue(panel.panel.parent === hud, "moves with the HUD")
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        let f = panel.panel.frame
        XCTAssertEqual(f.minX, hud.frame.minX - DrawOnlyBubbleView.outline, "left-aligned with the HUD")
        XCTAssertEqual(f.maxY, hud.frame.minY + DrawOnlyBubbleView.outline, accuracy: 0.5, "under the HUD, tail up to it")

        // No room under the HUD: above it, tail down.
        bubble.hide()
        hud.setFrameOrigin(NSPoint(x: screen.midX, y: screen.minY + 4))
        bubble.blocked()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(panel.panel.frame.minY, hud.frame.maxY - DrawOnlyBubbleView.outline, accuracy: 0.5)
        panel.close()
        XCTAssertFalse(panel.panel.isVisible, "Stop: gone at once")
    }

    /// Designs 045/6–7 as PNGs for review. Skipped unless RECORDER_SNAPSHOTS names a folder.
    func testSnapshots() throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let status = RecordingStatus(length: .ok, voice: [])
        let bubble = DrawOnlyBubble(now: { [unowned self] in clock }, defaults: defaults)
        bubble.blocked()
        clock += 1.1
        bubble.hover(true)  // the line holds at ~62 %
        let view = VStack(alignment: .leading, spacing: 0) {
            HUDContent(elapsed: 8, status: status, micLevel: 0.55, tokens: 3400, clicks: 5, animated: false, tool: .draw,
                       botOrange: true, stop: {})
            DrawOnlyBubbleView(bubble: bubble).padding(.top, 8 - DrawOnlyBubbleView.tail.height - DrawOnlyBubbleView.outline)
                .offset(x: -DrawOnlyBubbleView.outline)
        }
        .padding(16)
        .background(Color(white: 0.8))
        try snap(view, to: out.appendingPathComponent("045-7-bubble.png"))
        let picker = HStack { MarkToolPicker(tool: .draw, select: { _ in }); MarkToolPicker(tool: .point, select: { _ in }) }
            .padding(12).background(Color(white: 0.11))
        try snap(picker, to: out.appendingPathComponent("045-6-picker.png"))
    }

    private func snap(_ view: some View, to url: URL) throws {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        window.close()
    }
}
