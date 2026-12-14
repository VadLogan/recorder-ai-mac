import AppKit
import CoreGraphics
import Foundation

/// The HUD's mark tool (033). Point at every recording start; there is no "off".
enum MarkTool: String, CaseIterable, Sendable { case point = "Point", draw = "Draw" }

/// Marks made while recording (031/033): a left click inside the target with Point, a stroke with Draw.
/// Coordinates are points from the capture area's top-left, as in `clicks.json`; times are seconds from the start.
/// `said` is filled after Stop (`MarkWords`); while recording a mark is live when typed into or the mic heard speech after it.
@Observable @MainActor
final class RecordingMarks {
    struct Mark: Identifiable, Equatable, Sendable {
        var id = UUID()
        let kind: RecordingMark.Kind
        let t: Double
        var point: CGPoint?
        /// A drawing's stroke, in the order drawn.
        var stroke: [CGPoint] = []
        var element: RecordingMark.Element?
        var typed = ""
        /// The microphone heard speech above 011's "too quiet" level between this mark and the next.
        var heard = false

        var typedText: String { typed.trimmingCharacters(in: .whitespacesAndNewlines) }
        var isLive: Bool { heard || !typedText.isEmpty }

        var bounds: CGRect? {
            guard let x0 = stroke.map(\.x).min(), let y0 = stroke.map(\.y).min(),
                  let x1 = stroke.map(\.x).max(), let y1 = stroke.map(\.y).max() else { return nil }
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }

        /// Hover text (033 "States and tooltip"), after "Mark n · ".
        var tooltip: String {
            !typedText.isEmpty ? typedText
                : heard ? "You said something here; it’s written out after Stop. Click to type instead."
                : "Click to add what to change here"
        }

        func accessibilityLabel(_ n: Int) -> String {
            "Mark \(n), \(kind == .click ? "point" : "drawing")\(isLive ? "" : ", no note")"
        }
    }

    var tool = MarkTool.point
    private(set) var marks: [Mark] = []
    /// The mark whose input is open.
    var open: UUID?
    /// The Draw stroke being dragged, not yet a mark.
    var liveStroke: [CGPoint] = []
    /// The mark under the pointer (its tooltip shows). Set from the pointer's position, so it works while another app is active.
    var hovered: UUID?

    /// Within this of a dot's centre or a stroke's path, the pointer is on the mark (033: 6 pt around a stroke).
    static let reach: CGFloat = 6

    /// The topmost mark at an area point, if any.
    func hit(_ p: CGPoint) -> UUID? {
        marks.last { m in
            if let c = m.point { return hypot(p.x - c.x, p.y - c.y) <= Self.reach }
            return zip(m.stroke, m.stroke.dropFirst()).contains { Self.distance(p, $0, $1) <= Self.reach }
        }?.id
    }

    /// Distance from `p` to the segment a–b.
    nonisolated static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = dx * dx + dy * dy
        let t = len == 0 ? 0 : min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    func number(of id: UUID) -> Int? { marks.firstIndex { $0.id == id }.map { $0 + 1 } }

    /// A click InputRecorder kept (inside the target). With Point, a left click not on Recorder's own windows is a mark,
    /// at the click's own time and point so it matches `clicks.json`. The click itself always reaches the app.
    @discardableResult
    func click(_ click: Click, onOwnWindow: Bool, element: () -> RecordingMark.Element? = { nil }) -> Mark? {
        guard tool == .point, click.button == .left, !onOwnWindow else { return nil }
        marks.append(Mark(kind: .click, t: click.t, point: CGPoint(x: click.x, y: click.y), element: element()))
        return marks.last
    }

    /// A finished Draw stroke, area points. Draw stays selected.
    @discardableResult
    func addDrawing(_ stroke: [CGPoint], t: Double) -> Mark? {
        liveStroke = []
        guard stroke.count > 1 else { return nil }
        marks.append(Mark(kind: .drawing, t: t, stroke: stroke))
        return marks.last
    }

    func type(_ text: String, of id: UUID) {
        guard let i = marks.firstIndex(where: { $0.id == id }) else { return }
        marks[i].typed = text
    }

    func remove(_ id: UUID) {
        if open == id { open = nil }
        if hovered == id { hovered = nil }
        marks.removeAll { $0.id == id }
    }

    /// Speech heard at `time`: the latest mark made before it becomes live.
    func heard(at time: Double) {
        guard let i = marks.lastIndex(where: { $0.t <= time }), !marks[i].heard else { return }
        marks[i].heard = true
    }
}

/// Draw (033): an active event tap holds a left press inside the target. Past 4 pt the drag is a stroke and never reaches
/// the app; released before that, the held press is replayed as a normal click. Pure, so it is tested without a tap.
@MainActor
final class DrawHandler {
    enum Event { case down, dragged, up }
    /// `.replay`: post the held mouse-down, then let this mouse-up through.
    enum Action: Equatable { case pass, swallow, replay }

    static let threshold: CGFloat = 4

    let marks: RecordingMarks
    /// Capture area in Quartz global points, now (window mode follows the window).
    let area: () -> CGRect?
    let now: () -> Double
    private var press: (area: CGRect, path: [CGPoint], drawing: Bool)?

    init(marks: RecordingMarks, area: @escaping () -> CGRect?, now: @escaping () -> Double) {
        self.marks = marks
        self.area = area
        self.now = now
    }

    var isHolding: Bool { press != nil }

