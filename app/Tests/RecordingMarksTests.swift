import SwiftUI
import XCTest
@testable import Recorder

/// 033: Point and Draw marks, live / empty state, words matched to marks.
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
        input.record(.left, at: CGPoint(x: 180, y: 110))  // a Draw click replayed to the app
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

    func testDrawPressWithoutMovingIsReplayedAsAClick() {
        let marks = RecordingMarks()
        marks.tool = .draw
        let draw = DrawHandler(marks: marks, area: { [area] in area }, now: { 1 })
        XCTAssertEqual(draw.handle(.down, at: CGPoint(x: 200, y: 100), onOwnWindow: false), .swallow)
        XCTAssertEqual(draw.handle(.dragged, at: CGPoint(x: 202, y: 102), onOwnWindow: false), .swallow)
        XCTAssertEqual(draw.handle(.up, at: CGPoint(x: 202, y: 102), onOwnWindow: false), .replay)
        XCTAssertTrue(marks.marks.isEmpty)
        // Not held: outside, on Recorder's windows, or with Point.
        XCTAssertEqual(draw.handle(.down, at: CGPoint(x: 20, y: 20), onOwnWindow: false), .pass)
        XCTAssertEqual(draw.handle(.up, at: CGPoint(x: 20, y: 20), onOwnWindow: false), .pass)
        XCTAssertEqual(draw.handle(.down, at: CGPoint(x: 200, y: 100), onOwnWindow: true), .pass)
        marks.tool = .point
        XCTAssertEqual(draw.handle(.down, at: CGPoint(x: 200, y: 100), onOwnWindow: false), .pass)
        XCTAssertEqual(draw.handle(.dragged, at: CGPoint(x: 260, y: 100), onOwnWindow: false), .pass)
        XCTAssertTrue(marks.marks.isEmpty)
    }

    func testLiveFromTypingOrVoiceAfterTheMark() {
        let marks = RecordingMarks()
        let a = marks.click(Click(t: 1, x: 10, y: 10, button: .left), onOwnWindow: false)!
        let b = marks.click(Click(t: 3, x: 20, y: 20, button: .left), onOwnWindow: false)!
        marks.heard(at: 0.5)  // before any mark
        XCTAssertEqual(marks.marks.map(\.isLive), [false, false])
        XCTAssertEqual(marks.marks[0].tooltip, "Click to add what to change here")
        XCTAssertEqual(marks.marks[0].accessibilityLabel(1), "Mark 1, point, no note")
        marks.heard(at: 2)
        XCTAssertEqual(marks.marks.map(\.isLive), [true, false], "speech between mark 1 and 2 is mark 1's")
        XCTAssertTrue(marks.marks[0].tooltip.hasPrefix("You said something here"))
        marks.type("  ", of: b.id)
        XCTAssertFalse(marks.marks[1].isLive, "blank typing isn't a note")
        marks.type("Make it green", of: b.id)
        XCTAssertEqual(marks.marks.map(\.isLive), [true, true])
        XCTAssertEqual(marks.marks[1].tooltip, "Make it green")
        XCTAssertEqual(marks.marks[1].accessibilityLabel(2), "Mark 2, point")
        marks.open = a.id
        marks.remove(a.id)
        XCTAssertNil(marks.open)
        XCTAssertEqual(marks.number(of: b.id), 1)
    }

    func testHoverAndPressesOnAMarkHitIt() {
        let marks = RecordingMarks()
        let dot = marks.click(Click(t: 1, x: 100, y: 100, button: .left), onOwnWindow: false)!
        let stroke = marks.addDrawing([CGPoint(x: 0, y: 200), CGPoint(x: 100, y: 200)], t: 2)!
        XCTAssertEqual(marks.hit(CGPoint(x: 104, y: 103)), dot.id)
        XCTAssertNil(marks.hit(CGPoint(x: 110, y: 100)))
        XCTAssertEqual(marks.hit(CGPoint(x: 50, y: 206)), stroke.id, "within 6 pt of the path")
        XCTAssertNil(marks.hit(CGPoint(x: 50, y: 207)))
        marks.tool = .draw
        let draw = DrawHandler(marks: marks, area: { CGRect(x: 0, y: 0, width: 400, height: 300) }, now: { 3 })
        XCTAssertEqual(draw.handle(.down, at: CGPoint(x: 50, y: 202), onOwnWindow: false), .pass,
                       "a press on a mark is the mark's click, not a new stroke")
    }

    func testSaidIsSplitByMarkTimes() {
        let t = [TranscriptSegment(start: 0, end: 2, text: "Before."), TranscriptSegment(start: 3, end: 5, text: "First."),
                 TranscriptSegment(start: 5.5, end: 6, text: "Also first."), TranscriptSegment(start: 9, end: 12, text: "Last.")]
        XCTAssertEqual(MarkWords.said([2.5, 8], t), ["First. Also first.", "Last."])
        XCTAssertEqual(MarkWords.said([], t), [])
        XCTAssertEqual(MarkWords.said([20], t), [""])
    }

    func testFillerOnlyMarksAreDroppedAndTheRestRenumbered() {
        let marks = RecordingMarks()
        for t in [1.0, 4, 7, 10] { marks.click(Click(t: t, x: t, y: t, button: .left), onOwnWindow: false) }
        marks.type("Typed fix", of: marks.marks[2].id)
        let transcript = [TranscriptSegment(start: 1.5, end: 3, text: "Thank you."),  // mark 1: filler only
                          TranscriptSegment(start: 4.5, end: 6, text: "This label is wrong."),
                          TranscriptSegment(start: 7.5, end: 9, text: "[BLANK_AUDIO]")]  // mark 3: typed wins
        let kept = MarkWords.match(marks.marks, transcript)
        XCTAssertEqual(kept.map(\.entry.n), [1, 2])
        XCTAssertEqual(kept.map(\.entry.t), [4, 7])
        XCTAssertEqual(kept.map(\.entry.fix), ["This label is wrong.", "Typed fix"])
        XCTAssertEqual(kept.map(\.entry.said), ["This label is wrong.", ""])
        XCTAssertEqual(kept.map(\.entry.typed), [nil, "Typed fix"])
        XCTAssertEqual(kept.map(\.entry.still), ["stills/1.jpg", "stills/2.jpg"])
        XCTAssertTrue(MarkWords.match(Array(marks.marks.prefix(1)), [transcript[0], transcript[2]]).isEmpty, "all dropped")
    }
}

