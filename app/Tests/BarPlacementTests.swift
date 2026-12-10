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
}
