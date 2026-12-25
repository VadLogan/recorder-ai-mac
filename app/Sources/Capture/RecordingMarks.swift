import AppKit
import CoreGraphics
import Foundation

/// The HUD's mark tool (033). Point at every recording start; there is no "off".
enum MarkTool: String, CaseIterable, Sendable { case point = "Point", draw = "Draw" }

/// An app's on-screen normal window (layer 0), Quartz global frame (B-049).
struct AppWindow: Equatable, Sendable {
    let id: CGWindowID
    let pid: pid_t
    let frame: CGRect

    /// The frontmost app's topmost window. While Recorder itself is frontmost (the HUD was clicked), the topmost window
    /// that isn't ours. Nil when the front app has no window on screen.
    @MainActor static func front() -> AppWindow? {
        let own = getpid()
        let app = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return list().first { app == nil || app == own ? $0.pid != own : $0.pid == app }
    }

    /// The topmost window (not ours) under a Quartz global point: the one a click there brings to the front.
    static func at(_ global: CGPoint) -> AppWindow? { list().first { $0.pid != getpid() && $0.frame.contains(global) } }

    /// On-screen layer-0 windows, front to back. One window-server query.
    private static func list() -> [AppWindow] {
        windows(CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
    }

    /// Below this width or height a layer-0 window is an app's helper, not a window marks belong to: Safari keeps a 66×20
    /// one above its page and 1728×33 strips at the top of the screen, and taking one as the front window hid every mark.
    // ponytail: size heuristic; ask Accessibility for the focused window if a real window this small ever matters.
    static let minSide: CGFloat = 100

    /// Window-server window infos → app windows, front to back.
    static func windows(_ infos: [[String: Any]]) -> [AppWindow] {
        let all = sized(infos)
        return all.filter { w in !all.contains { w.isStrip(over: $0) } }
    }

    /// Part of `page`, not a window of its own (B-064): in full screen Chrome keeps its tabs and toolbar in strips over the page,
    /// as wide as the page and up to 149 pt high. Taken as the front window, a strip hid every mark.
    // ponytail: size heuristic, as `minSide`.
    private func isStrip(over page: AppWindow) -> Bool {
        pid == page.pid && frame.minX == page.frame.minX && frame.width == page.frame.width && frame.height * 3 < page.frame.height
    }

    private static func sized(_ infos: [[String: Any]]) -> [AppWindow] {
        infos.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID, let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: dict),
                  frame.width >= minSide, frame.height >= minSide else { return nil }
            return AppWindow(id: id, pid: pid, frame: frame)
        }
    }
}

