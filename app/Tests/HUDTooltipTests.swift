import AppKit
import SwiftUI
import XCTest
@testable import Recorder

/// B-041: the HUD is a non-activating panel of an LSUIElement app, so AppKit's `.help` tooltips never show while the
/// recorded app is active. The HUD shows its own tooltip panel from `.activeAlways` tracking areas instead.
@MainActor
final class HUDTooltipTests: XCTestCase {
    func testEnteringDrawShowsItsHelpAfterTheDelayAndExitingHidesIt() async throws {
        let tip = HUDTooltip(delay: 0.05)
        let owner = NSView()
        let draw = MarkToolPicker.help(.draw)
        tip.enter(owner, text: draw, around: NSRect(x: 400, y: 300, width: 60, height: 24))
        XCTAssertFalse(tip.panel.isVisible, "not before the delay")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(tip.panel.isVisible, "shown whether or not Recorder is active")
        XCTAssertEqual(tip.text, draw)
        XCTAssertEqual(tip.panel.sharingType, .none, "never in the recording")
        XCTAssertTrue(tip.panel.ignoresMouseEvents, "never takes a click")
        XCTAssertGreaterThan(tip.panel.level.rawValue, NSWindow.Level.statusBar.rawValue, "above the HUD")
        XCTAssertGreaterThan(tip.panel.frame.minY, 324 - 1, "above the control")
        tip.exit(owner)
        XCTAssertFalse(tip.panel.isVisible)
        XCTAssertNil(tip.text)
    }

    func testExitBeforeTheDelayShowsNothing() async throws {
        let tip = HUDTooltip(delay: 0.05)
        let owner = NSView()
        tip.enter(owner, text: "x", around: NSRect(x: 400, y: 300, width: 60, height: 24))
        tip.exit(owner)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(tip.panel.isVisible)
    }

    func testClickHides() async throws {
        let tip = HUDTooltip(delay: 0)
        let owner = NSView()
        tip.enter(owner, text: "x", around: NSRect(x: 400, y: 300, width: 60, height: 24))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(tip.panel.isVisible)
        tip.clicked()
        XCTAssertFalse(tip.panel.isVisible)
    }

    /// Every help text in the video HUD (status, tokens, Point, Draw, Stop) has an always-active hover region.
    func testVideoHUDControlsHaveAlwaysActiveHoverRegions() {
        let status = RecordingStatus(length: .ok, voice: [])
        let hud = HUDContent(elapsed: 42, status: status, micLevel: 0.6, tokens: 3400, clicks: 5, animated: false, stop: {})
        let host = NSHostingView(rootView: hud)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSPanel(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func regions(_ v: NSView) -> [HUDHelpRegion] { ((v as? HUDHelpRegion).map { [$0] } ?? []) + v.subviews.flatMap(regions) }
        let found = regions(host)
        XCTAssertEqual(Set(found.map(\.text)), [status.help, "Approximate cost of handing over the recording",
                                               MarkToolPicker.help(.point), MarkToolPicker.help(.draw), HUDContent.stopHelp])
        // B-048: each tool's tooltip names its shortcut.
        XCTAssertTrue(MarkToolPicker.help(.point).hasSuffix("(⌃⌥P)"))
        XCTAssertTrue(MarkToolPicker.help(.draw).hasSuffix("(⌃⌥D)"))
        XCTAssertEqual(HUDContent.stopHelp, "Stop recording (⌃⌥R)")
        for region in found {
            XCTAssertTrue(region.trackingAreas.contains { $0.options.contains([.activeAlways, .mouseEnteredAndExited]) }, region.text)
        }
    }

    /// B-048: the Point, Draw and Stop tooltips as PNGs for review. Skipped unless RECORDER_SNAPSHOTS names a folder.
    func testToolTooltipSnapshots() async throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let tip = HUDTooltip(delay: 0)
        for (name, text) in [("point", MarkToolPicker.help(.point)), ("draw", MarkToolPicker.help(.draw)), ("stop", HUDContent.stopHelp)] {
            tip.enter(NSView(), text: text, around: NSRect(x: 400, y: 300, width: 60, height: 24))
            try await Task.sleep(for: .milliseconds(150))
            let view = try XCTUnwrap(tip.panel.contentView)
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("B-048-\(name).png"))
            tip.clicked()
        }
    }
}
