import XCTest
@testable import Recorder

/// B-018: users read "Whole screen" as every monitor and "Window" as the current screen.
final class CaptureModeCopyTests: XCTestCase {
    func testModeTitles() {
        XCTAssertEqual([Manifest.Capture.Mode.screen, .window, .area].map(\.title), ["This screen", "App window", "Area"])
    }

    func testScreenAndWindowSayWhatTheyRecord() {
        XCTAssertTrue(Manifest.Capture.Mode.screen.summary?.contains("other screens aren't recorded") == true)
        XCTAssertTrue(Manifest.Capture.Mode.window.summary?.contains("Switch apps (⌘-Tab)") == true)
        XCTAssertNil(Manifest.Capture.Mode.area.summary)
    }

    /// The package format is a contract with the plugin.
    func testRawValuesUnchanged() {
        XCTAssertEqual([Manifest.Capture.Mode.screen, .window, .area].map(\.rawValue), ["screen", "window", "area"])
    }
}
