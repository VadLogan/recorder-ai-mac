import SwiftUI
import XCTest
@testable import Recorder

/// 033, 042: Point and Draw marks, words matched to marks, marks without words kept.
@MainActor
final class RecordingMarksTests: XCTestCase {
    /// Target at (100, 50), 400 × 300, Quartz global.
    let area = CGRect(x: 100, y: 50, width: 400, height: 300)

    func recorder(_ marks: RecordingMarks) -> InputRecorder {
        let input = InputRecorder(start: .now, area: { [area] in area })
        input.onClick = { click, _, own in marks.click(click, onOwnWindow: own) }
        return input
    }

    func testPointClickInsideTargetIsAMarkAndStillAClick() {
        let marks = RecordingMarks()
        let input = recorder(marks)
        input.record(.left, at: CGPoint(x: 180, y: 110))
        XCTAssertEqual(input.clicks.count, 1, "the click is recorded, and nothing stopped it reaching the app")
        XCTAssertEqual(marks.marks.count, 1)
        let m = marks.marks[0], c = input.clicks[0]
        XCTAssertEqual(m.kind, .click)
        XCTAssertEqual(m.point, CGPoint(x: 80, y: 60))
        XCTAssertEqual([m.t, m.point!.x, m.point!.y], [c.t, c.x, c.y], "same t, x, y as clicks.json")
    }

    func testNoPointMarkOutsideRightClickOwnWindowOrDraw() {
        let marks = RecordingMarks()
        let input = recorder(marks)
        input.record(.left, at: CGPoint(x: 20, y: 20))  // outside
        input.record(.right, at: CGPoint(x: 180, y: 110))
        input.record(.other, at: CGPoint(x: 180, y: 110))
        input.record(.left, at: CGPoint(x: 180, y: 110), onOwnWindow: true)  // on the HUD, a dot, an input
        marks.tool = .draw
        input.record(.left, at: CGPoint(x: 180, y: 110))  // with Draw (DrawTap swallows it in the app)
        XCTAssertEqual(input.clicks.count, 4, "outside the target isn't recorded at all")
        XCTAssertTrue(marks.marks.isEmpty)
    }

    func testDrawDragIsAStrokeAndNotPassed() {
        let marks = RecordingMarks()
        marks.tool = .draw
        let draw = DrawHandler(marks: marks, area: { [area] in area }, now: { 4.2 })
        XCTAssertEqual(draw.handle(.down, at: CGPoint(x: 200, y: 100), onOwnWindow: false), .swallow)
        XCTAssertEqual(draw.handle(.dragged, at: CGPoint(x: 203, y: 100), onOwnWindow: false), .swallow)
        XCTAssertTrue(marks.liveStroke.isEmpty, "under 4 pt it may still be a click")
        XCTAssertEqual(draw.handle(.dragged, at: CGPoint(x: 210, y: 104), onOwnWindow: false), .swallow)
        XCTAssertEqual(marks.liveStroke.count, 3, "only the stroke shows while dragging")
        XCTAssertTrue(marks.marks.isEmpty)
        XCTAssertEqual(draw.handle(.up, at: CGPoint(x: 260, y: 120), onOwnWindow: false), .swallow)
        XCTAssertEqual(marks.marks.count, 1)
        let m = marks.marks[0]
        XCTAssertEqual(m.kind, .drawing)
        XCTAssertEqual(m.t, 4.2)
        XCTAssertNil(m.point, "a stroke never gets a dot")
        XCTAssertEqual(m.stroke.first, CGPoint(x: 100, y: 50))
        XCTAssertEqual(m.bounds, CGRect(x: 100, y: 50, width: 60, height: 20))
        XCTAssertTrue(marks.liveStroke.isEmpty)
        XCTAssertEqual(marks.tool, .draw, "Draw stays on")
    }

