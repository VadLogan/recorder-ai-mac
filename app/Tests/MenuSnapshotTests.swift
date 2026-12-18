import AppKit
import ScreenCaptureKit
import XCTest
@testable import Recorder

/// 034: the real status-bar menu (drawn by AppKit) with a marked recording's submenu open, captured from the screen
/// around the test host's own menu windows. Needs Screen Recording for Recorder (and Accessibility to post the arrow keys).
/// Skipped unless RECORDER_SNAPSHOTS names an output folder; point RECORDER_RECORDINGS_DIR at a library to show:
///   TEST_RUNNER_RECORDER_SNAPSHOTS=/tmp/shots TEST_RUNNER_RECORDER_RECORDINGS_DIR=<dir> xcodebuild test …
///     -only-testing:RecorderTests/MenuSnapshotTests
@MainActor
final class MenuSnapshotTests: XCTestCase {
    func testMarksMenu() throws {
        // Enabled rows above the first recording: agent row, Connect Claude Code…, Start Recording.
        try captureMenu(name: "034-05-menu", downs: 4)
    }

    /// 039: the Meetings section with the first meeting's submenu open. Point RECORDER_RECORDINGS_DIR at a library with
    /// recordings (no marks) and meetings; RECORDER_MENU_DOWNS counts the enabled rows down to the first meeting.
    func testMeetingsMenu() throws {
        try captureMenu(name: "039-01-menu", downs: 8)
    }

    func captureMenu(name: String, downs: Int) throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        let rowDowns = Int(ProcessInfo.processInfo.environment["RECORDER_MENU_DOWNS"] ?? "") ?? downs
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        RunLoop.main.run(until: Date().addingTimeInterval(2))  // the app's library and menu bar item
        let button = try XCTUnwrap(NSApp.windows.lazy.compactMap { Self.button(in: $0.contentView) }.first)
        let shots = expectation(description: "menu and submenu captured")
        shots.expectedFulfillmentCount = 2
        var step = 0
        // performClick tracks the menu in its own run loop mode: a common-mode timer still fires, Swift tasks don't.
        let timer = Timer(timeInterval: 1.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                switch step {
                case 0:
                    Self.shoot(out.appendingPathComponent("\(name).png")) { shots.fulfill() }
                    // Down to the row (disabled rows are skipped), then → opens its submenu.
                    for _ in 0..<rowDowns { Self.key(125) }
                    Self.key(124)
                case 1:
                    Self.shoot(out.appendingPathComponent("\(name)-submenu.png")) { shots.fulfill() }
                default:
                    Self.key(53)
                    Self.key(53)
                }
                step += 1
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        DispatchQueue.main.async { button.performClick(nil) }
        wait(for: [shots], timeout: 15)
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        timer.invalidate()
    }

    /// The screen under this app's open menus (the menu glass shows what is behind it). Completion handlers, since
    /// the main actor is busy tracking the menu.
    static func shoot(_ url: URL, done: @escaping @Sendable () -> Void) {
        let menus = NSApp.windows.filter { $0.isVisible && "\(type(of: $0))" == "NSPopupMenuWindow" }
        guard let frame = menus.map(\.frame).reduce(nil, { $0?.union($1) ?? $1 })?.insetBy(dx: -24, dy: -24),
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) else {
            try? "no menu window: \(NSApp.windows.map { "\(type(of: $0)) \($0.isVisible)" })".write(to: url.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
            return done()
        }
        let id = screen.displayID
        let local = CGRect(x: frame.minX - screen.frame.minX, y: screen.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
            .intersection(CGRect(origin: .zero, size: screen.frame.size))
        SCShareableContent.getWithCompletionHandler { content, error in
            if let error { try? "\(error)".write(to: url.appendingPathExtension("txt"), atomically: true, encoding: .utf8) }
            guard let display = content?.displays.first(where: { $0.displayID == id }) else { return done() }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = local
            config.width = Int(local.width * CGFloat(filter.pointPixelScale))
            config.height = Int(local.height * CGFloat(filter.pointPixelScale))
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                if let error { try? "\(error)".write(to: url.appendingPathExtension("txt"), atomically: true, encoding: .utf8) }
                if let image { try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url) }
                done()
            }
        }
    }

    static func key(_ code: CGKeyCode) {
        CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)?.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)?.post(tap: .cghidEventTap)
    }

    static func button(in view: NSView?) -> NSStatusBarButton? {
        guard let view else { return nil }
        if let b = view as? NSStatusBarButton { return b }
        return view.subviews.lazy.compactMap { button(in: $0) }.first
    }
}
