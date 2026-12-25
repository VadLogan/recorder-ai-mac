import AppKit
import XCTest
@testable import Recorder

/// B-068: marks on a map stay on their place on it when it is dragged.
@MainActor
final class PictureMotionTests: XCTestCase {
    private nonisolated static let area = CGRect(x: 0, y: 33, width: 900, height: 600)
    /// The map's place in the window; left of it is a sidebar, and a legend lies on it.
    private nonisolated static let pane = CGRect(x: 250, y: 60, width: 620, height: 480)
    private var area: CGRect { Self.area }

    /// The window with the map moved by `d` (and zoomed).
    private func screen(_ d: CGVector, zoom: CGFloat = 1) -> CVPixelBuffer {
        var buffer: CVPixelBuffer!
        CVPixelBufferCreate(nil, Int(area.width), Int(area.height), kCVPixelFormatType_32BGRA, nil, &buffer)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let c = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(area.width), height: Int(area.height), bitsPerComponent: 8,
                          bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        c.translateBy(x: 0, y: area.height)
        c.scaleBy(x: 1, y: -1)
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(origin: .zero, size: area.size))
        c.saveGState()
        c.clip(to: Self.pane)
        c.translateBy(x: Self.pane.midX + d.dx, y: Self.pane.midY + d.dy)
        c.scaleBy(x: zoom, y: zoom)
        var seed: UInt64 = 7
        func random(_ n: CGFloat) -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 40) / CGFloat(1 << 24) * n }
        for _ in 0..<500 {
            c.setStrokeColor(gray: random(0.8), alpha: 1)
            let p = CGPoint(x: random(3000) - 1500, y: random(2400) - 1200)
            c.move(to: p)
            c.addLine(to: CGPoint(x: p.x + random(160) - 80, y: p.y + random(160) - 80))
            c.strokePath()
        }
        c.restoreGState()
        for y in stride(from: 80, to: 500, by: 14) {
            c.setFillColor(gray: 0.2, alpha: 1)
            c.fill(CGRect(x: 20, y: y, width: 180, height: 6))
        }
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(x: 740, y: 80, width: 110, height: 150))
        c.setFillColor(gray: 0, alpha: 1)
        for y in stride(from: 90, to: 220, by: 14) { c.fill(CGRect(x: 750, y: y, width: 80, height: 5)) }
        return buffer
    }

    /// Any two different elements do: only which one it is matters here.
    private func pane(_ id: pid_t, _ frame: CGRect) -> ContentAnchor.Pane {
        .init(element: AXUIElementCreateApplication(id), frame: frame, shown: frame, bare: true)
    }

    func testHowFarAPictureMoved() throws {
        func motion(_ b: CVPixelBuffer) throws -> PictureMotion { try XCTUnwrap(PictureMotion(b, pane: Self.pane, area: area.size)) }
        let key = try motion(screen(.zero))
        for d in [CGVector(dx: 9, dy: 0), CGVector(dx: -120, dy: 0), CGVector(dx: 70, dy: -45), CGVector(dx: 3, dy: 130)] {
            guard case .moved(let m) = key.shift(to: try motion(screen(d))) else { XCTFail("\(d) not seen"); continue }
            XCTAssertEqual(m.dx, d.dx, accuracy: 1, "\(d)")
            XCTAssertEqual(m.dy, d.dy, accuracy: 1, "\(d)")
        }
        XCTAssertEqual(key.shift(to: try motion(screen(.zero))), .still)
        XCTAssertEqual(key.shift(to: try motion(screen(.zero, zoom: 2))), .lost, "zoomed")
    }

    /// The bug: Accessibility says the map is one element that never moves. Recording 01MAP7ZVP0AXCW2896TRJE47CY, 0:45–1:06.
    func testMarksStayOnTheirPlaceOnADraggedMap() async throws {
        let marks = RecordingMarks(), tracker = PictureTracker()
        let w = AppWindow(id: 0, pid: 10, frame: area)
        marks.lookupFront = { w }
        marks.lookupWindow = { _ in w }
        marks.refreshFront()
        let follower = ContentFollower(marks: marks, area: { Self.area }, tracker: tracker)
        defer { follower.close() }
        let map = pane(1, Self.pane), sidebar = pane(2, CGRect(x: 0, y: 60, width: 250, height: 480))
        follower.find = { p, _ in
            if p == CGPoint(x: 550, y: 275) { return .init() }  // the drawing's middle: Chrome was still building the page (seen live)
            return .init(pane: Self.pane.contains(p) ? map : sidebar)
        }
        func show(_ d: CGVector, zoom: CGFloat = 1) { let b = screen(d, zoom: zoom); tracker.queue.sync { tracker.frame(b) } }
        func wait(_ what: String, _ done: () -> Bool) async throws {
            for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(done(), what)
        }
        func click(_ x: Double, _ y: Double) -> RecordingMarks.Mark {
            marks.click(Click(t: 1, x: x, y: y, button: .left), onOwnWindow: false, at: CGPoint(x: x, y: y + area.minY))!
        }
        func at(_ m: RecordingMarks.Mark) -> CGPoint? {
            marks.visible(in: area).marks.first { $0.mark.id == m.id }.map { v in v.mark.point ?? v.mark.stroke[0] }
        }
        func isAt(_ m: RecordingMarks.Mark, _ x: Double, _ y: Double) -> Bool { at(m).map { hypot($0.x - x, $0.y - y) < 3 } ?? false }

        show(.zero)
        let drawing = marks.addDrawing([CGPoint(x: 500, y: 250), CGPoint(x: 600, y: 300)], t: 1, window: .init(w, areaOrigin: area.origin))!
        let side = click(100, 200)
        try await wait("found what they are on") { marks.marks.allSatisfy { $0.content != nil } }

        // A drag to the right, in steps as the frames come. The press that starts it is a mark too.
        follower.pressed(at: CGPoint(x: 400, y: 300))
        let grab = click(400, 267)
        follower.dragged(to: CGPoint(x: 420, y: 300))
        for x in stride(from: 60, through: 300, by: 60) {
            show(CGVector(dx: x, dy: 0))
            try await wait("follows the drag at \(x)") { isAt(drawing, 500 + Double(x), 250) }
        }
        try await wait("the grabbed place moves too") { isAt(grab, 700, 267) }
        XCTAssertTrue(isAt(side, 100, 200), "not on the map: stays")
        XCTAssertEqual(try XCTUnwrap(marks.marks[2].earlier?[drawing.id]).dx, 0, accuracy: 3, "that mark's still is from before the drag")
        XCTAssertEqual(marks.visible(in: area).marks[0].clip, Self.pane, "never drawn over the sidebar")
        follower.released()

        // Back to the left, past where it was: the drawing leaves the map's view, cut off at its edge.
        follower.pressed(at: CGPoint(x: 700, y: 300))
        follower.dragged(to: CGPoint(x: 680, y: 300))
        for x in stride(from: 240, through: -300, by: -60) {
            show(CGVector(dx: x, dy: 0))
            try await wait("follows it back at \(x)") { isAt(drawing, 500 + Double(x), 250) }
        }
        XCTAssertNil(marks.hit(CGPoint(x: 200, y: 250), on: drawing.window), "nothing to hit outside the map")

        // Zoomed, its place isn't known; zoomed back, it is.
        show(CGVector(dx: -300, dy: 0), zoom: 2)
        try await wait("hides when zoomed") { at(drawing) == nil }
        XCTAssertTrue(isAt(side, 100, 200))
        show(CGVector(dx: -300, dy: 0))
        try await wait("shows again") { isAt(drawing, 200, 250) }
        follower.released()
    }

    /// A page scroll moves the map's element, which Accessibility reports: what is seen moving isn't added to that.
    func testAScrolledPageIsNotCountedTwice() async throws {
        let marks = RecordingMarks(), tracker = PictureTracker()
        let w = AppWindow(id: 0, pid: 10, frame: area)
        marks.lookupFront = { w }
        marks.lookupWindow = { _ in w }
        marks.refreshFront()
        let follower = ContentFollower(marks: marks, area: { Self.area }, tracker: tracker)
        defer { follower.close() }
        let map = pane(1, Self.pane)
        follower.find = { _, _ in .init(pane: map) }
        tracker.queue.sync { [b = screen(.zero)] in tracker.frame(b) }
        marks.click(Click(t: 1, x: 500, y: 300, button: .left), onOwnWindow: false, at: CGPoint(x: 500, y: 333))
        for _ in 0..<200 where marks.marks[0].content == nil { try await Task.sleep(for: .milliseconds(10)) }
        follower.scrolled(at: CGPoint(x: 500, y: 333))
        for _ in 0..<100 where marks.marks[0].content?.picture == .zero {
            tracker.queue.sync { [b = screen(CGVector(dx: 0, dy: -70))] in tracker.frame(b) }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(try XCTUnwrap(marks.marks[0].content).moved.dy, -70, accuracy: 2, "a canvas scrolled by the wheel")
        var content = try XCTUnwrap(marks.marks[0].content)
        content.shift = CGVector(dx: 0, dy: -70)
        marks.place(marks.marks[0].id, content)
        for _ in 0..<200 where marks.scrolling { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(marks.marks[0].content?.moved, CGVector(dx: 0, dy: -70), "the page scrolled")
    }
}
