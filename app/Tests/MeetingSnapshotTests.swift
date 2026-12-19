import ScreenCaptureKit
import SwiftUI
import XCTest
@testable import Recorder

/// 037: the capture bar in Meeting (each target), the Others menu open, and the meeting HUD, as PNGs for review.
/// The open menu is real AppKit, captured from the screen: needs Screen Recording for the test host, and puts a window
/// on screen for a few seconds. Skipped unless RECORDER_SNAPSHOTS names an output folder:
///   TEST_RUNNER_RECORDER_SNAPSHOTS=/tmp/shots xcodebuild test … -only-testing:RecorderTests/MeetingSnapshotTests
@MainActor
final class MeetingSnapshotTests: XCTestCase {
    private var out: URL!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: "MeetingSnapshotTests")
        defaults.removePersistentDomain(forName: "MeetingSnapshotTests")
    }

    private func model(_ choice: MeetingManifest.Capture.Mode) throws -> PickerModel {
        let screen = try XCTUnwrap(NSScreen.main)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let m = PickerModel(screen: screen, focusPID: front == getpid() ? nil : front, defaults: defaults)
        m.kind = .meeting
        m.choice = choice
        m.others = m.othersApps.first?.app
        return m
    }

    private func png(_ view: NSView, _ name: String) throws {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("037-\(name).png"))
    }

    private func window(_ model: PickerModel) -> (NSWindow, NSView) {
        let view = NSHostingView(rootView: PickerView(model: model))
        view.frame = CGRect(origin: .zero, size: model.bounds.size)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.backgroundColor = .gray
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        return (window, view)
    }

    func testCaptureBar() throws {
        for choice in [MeetingManifest.Capture.Mode.audioOnly, .screen, .window, .area] {
            let (_, view) = window(try model(choice))
            try png(view, "bar-\(choice == .audioOnly ? "audio-only" : choice.rawValue)")
        }
    }

    func testHUD() throws {
        let hud = MeetingHUDContent(elapsed: 754, meLevel: 0.55, othersLevel: 0.8, others: "Others · Zoom", sharing: "App window · Zoom",
                                    tokens: TokenEstimator.meetingProjected(seconds: 754, area: CGSize(width: 1240, height: 760)), stop: {})
        let quit = MeetingHUDContent(elapsed: 754, meLevel: 0.4, othersLevel: 0, others: "Zoom quit", sharing: "Audio only",
                                     tokens: TokenEstimator.meetingProjected(seconds: 754, area: nil), stop: {})
        // 043: Area's notice at Start.
        let notice = MeetingHUDContent(elapsed: 2, meLevel: 0.4, othersLevel: 0.6,
                                       others: MeetingText.othersLabel(OthersApp(name: "Zoom", bundleID: "us.zoom.xos"), quit: false, notice: true),
                                       sharing: "Area", tokens: TokenEstimator.meetingProjected(seconds: 2, area: CGSize(width: 800, height: 600)), stop: {})
        let none = MeetingHUDContent(elapsed: 2, meLevel: 0.4, othersLevel: 0.6, others: MeetingText.othersLabel(nil, quit: false, notice: true),
                                     sharing: "Area", tokens: TokenEstimator.meetingProjected(seconds: 2, area: CGSize(width: 800, height: 600)), stop: {})
        for (name, view) in [("hud", hud), ("hud-quit", quit), ("hud-area-notice", notice), ("hud-area-no-app", none)] {
            let host = NSHostingView(rootView: view.padding(20).background(Color(white: 0.5)))
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            try png(host, name)
        }
    }

    /// The real pop-up menu, opened on screen and captured with the bar under it.
    func testOthersMenuOpen() throws {
        let m = try model(.screen)  // App window and Area have no pop-up (043)
        let (window, view) = window(m)
        window.level = .floating
        window.setFrame(NSScreen.main!.frame, display: true)
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let button = try XCTUnwrap(Self.othersButton(in: view), "Others pop-up button")
        // The menu and the bar around the button, in screen coordinates.
        let bar = window.convertToScreen(button.convert(button.bounds, to: nil)).insetBy(dx: -540, dy: -70)
        let file = out.appendingPathComponent("037-others-menu.png")
        let shot = expectation(description: "menu captured")
        var step = 0
        let timer = Timer(timeInterval: 1.2, repeats: true) { _ in
            MainActor.assumeIsolated {
                if step == 0 {
                    // The menu and the bar under it.
                    Self.shoot(around: bar, file) { shot.fulfill() }
                } else {
                    MenuSnapshotTests.key(53)
                }
                step += 1
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        DispatchQueue.main.async { button.performClick(nil) }
        wait(for: [shot], timeout: 15)
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        timer.invalidate()
        window.orderOut(nil)
    }

    /// The open menu's windows joined with `extra` (screen coordinates), captured from the screen.
    static func shoot(around extra: CGRect, _ url: URL, done: @escaping @Sendable () -> Void) {
        let menus = NSApp.windows.filter { $0.isVisible && "\(type(of: $0))" == "NSPopupMenuWindow" }.map(\.frame)
        let frame = menus.reduce(extra) { $0.union($1) }.insetBy(dx: -16, dy: -16)
        let screen = NSScreen.screens.first { $0.frame.intersects(frame) } ?? NSScreen.main!
        let local = CGRect(x: frame.minX - screen.frame.minX, y: screen.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
            .intersection(CGRect(origin: .zero, size: screen.frame.size))
        let id = screen.displayID
        SCShareableContent.getWithCompletionHandler { content, _ in
            guard let display = content?.displays.first(where: { $0.displayID == id }) else { return done() }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = local
            config.width = Int(local.width * CGFloat(filter.pointPixelScale))
            config.height = Int(local.height * CGFloat(filter.pointPixelScale))
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
                if let image { try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url) }
                done()
            }
        }
    }

    static func othersButton(in view: NSView) -> NSPopUpButton? {
        if let b = view as? NSPopUpButton { return b }
        return view.subviews.lazy.compactMap { othersButton(in: $0) }.first
    }
}
