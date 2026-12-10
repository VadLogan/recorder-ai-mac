import XCTest
@testable import Recorder

/// B-017: Chrome draws one visible window as three layer-0 windows, overlays in front of the page.
final class WindowPickTests: XCTestCase {
    func info(_ id: Int, pid: Int = 42, _ r: CGRect, layer: Int = 0) -> [String: Any] {
        // NSNumber, as CGWindowListCopyWindowInfo gives them.
        [kCGWindowNumber as String: NSNumber(value: id), kCGWindowOwnerPID as String: NSNumber(value: pid),
         kCGWindowLayer as String: NSNumber(value: layer), kCGWindowAlpha as String: NSNumber(value: 1.0),
         kCGWindowBounds as String: r.dictionaryRepresentation]
    }

    lazy var chrome = [
        info(1, CGRect(x: 0, y: 33, width: 1728, height: 81)),
        info(2, CGRect(x: 0, y: 33, width: 1728, height: 149)),
        info(3, CGRect(x: 0, y: 114, width: 1728, height: 1003)),
    ]

    func testChromeOverlayAndPageAreOneWindow() {
        let whole = CGRect(x: 0, y: 33, width: 1728, height: 1084)
        for p in [CGPoint(x: 500, y: 60), CGPoint(x: 500, y: 150), CGPoint(x: 500, y: 600)] {
            let w = PickerModel.pickWindow(chrome, ownPID: 1) { $0.contains(p) }
            XCTAssertEqual(w?.frame, whole, "at \(p)")
            XCTAssertEqual(Set(w?.ids ?? []), [1, 2, 3], "at \(p)")
        }
    }

    func testOtherWindowsOfTheSameAppStaySeparate() {
        let list = [info(1, CGRect(x: 0, y: 33, width: 800, height: 600)),
                    info(2, CGRect(x: 200, y: 200, width: 800, height: 600)),
                    info(3, pid: 7, CGRect(x: 0, y: 633, width: 800, height: 300))]
        let w = PickerModel.pickWindow(list, ownPID: 1) { $0.contains(CGPoint(x: 100, y: 100)) }
        XCTAssertEqual(w?.ids, [1])
        XCTAssertEqual(w?.frame, CGRect(x: 0, y: 33, width: 800, height: 600))
    }

    func testSkipsOwnAndNonNormalWindows() {
        let list = [info(9, pid: 1, CGRect(x: 0, y: 0, width: 500, height: 500)),
                    info(8, CGRect(x: 0, y: 0, width: 500, height: 500), layer: 25)] + chrome
        XCTAssertEqual(PickerModel.pickWindow(list, ownPID: 1) { $0.contains(CGPoint(x: 10, y: 50)) }.map { Set($0.ids) }, [1, 2, 3])
    }
}