    /// B-039: Draw only draws. A press that never moves is swallowed (no click reaches the app, no mark).
    func testDrawPressWithoutMovingIsSwallowedNoClickNoMark() {
        let marks = RecordingMarks()
        marks.tool = .draw
        let draw = DrawHandler(marks: marks, area: { [area] in area }, now: { 1 })
        XCTAssertEqual(draw.handle(.down, at: CGPoint(x: 200, y: 100), onOwnWindow: false), .swallow)
        XCTAssertEqual(draw.handle(.dragged, at: CGPoint(x: 202, y: 102), onOwnWindow: false), .swallow)
        XCTAssertEqual(draw.handle(.up, at: CGPoint(x: 202, y: 102), onOwnWindow: false), .swallow, "no replayed click")
        XCTAssertTrue(marks.marks.isEmpty)
        // Right and other buttons and scroll inside the target are swallowed too; outside it or on the HUD they pass.
        XCTAssertEqual(draw.handle(.other, at: CGPoint(x: 200, y: 100), onOwnWindow: false), .swallow)
        XCTAssertEqual(draw.handle(.other, at: CGPoint(x: 20, y: 20), onOwnWindow: false), .pass)
        XCTAssertEqual(draw.handle(.other, at: CGPoint(x: 200, y: 100), onOwnWindow: true), .pass)
        // Not held: outside, on Recorder's windows, or with Point.
        XCTAssertEqual(draw.handle(.down, at: CGPoint(x: 20, y: 20), onOwnWindow: false), .pass)
        XCTAssertEqual(draw.handle(.up, at: CGPoint(x: 20, y: 20), onOwnWindow: false), .pass)
        XCTAssertEqual(draw.handle(.down, at: CGPoint(x: 200, y: 100), onOwnWindow: true), .pass)
        XCTAssertEqual(draw.handle(.up, at: CGPoint(x: 200, y: 100), onOwnWindow: true), .pass, "the HUD's own click ends there")
        marks.tool = .point
        XCTAssertEqual(draw.handle(.down, at: CGPoint(x: 200, y: 100), onOwnWindow: false), .pass)
        XCTAssertEqual(draw.handle(.dragged, at: CGPoint(x: 260, y: 100), onOwnWindow: false), .pass)
        XCTAssertEqual(draw.handle(.other, at: CGPoint(x: 200, y: 100), onOwnWindow: false), .pass)
        XCTAssertTrue(marks.marks.isEmpty)
    }

    /// 045: blocked clicks in the target are reported (left press under 4 pt, right or other press); strokes, scroll,
    /// presses outside the target, on Recorder's windows or with Point are not.
    func testDrawReportsBlockedClicks() {
        let marks = RecordingMarks()
        marks.tool = .draw
        let draw = DrawHandler(marks: marks, area: { [area] in area }, now: { 1 })
        var blocked = 0
        draw.onBlocked = { blocked += 1 }
        let inside = CGPoint(x: 200, y: 100), outside = CGPoint(x: 20, y: 20)
        _ = draw.handle(.down, at: inside, onOwnWindow: false)
        XCTAssertEqual(blocked, 0, "not on press: it may become a stroke")
        _ = draw.handle(.dragged, at: CGPoint(x: 203, y: 100), onOwnWindow: false)
        _ = draw.handle(.up, at: CGPoint(x: 203, y: 100), onOwnWindow: false)
        XCTAssertEqual(blocked, 1, "left press released under 4 pt")
        _ = draw.handle(.press, at: inside, onOwnWindow: false)
        XCTAssertEqual(blocked, 2, "right or other press")
        // A stroke, scroll and other button events that aren't a press.
        _ = draw.handle(.down, at: inside, onOwnWindow: false)
        _ = draw.handle(.dragged, at: CGPoint(x: 240, y: 100), onOwnWindow: false)
        _ = draw.handle(.up, at: CGPoint(x: 240, y: 100), onOwnWindow: false)
        _ = draw.handle(.other, at: inside, onOwnWindow: false)
        // Outside, on Recorder's windows.
        for (p, own) in [(outside, false), (inside, true)] {
            _ = draw.handle(.down, at: p, onOwnWindow: own)
            _ = draw.handle(.up, at: p, onOwnWindow: own)
            _ = draw.handle(.press, at: p, onOwnWindow: own)
        }
        marks.tool = .point
        _ = draw.handle(.down, at: inside, onOwnWindow: false)
        _ = draw.handle(.up, at: inside, onOwnWindow: false)
        _ = draw.handle(.press, at: inside, onOwnWindow: false)
        XCTAssertEqual(blocked, 2)
        XCTAssertEqual(marks.marks.count, 1, "the stroke")
    }

