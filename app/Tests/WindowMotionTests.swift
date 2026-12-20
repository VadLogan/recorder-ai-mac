import AppKit
import SwiftUI
import XCTest
@testable import Recorder

/// Spec 046: the main window's open and close animation planner.
@MainActor
final class WindowMotionTests: XCTestCase {
    let hud = CGRect(x: 600, y: 40, width: 300, height: 44)
    let icon = CGRect(x: 1200, y: 870, width: 24, height: 24)

    func testOpenGrowsFromTheHUDElseTheMenuBarIcon() {
        XCTAssertEqual(WindowMotion.open(visible: false, hud: hud, statusItem: icon, reduceMotion: false),
                       .init(origin: hud, duration: 0.3, easeOut: true))
        XCTAssertEqual(WindowMotion.open(visible: false, hud: nil, statusItem: icon, reduceMotion: false)?.origin, icon)
    }

    func testReduceMotionFadesOnlyBothWays() {
        XCTAssertEqual(WindowMotion.open(visible: false, hud: hud, statusItem: icon, reduceMotion: true),
                       .init(origin: nil, duration: 0.15, easeOut: true))
        XCTAssertEqual(WindowMotion.close(hud: hud, statusItem: icon, reduceMotion: true),
                       .init(origin: nil, duration: 0.15, easeOut: false))
    }

    func testAlreadyVisibleSkipsTheGrow() {
        XCTAssertNil(WindowMotion.open(visible: true, hud: hud, statusItem: icon, reduceMotion: false))
    }

    func testCloseShrinksTowardTheHUDEaseIn() {
        XCTAssertEqual(WindowMotion.close(hud: hud, statusItem: icon, reduceMotion: false), .init(origin: hud, duration: 0.25, easeOut: false))
        XCTAssertEqual(WindowMotion.close(hud: nil, statusItem: icon, reduceMotion: false).origin, icon)
        let small = WindowMotion.small(CGRect(x: 0, y: 0, width: 1000, height: 800), at: hud)
        XCTAssertEqual(small, CGRect(x: 650, y: -18, width: 200, height: 160))
    }

    /// On start the window reports hidden (not visible, frame and alpha restored) before the capture may begin.
    func testCloseIsHiddenBeforeItReturns() async {
        let window = MainWindow(nav: MainNav(defaults: UserDefaults(suiteName: UUID().uuidString)!),
                                agent: AgentMonitor(dir: FileManager.default.temporaryDirectory), content: EmptyView())
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        let frame = window.frame
        let wasVisible = await window.close(plan: .init(origin: hud, duration: 0.05, easeOut: false))
        XCTAssertTrue(wasVisible)
        XCTAssertFalse(window.isVisible, "hidden before capture begins")
        XCTAssertEqual(window.frame, frame)
        XCTAssertEqual(window.alphaValue, 1)

        window.open(.list, plan: .init(origin: hud, duration: 0.05, easeOut: true))
        XCTAssertTrue(window.isVisible)
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(window.frame, frame, "grown back to its saved frame")
        XCTAssertEqual(window.alphaValue, 1, accuracy: 0.01)
    }
}