/// Marks made while recording (031/033): a left click inside the target with Point, a stroke with Draw.
/// Coordinates are points from the capture area's top-left, as in `clicks.json`; times are seconds from the start.
/// While recording a mark only says where (042); `said` is filled after Stop (`MarkWords`), `fix` is written after recording.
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
        /// The window it was made on (B-049), nil when there was none. In memory only: not in the package.
        var window: Owner?
        /// Where the content it was made on is now (B-066); nil when it can't be told, and the mark stays put in its window.
        /// In memory only.
        var content: Content?
        /// How far the content of each earlier mark had scrolled when this one was made, for this mark's still; out of sight: left out.
        var earlier: [UUID: CGVector]?

        /// `shift`: how far the content scrolled in its window since the mark was made. `viewport`: the scrolling view it is in,
        /// in window points. `lags`: the app reports the place late while scrolling (Chromium).
        /// On a map or a canvas (B-068) also `pane`, its frame when the mark was made, `picture`, how far the picture in it moved
        /// since, and `lost`: it no longer looks the same (zoomed), so the place on it isn't known.
        struct Content: Equatable, Sendable {
            var shift: CGVector
            var inSight: Bool
            let viewport: CGRect
            let lags: Bool
            var pane: CGRect?
            var picture = CGVector.zero
            var lost = false

            var isShown: Bool { inSight && !lost }
            /// How far the place moved in its window.
            var moved: CGVector { CGVector(dx: shift.dx + picture.dx, dy: shift.dy + picture.dy) }
            /// What a moved mark shows in, window points. Nil: it didn't move, nothing to cut.
            var clip: CGRect? {
                guard picture != .zero, let pane else { return shift == .zero ? nil : viewport }
                return viewport.intersection(pane.offsetBy(dx: shift.dx, dy: shift.dy))
            }
        }

        /// Where to look for what the mark is on: a dot's point; a drawing's middle (often around something), then its path.
        var places: [CGPoint] {
            if let point { return [point] }
            guard let b = bounds else { return [] }
            return [CGPoint(x: b.midX, y: b.midY), stroke[0], stroke[stroke.count / 2], stroke[stroke.count - 1]]
        }

        /// A window and, `offset`, what turns the mark's area points into points from that window's origin.
        struct Owner: Equatable, Sendable {
            let id: CGWindowID
            let pid: pid_t
            let offset: CGVector

            /// `window` as owner of points made while the capture area's origin was `areaOrigin` (Quartz global).
            init?(_ window: AppWindow?, areaOrigin: CGPoint) {
                guard let window else { return nil }
                id = window.id
                pid = window.pid
                offset = CGVector(dx: areaOrigin.x - window.frame.minX, dy: areaOrigin.y - window.frame.minY)
            }
        }

        func shifted(by d: CGVector) -> Mark {
            var m = self
            m.point = point.map { CGPoint(x: $0.x + d.dx, y: $0.y + d.dy) }
            m.stroke = stroke.map { CGPoint(x: $0.x + d.dx, y: $0.y + d.dy) }
            return m
        }

        var bounds: CGRect? {
            guard let x0 = stroke.map(\.x).min(), let y0 = stroke.map(\.y).min(),
                  let x1 = stroke.map(\.x).max(), let y1 = stroke.map(\.y).max() else { return nil }
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
    }

    var tool = MarkTool.point
    private(set) var marks: [Mark] = []
    /// The Draw stroke being dragged, not yet a mark. Not observed (B-039): it changes on every mouse event, and observing it
    /// re-rendered every mark; `LiveStrokeView` draws it, told by `DrawHandler.redraw`.
    @ObservationIgnored var liveStroke: [CGPoint] = []
    /// The window the live stroke is drawn on (B-049).
    @ObservationIgnored var liveWindow: Mark.Owner?
    /// A scroll is going on, or was a moment ago (B-066): marks whose place comes late hide.
    var scrolling = false
    /// Called with each new mark (B-066: what it sits on is looked up). From the Draw tap too: keep it cheap.
    @ObservationIgnored var onAdd: (Mark) -> Void = { _ in }
    /// The window in front now (B-049), refreshed each tick (`refreshFront`). Marks show only over their own window.
    private(set) var front: AppWindow?
    /// Window lookups, injectable for tests: the front window, and the window under a click (Quartz global).
    @ObservationIgnored var lookupFront: @MainActor () -> AppWindow? = AppWindow.front
    @ObservationIgnored var lookupWindow: (CGPoint) -> AppWindow? = AppWindow.at

    /// Within this of a dot's centre or a stroke's path, a press is on the mark (033: 6 pt around a stroke).
    static let reach: CGFloat = 6

    /// Re-reads the front window; true when it changed (moved, resized, another one, none).
    @discardableResult
    func refreshFront() -> Bool {
        let w = lookupFront()
        guard w != front else { return false }
        front = w
        return true
    }

    /// Where the content of a mark is now (B-066).
    func place(_ id: UUID, _ content: Mark.Content) {
        guard let i = marks.firstIndex(where: { $0.id == id }), marks[i].content != content else { return }
        marks[i].content = content
    }

    /// What a new mark sits on, found a moment after it was made: by now the earlier marks' places are right too. Except on a
    /// map (B-068), which the same press may be dragging already: `then` is their content when the mark was made.
    func attach(_ id: UUID, _ content: Mark.Content, then: [UUID: Mark.Content] = [:]) {
        place(id, content)
        guard let i = marks.firstIndex(where: { $0.id == id }) else { return }
        marks[i].earlier = scrolled(marks[..<i].map { m in
            var m = m
            if let was = then[m.id] { m.content?.picture = was.picture; m.content?.lost = was.lost }
            return m
        })
    }

    /// How far the content of each mark in sight has moved since it was made.
    private func scrolled(_ marks: some Sequence<Mark>) -> [UUID: CGVector] {
        Dictionary(uniqueKeysWithValues: marks.compactMap { m in
            m.content?.isShown == false ? nil : (m.id, m.content?.moved ?? .zero)
        })
    }

    private func add(_ mark: Mark) -> Mark {
        var mark = mark
        mark.earlier = scrolled(marks)
        marks.append(mark)
        onAdd(mark)
        return mark
    }

    /// The marks to show now (B-049), with their numbers: only those made on the front window, moved to where it and their
    /// content (B-066) are now, in points of the capture area `area` (Quartz global, now). `clip` is that window's frame in the
    /// same points; a scrolled mark's own `clip` is the view it scrolls in, so it never shows over a toolbar.
    func visible(in area: CGRect) -> (marks: [(n: Int, mark: Mark, clip: CGRect?)], clip: CGRect?) {
        let shown = marks.enumerated().compactMap { i, m -> (n: Int, mark: Mark, clip: CGRect?)? in
            guard m.window?.id == front?.id, m.content?.isShown != false, !(scrolling && m.content?.lags == true) else { return nil }
            guard let w = m.window, let f = front else { return (i + 1, m, nil) }
            let origin = CGVector(dx: f.frame.minX - area.minX, dy: f.frame.minY - area.minY)
            let shift = m.content?.moved ?? .zero
            return (i + 1, m.shifted(by: CGVector(dx: w.offset.dx + origin.dx + shift.dx, dy: w.offset.dy + origin.dy + shift.dy)),
                    m.content?.clip?.offsetBy(dx: origin.dx, dy: origin.dy))
        }
        return (shown, front.map { $0.frame.offsetBy(dx: -area.minX, dy: -area.minY) })
    }

    /// The topmost mark at an area point made on `window`, if any (window points, so the area may have moved since), where its
    /// content is now (B-066).
    func hit(_ p: CGPoint, on window: Mark.Owner? = nil) -> UUID? {
        func local(_ q: CGPoint, _ o: Mark.Owner?) -> CGPoint { CGPoint(x: q.x + (o?.offset.dx ?? 0), y: q.y + (o?.offset.dy ?? 0)) }
        let p = local(p, window)
        return marks.last { m in
            guard m.window?.id == window?.id, m.content?.isShown != false, m.content?.clip?.contains(p) != false else { return false }
            let m = m.shifted(by: m.content?.moved ?? .zero)
            if let c = m.point.map({ local($0, m.window) }) { return hypot(p.x - c.x, p.y - c.y) <= Self.reach }
            let s = m.stroke.map { local($0, m.window) }
            return zip(s, s.dropFirst()).contains { Self.distance(p, $0, $1) <= Self.reach }
        }?.id
    }

    /// Distance from `p` to the segment a–b.
    nonisolated static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = dx * dx + dy * dy
        let t = len == 0 ? 0 : min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// A click InputRecorder kept (inside the target). With Point, a left click not on Recorder's own windows and not on
    /// an existing mark (042) is a mark, at the click's own time and point so it matches `clicks.json`.
    /// The click itself always reaches the app. `global` (Quartz) finds the window clicked, which the click brings to the
    /// front (B-049); a dot on a window behind would otherwise belong to the window it leaves.
    @discardableResult
    func click(_ click: Click, onOwnWindow: Bool, at global: CGPoint? = nil,
               element: () -> RecordingMark.Element? = { nil }) -> Mark? {
        let point = CGPoint(x: click.x, y: click.y)
        guard tool == .point, click.button == .left, !onOwnWindow else { return nil }
        let window = global.flatMap { g in Mark.Owner(lookupWindow(g), areaOrigin: CGPoint(x: g.x - point.x, y: g.y - point.y)) }
        guard hit(point, on: window) == nil else { return nil }
        return add(Mark(kind: .click, t: click.t, point: point, element: element(), window: window))
    }

    /// A finished Draw stroke, area points. Draw stays selected.
    @discardableResult
    func addDrawing(_ stroke: [CGPoint], t: Double, window: Mark.Owner? = nil) -> Mark? {
        liveStroke = []
        liveWindow = nil
        guard stroke.count > 1 else { return nil }
        return add(Mark(kind: .drawing, t: t, stroke: stroke, window: window))
    }
}