    /// B-039: dragging appends to the live stroke and asks for one redraw; it never invalidates observers of the marks,
    /// so the finished marks (MarksLayer) don't re-render on every mouse event.
    func testDrawDragAppendsWithoutInvalidatingMarks() {
        let marks = RecordingMarks()
        marks.tool = .draw
        let draw = DrawHandler(marks: marks, area: { [area] in area }, now: { 1 })
        var redraws = 0
        draw.redraw = { redraws += 1 }
        final class Flag: @unchecked Sendable { var on = false }
        let invalidated = Flag()
        withObservationTracking { _ = marks.marks; _ = marks.tool } onChange: { invalidated.on = true }
        _ = draw.handle(.down, at: CGPoint(x: 200, y: 100), onOwnWindow: false)
        for i in 1...500 { _ = draw.handle(.dragged, at: CGPoint(x: 200 + CGFloat(i) * 0.5, y: 100), onOwnWindow: false) }
        XCTAssertFalse(invalidated.on, "a drag doesn't re-render the marks layer")
        XCTAssertEqual(marks.liveStroke.count, 501)
        XCTAssertEqual(marks.liveStroke.last, CGPoint(x: 350, y: 50))
        XCTAssertEqual(redraws, 492, "one redraw request per drawing drag event; AppKit coalesces them to the display")
        _ = draw.handle(.up, at: CGPoint(x: 460, y: 100), onOwnWindow: false)
        XCTAssertTrue(invalidated.on, "the finished stroke is a mark")
        XCTAssertEqual(marks.marks.last?.stroke.count, 502)
        XCTAssertTrue(marks.liveStroke.isEmpty)
    }

