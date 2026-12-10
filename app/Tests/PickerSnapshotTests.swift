import SwiftUI
import XCTest
@testable import Recorder

/// Renders the capture area picker in each mode to PNGs for review (B-018). No permissions needed.
/// Skipped unless RECORDER_SNAPSHOTS names an output folder:
///   TEST_RUNNER_RECORDER_SNAPSHOTS=/tmp/shots xcodebuild test … -only-testing:RecorderTests/PickerSnapshotTests
@MainActor
final class PickerSnapshotTests: XCTestCase {
    func testModes() throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let screen = try XCTUnwrap(NSScreen.main)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        func model(_ mode: Manifest.Capture.Mode) -> PickerModel {
            let m = PickerModel(screen: screen, focusPID: front == getpid() ? nil : front)
            m.mode = mode
            return m
        }
        // B-019: App window mode after ⌘-Tab to another app with a window here, and with an app that has none (Dock).
        let switched = model(.window)
        let other = NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && $0.processIdentifier != switched.picked?.pid && switched.appWindow(pid: $0.processIdentifier) != nil
        }
        if let other { switched.appActivated(pid: other.processIdentifier) }
        let none = model(.window)
        if let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first { none.appActivated(pid: dock.processIdentifier) }
        // B-020: the bar hugs the area, below it mid-screen and above it at the bottom.
        let mid = model(.area), bottom = model(.area)
        mid.rect = AreaGeometry.centred(AreaGeometry.defaultSize, in: mid.bounds)
        bottom.rect = AreaGeometry.move(mid.rect, by: CGSize(width: 0, height: 10_000), within: bottom.bounds)
        let shots = [Manifest.Capture.Mode.screen, .window, .area].map { ($0.rawValue, model($0)) }
            + [("window-switched", switched), ("window-none", none), ("area-mid", mid), ("area-bottom", bottom)]
        for (name, model) in shots {
            let view = NSHostingView(rootView: PickerView(model: model, finish: { _ in }))
            view.frame = CGRect(origin: .zero, size: model.bounds.size)
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.backgroundColor = .gray
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("picker-\(name).png"))
        }
    }
}