    /// `global` is the left button event's location in Quartz global points.
    func handle(_ event: Event, at global: CGPoint, onOwnWindow: Bool) -> Action {
        switch event {
        case .down:
            guard marks.tool == .draw, !onOwnWindow, let area = area(), area.contains(global),
                  marks.hit(Self.local(global, in: area)) == nil else { return .pass }
            press = (area, [global], false)
            return .swallow
        case .dragged:
            guard var p = press else { return .pass }
            p.path.append(global)
            if !p.drawing, hypot(global.x - p.path[0].x, global.y - p.path[0].y) > Self.threshold { p.drawing = true }
            press = p
            if p.drawing { marks.liveStroke = p.path.map { Self.local($0, in: p.area) } }
            return .swallow
        case .up:
            guard let p = press else { return .pass }
            press = nil
            guard p.drawing else { return .replay }
            marks.addDrawing((p.path + [global]).map { Self.local($0, in: p.area) }, t: now())
            return .swallow
        }
    }

    /// Global → area points, kept inside the area, to 0.1 pt.
    static func local(_ p: CGPoint, in area: CGRect) -> CGPoint {
        func r(_ v: CGFloat) -> CGFloat { (v * 10).rounded() / 10 }
        return CGPoint(x: r(min(max(p.x, area.minX), area.maxX) - area.minX), y: r(min(max(p.y, area.minY), area.maxY) - area.minY))
    }
}

/// After Stop (033 "Matching words to marks"): the transcript split by mark times, then the filler rule.
enum MarkWords {
    /// Each mark's words: transcript segments whose middle falls from the mark's time until the next mark's (or the end).
    /// Speech before the first mark belongs to no mark. `times` must be in order.
    // ponytail: segment-level split; a phrase spanning a mark goes wholly to one side. Whisper word timestamps if that bites.
    static func said(_ times: [Double], _ transcript: [TranscriptSegment]) -> [String] {
        var out = Array(repeating: [String](), count: times.count)
        for s in transcript {
            let mid = (s.start + s.end) / 2
            if let i = times.lastIndex(where: { $0 <= mid }) { out[i].append(s.text) }
        }
        return out.map { $0.joined(separator: " ") }
    }

    /// The transcript trimmed, or "" when Whisper heard only silence or noise (B-029): [BLANK_AUDIO], (music), *sighs*,
    /// punctuation, or a phrase it makes up in silence. Whisper's own no-speech skip (on by default) misses these.
    static func words(_ transcript: String) -> String {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let spoken = text.replacing(/\[[^\]]*\]|\([^)]*\)|\*[^*]*\*/, with: " ")
            .lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " }
        let said = String(spoken).split(separator: " ").joined(separator: " ")
        return said.isEmpty || silencePhrases.contains(said) ? "" : text
    }

    // ponytail: fixed list of Whisper's silence hallucinations (English), whole transcript only; extend as new ones show up.
    private static let silencePhrases: Set = ["you", "thank you", "thank you very much", "thanks", "thanks for watching",
                                              "thank you for watching", "bye", "uh", "um", "hmm", "mm"]

    /// Marks to write: `said` filled, those with no typed text and no real words dropped, the rest numbered 1, 2, 3… in time order.
    static func match(_ marks: [RecordingMarks.Mark], _ transcript: [TranscriptSegment]) -> [(mark: RecordingMarks.Mark, entry: RecordingMark)] {
        let sorted = marks.sorted { $0.t < $1.t }
        let said = Self.said(sorted.map(\.t), transcript)
        var out: [(RecordingMarks.Mark, RecordingMark)] = []
        for (m, s) in zip(sorted, said.map(words)) where !m.typedText.isEmpty || !s.isEmpty {
            let n = out.count + 1
            let typed = m.typedText.isEmpty ? nil : m.typedText
            var e = RecordingMark(n: n, type: m.kind, t: m.t, element: m.element, still: "stills/\(n).jpg", said: s,
                                  typed: typed, fix: typed ?? s)
            if let p = m.point { e.point = RecordingMark.Point(x: p.x, y: p.y) }
            if let b = m.bounds {
                e.bounds = .init(x: b.minX, y: b.minY, width: b.width, height: b.height)
                e.path = "strokes/\(n).json"
            }
            out.append((m, e))
        }
        return out
    }
}

/// The accessibility element under a point, asked of the app whose window is there (not the overlay on top).
@MainActor
enum ElementProbe {
    static func element(at global: CGPoint) -> RecordingMark.Element? {
        guard AXIsProcessTrusted(), let pid = windowOwner(at: global) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        // ponytail: 0.25 s cap so a hung app can't freeze the overlay; move off the main actor if it shows up.
        AXUIElementSetMessagingTimeout(app, 0.25)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(global.x), Float(global.y), &hit) == .success, let hit else { return nil }
        func string(_ attribute: String) -> String? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(hit, attribute as CFString, &value) == .success,
                  let s = value as? String, !s.isEmpty else { return nil }
            return s
        }
        guard let role = string(kAXRoleDescriptionAttribute) ?? string(kAXRoleAttribute) else { return nil }
        let label = string(kAXTitleAttribute) ?? string(kAXDescriptionAttribute) ?? string(kAXValueAttribute).map { String($0.prefix(80)) }
        return .init(role: role, label: label)
    }

    /// Owner of the frontmost normal window (not ours) under a Quartz global point.
    private static func windowOwner(at global: CGPoint) -> pid_t? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict), frame.contains(global) else { continue }
            return pid
        }
        return nil
    }
}
