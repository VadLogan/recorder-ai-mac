import XCTest
@testable import Recorder

/// B-020: in Area mode the capture bar and the recording HUD hug the area. Top-left origin, like picker rects.
final class BarPlacementTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let bar = CGSize(width: 700, height: 56)

    func center(_ area: CGRect) -> CGPoint {
        AreaGeometry.barCenter(size: bar, around: area, within: screen, gap: 14)
    }

    func testBelowTheAreaWhenThereIsRoom() {
        let area = CGRect(x: 356, y: 241, width: 800, height: 500)
        XCTAssertEqual(center(area), CGPoint(x: 756, y: 741 + 14 + 28))
    }

    func testAboveTheAreaWhenNoRoomBelow() {
        let area = CGRect(x: 356, y: 482, width: 800, height: 500)
        XCTAssertEqual(center(area), CGPoint(x: 756, y: 482 - 14 - 28))
    }

    func testInsideAlongTheBottomWhenNeitherFits() {
        let area = CGRect(x: 0, y: 40, width: 1512, height: 900)
        XCTAssertEqual(center(area), CGPoint(x: 756, y: 940 - 14 - 28))
    }

    func testXIsClampedToTheScreen() {
        XCTAssertEqual(center(CGRect(x: 0, y: 100, width: 320, height: 200)).x, 350)
        XCTAssertEqual(center(CGRect(x: 1192, y: 100, width: 320, height: 200)).x, 1162)
    }

    // B-021: App window mode hugs the picked window with a 12 pt gap, inside the full screen frame.
    func windowCenter(_ window: CGRect, in bounds: CGRect) -> CGPoint {
        AreaGeometry.barCenter(size: bar, around: window, within: bounds, gap: AreaGeometry.windowBarGap)
    }

    func testWindowBarIs12BelowTheWindow() {
        XCTAssertEqual(windowCenter(CGRect(x: 200, y: 100, width: 900, height: 600), in: screen), CGPoint(x: 650, y: 700 + 12 + 28))
    }

    func testWindowBarIs12AboveWhenNoRoomBelow() {
        XCTAssertEqual(windowCenter(CGRect(x: 200, y: 300, width: 900, height: 650), in: screen), CGPoint(x: 650, y: 300 - 12 - 28))
    }

    func testWindowBarIsInsideWhenNeitherFits() {
        XCTAssertEqual(windowCenter(CGRect(x: 0, y: 33, width: 1512, height: 930), in: screen), CGPoint(x: 756, y: 963 - 12 - 28))
    }

    /// Telegram filling the visible frame of a 1728 × 1117 screen: the bar goes over the Dock, under the window.
    func testWindowAboveTheDockGetsTheBarBelowItOverTheDock() {
        let full = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        XCTAssertEqual(windowCenter(CGRect(x: 8, y: 33, width: 1712, height: 1006), in: full), CGPoint(x: 864, y: 1039 + 12 + 28))
    }

    /// The HUD hugs the area or the recorded window; This screen has nothing to hug.
    func testHUDAnchorIsTheAreaOrWindowNotTheScreen() {
        let rect = CGRect(x: 10, y: 20, width: 400, height: 300)
        XCTAssertEqual(CaptureTarget(mode: .area, displayID: 1, rect: rect).barAnchor, rect)
        XCTAssertEqual(CaptureTarget(mode: .window, displayID: 1, rect: rect, windowIDs: [7]).barAnchor, rect)
        XCTAssertNil(CaptureTarget(mode: .screen, displayID: 1, rect: rect).barAnchor)
        XCTAssertNil(CaptureTarget(mode: .window, displayID: 1, rect: .zero).barAnchor)
    }
}
