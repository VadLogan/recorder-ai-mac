import XCTest
@testable import Recorder

/// B-019: App window mode follows the focused app and re-resolves stale window IDs at Record.
final class AppWindowFocusTests: XCTestCase {
    let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)

    func info(_ id: Int, pid: Int, _ r: CGRect) -> [String: Any] {
        [kCGWindowNumber as String: NSNumber(value: id), kCGWindowOwnerPID as String: NSNumber(value: pid),
         kCGWindowLayer as String: NSNumber(value: 0), kCGWindowAlpha as String: NSNumber(value: 1.0),
         kCGWindowBounds as String: r.dictionaryRepresentation]
    }

    // Front to back: iTerm (pid 7) in front of Chrome (pid 42, overlay + page).
    lazy var list = [
        info(10, pid: 7, CGRect(x: 100, y: 100, width: 900, height: 600)),
        info(1, pid: 42, CGRect(x: 0, y: 33, width: 1728, height: 81)),
        info(3, pid: 42, CGRect(x: 0, y: 114, width: 1728, height: 1003)),
    ]

    func testFocusedAppGetsItsOwnWindowEvenWhenCovered() {
        let w = PickerModel.appWindow(list, pid: 42, ownPID: 1, display: display)
        XCTAssertEqual(Set(w?.ids ?? []), [1, 3])
        XCTAssertEqual(w?.frame, CGRect(x: 0, y: 33, width: 1728, height: 1084))
        XCTAssertEqual(PickerModel.appWindow(list, pid: 7, ownPID: 1, display: display)?.ids, [10])
    }

    func testNoWindowForFocusedAppIsNil() {
        XCTAssertNil(PickerModel.appWindow(list, pid: 99, ownPID: 1, display: display))
        XCTAssertNil(PickerModel.appWindow(list, pid: 1, ownPID: 1, display: display), "never our own windows")
        XCTAssertTrue(PickerModel.noWindowMessage(appName: "Google Chrome").contains("Google Chrome"))
        XCTAssertTrue(PickerModel.noWindowMessage(appName: nil).contains("⌘-Tab"))
    }

    func testLiveIDsAreKept() {
        XCTAssertEqual(PickerModel.resolve(ids: [10], pid: 7, list, ownPID: 1, display: display)?.ids, [10])
    }

    func testStaleIDIsReResolvedToTheSameAppsWindow() {
        let w = PickerModel.resolve(ids: [2, 3], pid: 42, list, ownPID: 1, display: display)
        XCTAssertEqual(Set(w?.ids ?? []), [1, 3])
        XCTAssertNil(PickerModel.resolve(ids: [55], pid: 99, list, ownPID: 1, display: display))
    }
}