/// Draw (033, B-039): only draws. An active event tap holds every left press inside the target (marks included): past 4 pt
/// the drag is a stroke, released before that it is nothing, and either way the app never sees it. Right and other buttons and
/// scroll inside the target are swallowed too. Outside the target and on Recorder's own windows (the HUD) everything passes.
/// Pure, so it is tested without a tap.
@MainActor
final class DrawHandler {
    /// `.press`: a right or other button going down. `.other`: any other right or other button event, or a scroll.
    enum Event { case down, dragged, up, press, other }
    enum Action: Equatable { case pass, swallow }

    static let threshold: CGFloat = 4

    let marks: RecordingMarks
    /// Capture area in Quartz global points, now (window mode follows the window).
    let area: () -> CGRect?
    let now: () -> Double
    /// Called when `marks.liveStroke` changes (sets the live view's needsDisplay, which AppKit draws once per frame).
    var redraw: () -> Void = {}
    /// 045: a blocked click in the target (a left press that never became a stroke, or a right or other press).
    /// Called from the tap on the main thread: keep it cheap.
    var onBlocked: () -> Void = {}
    /// The press being held: its area, its path in area points, and whether it moved past the threshold.
    /// `window`: the window in front at mouse-down (B-049), owner of the stroke.
    private var press: (area: CGRect, path: [CGPoint], drawing: Bool, window: RecordingMarks.Mark.Owner?)?