    /// B-047: with Draw on, a press on Recorder's own window (the HUD's Point, Stop) inside the target reaches it, down,
    /// drag and up. The tap's own CGEvent carries no window under the pointer, so this goes through the real tap path.
    func testDrawTapPassesPressOnOwnWindowInsideTarget() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first).frame
        let marks = RecordingMarks()
        marks.tool = .draw
        let tap = DrawTap(handler: DrawHandler(marks: marks, area: { CGRect(origin: .zero, size: screen.size) }, now: { 1 }))
        let hud = NSPanel(contentRect: NSRect(x: 300, y: 300, width: 120, height: 40), styleMask: [.borderless, .nonactivatingPanel],
                          backing: .buffered, defer: false)
        hud.isReleasedWhenClosed = false
        hud.orderFrontRegardless()
        defer { hud.close() }
        let cocoa = CGPoint(x: hud.frame.midX, y: hud.frame.midY)
        let global = CGPoint(x: cocoa.x, y: screen.height - cocoa.y)  // Quartz: y down from the primary screen's top
        func send(_ type: CGEventType, _ p: CGPoint) -> Bool {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)!
            return tap.handle(type, event) != nil
        }
        XCTAssertTrue(send(.leftMouseDown, global), "Point on the HUD gets the press")
        XCTAssertTrue(send(.leftMouseDragged, CGPoint(x: global.x + 10, y: global.y)))
        XCTAssertTrue(send(.leftMouseUp, CGPoint(x: global.x + 10, y: global.y)))
        XCTAssertTrue(marks.marks.isEmpty)
        hud.ignoresMouseEvents = true  // like the marks overlay and tooltips: not a window that takes clicks
        XCTAssertFalse(send(.leftMouseDown, global), "elsewhere in the target Draw still swallows")
        XCTAssertFalse(send(.leftMouseUp, global))
    }

    /// 042: clicking an existing mark is only the app's click, not a new mark (and nothing opens).
    func testPointClickOnAMarkIsJustAClick() {
        let marks = RecordingMarks()
        let input = recorder(marks)
        input.record(.left, at: CGPoint(x: 180, y: 110))
        input.record(.left, at: CGPoint(x: 183, y: 113))  // on mark 1's dot
        input.record(.left, at: CGPoint(x: 190, y: 110))  // beside it
        XCTAssertEqual(input.clicks.count, 3, "every click reaches the app and clicks.json")
        XCTAssertEqual(marks.marks.map(\.point), [CGPoint(x: 80, y: 60), CGPoint(x: 90, y: 60)])
    }

    func testPressesOnAMarkHitIt() {
        let marks = RecordingMarks()
        let dot = marks.click(Click(t: 1, x: 100, y: 100, button: .left), onOwnWindow: false)!
        let stroke = marks.addDrawing([CGPoint(x: 0, y: 200), CGPoint(x: 100, y: 200)], t: 2)!
        XCTAssertEqual(marks.hit(CGPoint(x: 104, y: 103)), dot.id)
        XCTAssertNil(marks.hit(CGPoint(x: 110, y: 100)))
        XCTAssertEqual(marks.hit(CGPoint(x: 50, y: 206)), stroke.id, "within 6 pt of the path")
        XCTAssertNil(marks.hit(CGPoint(x: 50, y: 207)))
        marks.tool = .draw
        let draw = DrawHandler(marks: marks, area: { CGRect(x: 0, y: 0, width: 400, height: 300) }, now: { 3 })
        XCTAssertEqual(draw.handle(.down, at: CGPoint(x: 50, y: 202), onOwnWindow: false), .swallow,
                       "B-039: with Draw a press on a mark is held too; it never reaches the app")
    }

    /// B-049: an app's helper windows (Safari's 66×20 one over the page, its 1728×33 strips) are never the window in front,
    /// or every mark was hidden or clipped to the helper.
    func testHelperWindowsAreNotAppWindows() {
        func info(_ id: Int, _ frame: CGRect, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
            // NSNumbers, as the window server gives them.
            [kCGWindowNumber as String: id as NSNumber, kCGWindowOwnerPID as String: 701 as NSNumber, kCGWindowLayer as String: layer as NSNumber,
             kCGWindowAlpha as String: alpha as NSNumber, kCGWindowBounds as String: frame.dictionaryRepresentation]
        }
        let windows = AppWindow.windows([
            info(2313, CGRect(x: 140, y: 99, width: 66, height: 20)),
            info(91, CGRect(x: 0, y: 0, width: 1728, height: 33)),
            info(852, CGRect(x: 748, y: 787, width: 106, height: 120), layer: 103),
            info(9, CGRect(x: 0, y: 0, width: 400, height: 400), alpha: 0),
            info(2310, CGRect(x: 124, y: 83, width: 1604, height: 928)),
        ])
        XCTAssertEqual(windows.map(\.id), [2310])
    }

    /// B-064: in full screen Chrome keeps strips as wide as the page over its top, one of them 149 pt high. The page is the
    /// window in front, whichever strip is over it. Another real window of the app, and another app's, still count.
    func testStripsOverAFullScreenPageAreNotTheFrontWindow() {
        func info(_ id: Int, _ frame: CGRect, pid: Int = 701) -> [String: Any] {
            [kCGWindowNumber as String: id as NSNumber, kCGWindowOwnerPID as String: pid as NSNumber, kCGWindowLayer as String: 0 as NSNumber,
             kCGWindowAlpha as String: 1.0 as NSNumber, kCGWindowBounds as String: frame.dictionaryRepresentation]
        }
        let page = info(3871, CGRect(x: 0, y: 114, width: 1728, height: 1003))
        XCTAssertEqual(AppWindow.windows([
            info(134, CGRect(x: 0, y: 0, width: 1728, height: 33)),
            info(4534, CGRect(x: 0, y: 33, width: 1728, height: 149)),
            info(3872, CGRect(x: 0, y: 33, width: 1728, height: 81)),
            page,
        ]).map(\.id), [3871])
        XCTAssertEqual(AppWindow.windows([info(1, CGRect(x: 0, y: 33, width: 1728, height: 149), pid: 9), page]).map(\.id), [1, 3871], "another app's")
        XCTAssertEqual(AppWindow.windows([info(1, CGRect(x: 0, y: 37, width: 1728, height: 700)), page]).map(\.id), [1, 3871], "a window of its own")
        XCTAssertEqual(AppWindow.windows([info(1, CGRect(x: 600, y: 114, width: 500, height: 149)), page]).map(\.id), [1, 3871], "a dialog")
    }

    /// B-049: a mark belongs to the window in front when it was made. It shows only while that window is in front, moves
    /// with it and is clipped to it; another window in front, or none, hides it.
    func testMarksShowOnlyOnTheirFrontWindow() {
        let marks = RecordingMarks()
        let w1 = AppWindow(id: 1, pid: 10, frame: CGRect(x: 150, y: 80, width: 300, height: 200))
        let w2 = AppWindow(id: 2, pid: 20, frame: CGRect(x: 120, y: 60, width: 200, height: 200))
        var front: AppWindow? = w1
        marks.lookupFront = { front }
        marks.lookupWindow = { _ in front }
        marks.refreshFront()
        marks.tool = .draw
        let draw = DrawHandler(marks: marks, area: { [area] in area }, now: { 1 })
        _ = draw.handle(.down, at: CGPoint(x: 200, y: 100), onOwnWindow: false)
        _ = draw.handle(.dragged, at: CGPoint(x: 260, y: 120), onOwnWindow: false)
        XCTAssertEqual(marks.liveWindow?.id, 1, "the live stroke is tied to the window in front at mouse-down")
        _ = draw.handle(.up, at: CGPoint(x: 260, y: 120), onOwnWindow: false)
        marks.tool = .point
        marks.click(Click(t: 2, x: 150, y: 100, button: .left), onOwnWindow: false, at: CGPoint(x: 250, y: 150))
        XCTAssertEqual(marks.marks.map(\.window?.id), [1, 1])
        XCTAssertEqual(marks.visible(in: area).marks.map(\.n), [1, 2])

        front = w2
        marks.refreshFront()
        XCTAssertTrue(marks.visible(in: area).marks.isEmpty, "another window in front hides them")
        XCTAssertNotNil(marks.click(Click(t: 3, x: 150, y: 100, button: .left), onOwnWindow: false, at: CGPoint(x: 250, y: 150)),
                        "a hidden mark of window 1 doesn't stop a dot on window 2")
        XCTAssertEqual(marks.visible(in: area).marks.map(\.n), [3])

        front = AppWindow(id: 1, pid: 10, frame: w1.frame.offsetBy(dx: 50, dy: 20))
        marks.refreshFront()
        let v = marks.visible(in: area)
        XCTAssertEqual(v.marks.map(\.n), [1, 2], "back to window 1 shows them again")
        XCTAssertEqual(v.marks[0].mark.stroke.first, CGPoint(x: 150, y: 70), "moved with the window")
        XCTAssertEqual(v.marks[1].mark.point, CGPoint(x: 200, y: 120))
        XCTAssertEqual(v.clip, CGRect(x: 100, y: 50, width: 300, height: 200), "clipped to the window, area points")
        XCTAssertEqual(marks.marks[1].point, CGPoint(x: 150, y: 100), "the recorded mark itself is unchanged")

        front = nil
        marks.refreshFront()
        XCTAssertTrue(marks.visible(in: area).marks.isEmpty, "window closed: hidden")
    }

    /// B-066: a mark belongs to the content it was made on. It moves when that scrolls, hides while it is out of sight and
    /// comes back with it; a mark on content that doesn't scroll stays. The recorded mark itself never changes.
    func testMarksScrollWithTheirContent() {
        let marks = RecordingMarks()
        let w = AppWindow(id: 1, pid: 10, frame: area)
        marks.lookupFront = { w }
        marks.lookupWindow = { _ in w }
        marks.refreshFront()
        func click(_ x: Double, _ y: Double) -> RecordingMarks.Mark {
            marks.click(Click(t: 1, x: x, y: y, button: .left), onOwnWindow: false, at: CGPoint(x: area.minX + x, y: area.minY + y))!
        }
        let dot = click(80, 200), fixed = click(80, 20)
        let stroke = marks.addDrawing([CGPoint(x: 50, y: 220), CGPoint(x: 90, y: 220)], t: 2, window: .init(w, areaOrigin: area.origin))!
        let page = CGRect(x: 0, y: 40, width: 400, height: 260)
        func scroll(_ dy: CGFloat, inSight: Bool = true) {
            for m in [dot, stroke] { marks.place(m.id, .init(shift: CGVector(dx: 0, dy: dy), inSight: inSight, viewport: page, lags: false)) }
        }
        scroll(-120)
        XCTAssertEqual(marks.visible(in: area).marks.map(\.n), [1, 2, 3])
        XCTAssertEqual(marks.visible(in: area).marks[0].mark.point, CGPoint(x: 80, y: 80), "scrolled with the page")
        XCTAssertEqual(marks.visible(in: area).marks[1].mark.point, CGPoint(x: 80, y: 20), "not on the page: stays")
        XCTAssertEqual(marks.visible(in: area).marks[2].mark.stroke, [CGPoint(x: 50, y: 100), CGPoint(x: 90, y: 100)])
        XCTAssertEqual(marks.visible(in: area).marks[0].clip, page, "never drawn over the toolbar above the page")
        XCTAssertNil(marks.visible(in: area).marks[1].clip)
        XCTAssertEqual(marks.hit(CGPoint(x: 80, y: 80), on: dot.window), dot.id, "a click on the dot where it is now")
        XCTAssertNil(marks.hit(CGPoint(x: 80, y: 200), on: dot.window), "nothing where it was: a new mark can go there")

        let later = click(300, 100)
        XCTAssertEqual(later.earlier?[stroke.id], CGVector(dx: 0, dy: -120), "where the drawing was when this mark was made")

        scroll(-400, inSight: false)
        XCTAssertEqual(marks.visible(in: area).marks.map(\.n), [2, 4], "scrolled out of sight: hidden")
        XCTAssertNil(marks.hit(CGPoint(x: 80, y: 80), on: dot.window))
        XCTAssertNil(click(300, 140).earlier?[stroke.id], "not on that mark's still")

        scroll(0)
        XCTAssertEqual(marks.visible(in: area).marks.map(\.n), [1, 2, 3, 4, 5], "scrolled back: shown again")
        XCTAssertEqual(marks.visible(in: area).marks[0].mark.point, CGPoint(x: 80, y: 200))
        XCTAssertEqual(marks.marks[0].point, CGPoint(x: 80, y: 200), "the recorded mark is unchanged")
        XCTAssertEqual(marks.marks[1].id, fixed.id)
    }

    /// B-066: Chrome reports scrolled positions up to half a second late, so its marks hide while the page scrolls.
    func testMarksOnLateContentHideWhileItScrolls() {
        let marks = RecordingMarks()
        let m = marks.click(Click(t: 1, x: 80, y: 60, button: .left), onOwnWindow: false)!
        marks.place(m.id, .init(shift: .zero, inSight: true, viewport: area, lags: true))
        marks.scrolling = true
        XCTAssertTrue(marks.visible(in: area).marks.isEmpty)
        marks.scrolling = false
        XCTAssertEqual(marks.visible(in: area).marks.count, 1)
        marks.place(m.id, .init(shift: .zero, inSight: true, viewport: area, lags: false))
        marks.scrolling = true
        XCTAssertEqual(marks.visible(in: area).marks.count, 1, "Safari and native apps report it at once: marks follow live")
    }

    /// B-066: scrolling another window doesn't touch the marks.
    func testOnlyAScrollOverTheMarkedWindowCounts() {
        let marks = RecordingMarks()
        marks.lookupFront = { [area] in AppWindow(id: 1, pid: 10, frame: area) }
        marks.refreshFront()
        let follower = ContentFollower(marks: marks)
        defer { follower.close() }
        follower.scrolled(at: CGPoint(x: 600, y: 100))
        XCTAssertFalse(marks.scrolling)
        follower.scrolled(at: CGPoint(x: 200, y: 100))
        XCTAssertTrue(marks.scrolling)
    }

    /// B-066: how far an element moved, from its frame when the mark was made and now. Numbers as measured in Chrome 159
    /// (viewport 713 pt high from y 147), which cuts frames off at the viewport, and in WebKit and AppKit, which don't.
    func testShiftOfAScrolledElement() {
        let page = CGRect(x: 40, y: 147, width: 800, height: 713)
        func shift(_ a: CGRect, _ b: CGRect, cuts: Bool = true) -> CGFloat? { ContentAnchor.shift(from: a, to: b, viewport: page, cuts: cuts)?.dy }
        let text = CGRect(x: 60, y: 669, width: 89, height: 19)
        XCTAssertEqual(shift(text, text.offsetBy(dx: 0, dy: -388)), -388)
        XCTAssertNil(shift(text, CGRect(x: 60, y: 147, width: 89, height: 1)), "out of sight: Chrome leaves it at the edge, 1 pt high")
        let card = CGRect(x: 60, y: 300, width: 745, height: 200)
        XCTAssertEqual(shift(card, CGRect(x: 60, y: 147, width: 745, height: 53)), -300, "cut at the top: the bottom edge tells")
        XCTAssertEqual(shift(card, CGRect(x: 60, y: 760, width: 745, height: 100)), 460, "cut at the bottom: the top edge tells")
        let cut = CGRect(x: 60, y: 147, width: 745, height: 53)
        XCTAssertEqual(shift(cut, CGRect(x: 60, y: 200, width: 745, height: 200)), 200, "marked while cut at the top, then scrolled into view")
        XCTAssertEqual(shift(card, CGRect(x: 60, y: 280, width: 745, height: 260)), -20, "it grew: its top edge tells")
        let list = CGRect(x: 40, y: 147, width: 800, height: 9100)
        XCTAssertEqual(shift(list, CGRect(x: 40, y: -1473, width: 800, height: 8401), cuts: false), -1620, "AppKit re-estimates a long text's height")
        XCTAssertEqual(shift(text, CGRect(x: 60, y: -951, width: 89, height: 19), cuts: false), -1620)

        XCTAssertFalse(ContentAnchor.isUsable(page, viewport: page), "fills the page: it never seems to move")
        XCTAssertFalse(ContentAnchor.isUsable(CGRect(x: 60, y: 147, width: 89, height: 1), viewport: page))
        XCTAssertTrue(ContentAnchor.isUsable(text, viewport: page))
        XCTAssertTrue(ContentAnchor.isUsable(list, viewport: page), "longer than the page: its real frame")
    }

    func testSaidIsSplitByMarkTimes() {
        let t = [TranscriptSegment(start: 0, end: 2, text: "Before."), TranscriptSegment(start: 3, end: 5, text: "First."),
                 TranscriptSegment(start: 5.5, end: 6, text: "Also first."), TranscriptSegment(start: 9, end: 12, text: "Last.")]
        XCTAssertEqual(MarkWords.said([2.5, 8], t), ["First. Also first.", "Last."])
        XCTAssertEqual(MarkWords.said([], t), [])
        XCTAssertEqual(MarkWords.said([20], t), [""])
    }

    /// 042: no mark is dropped for having no words; filler is blanked; no `typed`.
    func testMarksWithoutWordsAreKept() {
        let marks = RecordingMarks()
        for t in [1.0, 4, 7, 10] { marks.click(Click(t: t, x: t * 10, y: t * 10, button: .left), onOwnWindow: false) }
        let transcript = [TranscriptSegment(start: 1.5, end: 3, text: "Thank you."),  // mark 1: filler only
                          TranscriptSegment(start: 4.5, end: 6, text: "This label is wrong."),
                          TranscriptSegment(start: 7.5, end: 9, text: "[BLANK_AUDIO]")]  // mark 3: noise; mark 4: nothing
        let kept = MarkWords.match(marks.marks, transcript)
        XCTAssertEqual(kept.map(\.entry.n), [1, 2, 3, 4])
        XCTAssertEqual(kept.map(\.entry.t), [1, 4, 7, 10])
        XCTAssertEqual(kept.map(\.entry.said), ["", "This label is wrong.", "", ""])
        XCTAssertEqual(kept.map(\.entry.fix), ["", "This label is wrong.", "", ""])
        XCTAssertEqual(kept.map(\.entry.typed), [nil, nil, nil, nil])
        XCTAssertEqual(kept.map(\.entry.still), ["stills/1.jpg", "stills/2.jpg", "stills/3.jpg", "stills/4.jpg"])
    }
}