/// Designs 1–3 rendered offscreen for review. Skipped unless RECORDER_SNAPSHOTS names an output folder.
@MainActor
final class MarksSnapshotTests: XCTestCase {
    func testMarksOverATarget() throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        let marks = RecordingMarks()
        marks.click(Click(t: 1, x: 175, y: 114, button: .left), onOwnWindow: false)
        marks.heard(at: 2)
        marks.click(Click(t: 3, x: 351, y: 114, button: .left), onOwnWindow: false)
        let three = marks.click(Click(t: 5, x: 457, y: 225, button: .left), onOwnWindow: false) {
            .init(role: "image", label: "Storage")
        }!
        marks.heard(at: 6)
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
                }
                .frame(width: size.width, height: size.height)
                .overlay(Rectangle().strokeBorder(Color(red: 0.9, green: 0.28, blue: 0.3), lineWidth: 3))
                HUDContent(elapsed: 42, status: RecordingStatus(length: .ok, voice: []), micLevel: 0.6, tokens: 3400, clicks: 5,
                           animated: false, tool: marks.tool, stop: {})
            }
            .padding(30)
            .background(Color(red: 0.81, green: 0.83, blue: 0.85))
        }
        marks.hovered = three.id
        try snap(scene(MarksLayer(marks: marks, size: size, close: {})), "033-point-tooltip", dir)
        marks.tool = .draw
        marks.hovered = marks.marks[3].id
        try snap(scene(MarksLayer(marks: marks, size: size, close: {})), "033-draw", dir)
        marks.tool = .point
        marks.liveStroke = []
        marks.type("Make this cloud green when healthy, red when failing", of: three.id)
        marks.open = three.id
        marks.hovered = nil
        try snap(scene(MarksLayer(marks: marks, size: size, close: {})), "033-input", dir)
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
