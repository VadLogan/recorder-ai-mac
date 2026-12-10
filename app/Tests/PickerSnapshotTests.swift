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
        for mode in [Manifest.Capture.Mode.screen, .window, .area] {
            let model = PickerModel(screen: screen)
            model.mode = mode
            let view = NSHostingView(rootView: PickerView(model: model, finish: { _ in }))
            view.frame = CGRect(origin: .zero, size: model.bounds.size)
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.backgroundColor = .gray
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("picker-\(mode.rawValue).png"))
        }
    }
}
