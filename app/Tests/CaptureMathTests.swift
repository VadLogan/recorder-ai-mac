import XCTest
@testable import Recorder

final class CaptureMathTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let r = CGRect(x: 356, y: 241, width: 800, height: 500)

    func testDefaultFrameIsCentred800x500() {
        XCTAssertEqual(AreaGeometry.centred(AreaGeometry.defaultSize, in: screen), r)
    }

    func testEdgesResizeOneAxisCornersBoth() {
        let d = CGSize(width: 160, height: 60)
        XCTAssertEqual(AreaGeometry.resize(r, handle: .right, by: d, within: screen), CGRect(x: 356, y: 241, width: 960, height: 500))
        XCTAssertEqual(AreaGeometry.resize(r, handle: .left, by: d, within: screen), CGRect(x: 516, y: 241, width: 640, height: 500))
        XCTAssertEqual(AreaGeometry.resize(r, handle: .bottom, by: d, within: screen), CGRect(x: 356, y: 241, width: 800, height: 560))
        XCTAssertEqual(AreaGeometry.resize(r, handle: .top, by: d, within: screen), CGRect(x: 356, y: 301, width: 800, height: 440))
        XCTAssertEqual(AreaGeometry.resize(r, handle: .bottomRight, by: d, within: screen), CGRect(x: 356, y: 241, width: 960, height: 560))
    }

    func testResizeStopsAtMinimumAndScreenEdge() {
        let shrunk = AreaGeometry.resize(r, handle: .topLeft, by: CGSize(width: 2000, height: 2000), within: screen)
        XCTAssertEqual(shrunk.size, AreaGeometry.minSize)
        XCTAssertEqual(shrunk.maxX, r.maxX)
        XCTAssertEqual(shrunk.maxY, r.maxY)
        let grown = AreaGeometry.resize(r, handle: .right, by: CGSize(width: 5000, height: 0), within: screen)
        XCTAssertEqual(grown.maxX, screen.maxX)
    }

    func testMoveAndClampStayOnScreen() {
        XCTAssertEqual(AreaGeometry.move(r, by: CGSize(width: 5000, height: -5000), within: screen).origin, CGPoint(x: 712, y: 0))
        let remembered = CGRect(x: 2000, y: 900, width: 3000, height: 100)
        XCTAssertEqual(AreaGeometry.clamp(remembered, within: screen), CGRect(x: 0, y: 782, width: 1512, height: 200))
    }

    func testClickPointsAreAreaRelativeAndOutsideIsDropped() {
        let q = AreaGeometry.cocoaToQuartz(CGPoint(x: 400, y: 682), primaryHeight: 982)
        XCTAssertEqual(q, CGPoint(x: 400, y: 300))
        XCTAssertEqual(AreaGeometry.areaPoint(q, area: r), CGPoint(x: 44, y: 59))
        XCTAssertNil(AreaGeometry.areaPoint(CGPoint(x: 10, y: 10), area: r))
    }

    /// Reference values from the plan, item 7.
    func testTokenProjectionMatchesPlan() {
        let fmt = TokenEstimator.format
        XCTAssertEqual(fmt(TokenEstimator.perMinute(area: CGSize(width: 800, height: 500))), "3.4k")
        XCTAssertEqual(fmt(TokenEstimator.perMinute(area: CGSize(width: 1280, height: 800))), "8.4k")
        XCTAssertEqual(fmt(TokenEstimator.projected(seconds: 72, area: CGSize(width: 760, height: 560))), "4.8k")
        let screen = CGSize(width: 1280, height: 800)
        XCTAssertEqual(fmt(TokenEstimator.projected(seconds: 134, area: screen)), "19.6k")
        XCTAssertEqual(fmt(TokenEstimator.projected(seconds: 400, area: screen)), "57.3k")
        XCTAssertEqual(fmt(TokenEstimator.projected(seconds: 665, area: screen)), "93.7k")
    }

    func testFrameSizeDownscalesLongSideTo1280AndKeepsEven() {
        XCTAssertEqual(TokenEstimator.frameSize(for: CGSize(width: 760, height: 560)), CGSize(width: 760, height: 560))
        XCTAssertEqual(TokenEstimator.frameSize(for: CGSize(width: 2560, height: 1600)), CGSize(width: 1280, height: 800))
        XCTAssertEqual(TokenEstimator.frameSize(for: CGSize(width: 1512, height: 982)), CGSize(width: 1280, height: 832))
        XCTAssertEqual(TokenEstimator.frameSize(for: CGSize(width: 391, height: 845)), CGSize(width: 392, height: 846))
    }

    func testULIDIsValidAndSortsByTime() {
        let a = ULID.make(date: Date(timeIntervalSince1970: 1_700_000_000))
        let b = ULID.make(date: Date(timeIntervalSince1970: 1_700_000_001))
        XCTAssertNotNil(a.range(of: "^[0-9A-HJKMNP-TV-Z]{26}$", options: .regularExpression))
        XCTAssertLessThan(a, b)
    }
}