    init(marks: RecordingMarks, area: @escaping () -> CGRect?, now: @escaping () -> Double) {
        self.marks = marks
        self.area = area
        self.now = now
    }

    var isHolding: Bool { press != nil }

    /// `global` is the event's location in Quartz global points. `onOwnWindow` is asked only when it decides (it costs a
    /// window-server query).
    func handle(_ event: Event, at global: CGPoint, onOwnWindow: @autoclosure () -> Bool) -> Action {
        switch event {
        case .down, .press, .other:
            guard marks.tool == .draw, let area = area(), area.contains(global), !onOwnWindow() else { return .pass }
            if event == .down {
                press = (area, [Self.local(global, in: area)], false, .init(marks.front, areaOrigin: area.origin))
            }
            if event == .press { onBlocked() }
            return .swallow
        case .dragged:
            guard var p = press else { return .pass }
            press = nil  // no copy-on-write of the path while it is appended
            let point = Self.local(global, in: p.area)
            p.path.append(point)
            if p.drawing {
                marks.liveStroke.append(point)
                redraw()
            } else if hypot(point.x - p.path[0].x, point.y - p.path[0].y) > Self.threshold {
                p.drawing = true
                marks.liveWindow = p.window
                marks.liveStroke = p.path
                redraw()
            }
            press = p
            return .swallow
        case .up:
            guard var p = press else { return .pass }
            press = nil
            if p.drawing {
                p.path.append(Self.local(global, in: p.area))
                marks.addDrawing(p.path, t: now(), window: p.window)
                redraw()
            } else {
                onBlocked()
            }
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

    /// Marks to write, all of them (042: none dropped for having no words), numbered 1, 2, 3… in time order.
    /// `said` and `fix` are the real words, or "" (filled in after recording).
    static func match(_ marks: [RecordingMarks.Mark], _ transcript: [TranscriptSegment]) -> [(mark: RecordingMarks.Mark, entry: RecordingMark)] {
        let sorted = marks.sorted { $0.t < $1.t }
        let said = Self.said(sorted.map(\.t), transcript)
        var out: [(RecordingMarks.Mark, RecordingMark)] = []
        for (m, s) in zip(sorted, said.map(words)) {
            let n = out.count + 1
            var e = RecordingMark(n: n, type: m.kind, t: m.t, element: m.element, still: "stills/\(n).jpg", said: s, fix: s)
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