/// Designs 1–2 (as 042 changes them) rendered offscreen for review. Skipped unless RECORDER_SNAPSHOTS names an output folder.
@MainActor
final class MarksSnapshotTests: XCTestCase {
    func testMarksOverATarget() throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        let marks = RecordingMarks()
        marks.click(Click(t: 1, x: 175, y: 114, button: .left), onOwnWindow: false)
        marks.click(Click(t: 3, x: 351, y: 114, button: .left), onOwnWindow: false)
        marks.click(Click(t: 5, x: 457, y: 225, button: .left), onOwnWindow: false) {
            .init(role: "image", label: "Storage")
        }
        marks.addDrawing([CGPoint(x: 130, y: 358), CGPoint(x: 250, y: 344), CGPoint(x: 300, y: 356), CGPoint(x: 200, y: 372),
                          CGPoint(x: 128, y: 360)], t: 8)
        marks.liveStroke = [CGPoint(x: 460, y: 180), CGPoint(x: 410, y: 200), CGPoint(x: 420, y: 250), CGPoint(x: 500, y: 255)]
        let size = CGSize(width: 620, height: 400)
        func scene(_ layer: MarksLayer) -> some View {
            VStack(spacing: 16) {
                ZStack(alignment: .topLeading) {
                    Color.white
                    Text("Cloud Console · Service map").font(.headline).foregroundStyle(.black).padding(16)
                    layer
                    Live(marks: marks).frame(width: size.width, height: size.height)
                }
                .frame(width: size.width, height: size.height)
                .overlay(Rectangle().strokeBorder(Color(red: 0.9, green: 0.28, blue: 0.3), lineWidth: 3))
                HUDContent(elapsed: 42, status: RecordingStatus(length: .ok, voice: []), micLevel: 0.6, tokens: 3400, clicks: 5,
                           animated: false, tool: marks.tool, stop: {})
            }
            .padding(30)
            .background(Color(red: 0.81, green: 0.83, blue: 0.85))
        }
        marks.tool = .draw
        try snap(scene(MarksLayer(marks: marks, size: size)), "042-draw", dir)
        marks.tool = .point
        marks.liveStroke = []
        try snap(scene(MarksLayer(marks: marks, size: size)), "042-point", dir)
    }

    /// The overlay's live stroke view, as MarksOverlay stacks it over MarksLayer.
    struct Live: NSViewRepresentable {
        let marks: RecordingMarks
        func makeNSView(context: Context) -> LiveStrokeView { LiveStrokeView(marks: marks) }
        func updateNSView(_ view: LiveStrokeView, context: Context) {}
    }

    func snap(_ view: some View, _ name: String, _ dir: String) throws {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        window.close()
    }
}
