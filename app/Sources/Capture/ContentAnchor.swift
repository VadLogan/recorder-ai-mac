import AppKit
import ApplicationServices

/// What a mark sits on (B-066): the Accessibility element under it and where that was when the mark was made, so the mark follows
/// it when the page scrolls. Frames are points from the window's top-left. Works in anything that scrolls and reports its
/// elements: Safari, Chrome and Electron, AppKit. Where it can't be told (no Accessibility) a mark has no anchor and stays put in
/// its window. A map or a canvas is one element that stays while its picture moves: see `Pane` (B-068).
struct ContentAnchor: @unchecked Sendable {  // AXUIElement is an immutable reference; its calls may come from any thread
    let element: AXUIElement
    let frame: CGRect
    /// The scrolling view it is in.
    let viewport: CGRect
    /// Chromium: frames are cut off at the viewport and arrive late while scrolling (measured: every 500 ms; WebKit and AppKit at once).
    let cuts: Bool

    /// How far an element moved from frame `a`, when the mark was made, to `b`. Nil when it is out of sight.
    /// `cuts`: a frame that shrank was cut off at one end, and the cut end moved less than the element did.
    // ponytail: in Chromium a box that fills an inner scrolling box seems not to move; marks sit on small elements, so it is rare.
    static func shift(from a: CGRect, to b: CGRect, viewport: CGRect, cuts: Bool) -> CGVector? {
        guard cuts else { return CGVector(dx: b.minX - a.minX, dy: b.minY - a.minY) }
        guard b.width > 1, b.height > 1 else { return nil }
        func axis(_ a: (lo: CGFloat, hi: CGFloat), _ b: (lo: CGFloat, hi: CGFloat), start: CGFloat) -> CGFloat {
            let lo = b.lo - a.lo, hi = b.hi - a.hi
            if b.hi - b.lo >= a.hi - a.lo { return a.lo <= start ? hi : lo }  // whole, or grown; `a` may have been cut at its start
            return abs(hi) > abs(lo) ? hi : lo
        }
        return CGVector(dx: axis((a.minX, a.maxX), (b.minX, b.maxX), start: viewport.minX),
                        dy: axis((a.minY, a.maxY), (b.minY, b.maxY), start: viewport.minY))
    }

    /// Whether an element's frame can show a scroll: not an empty one, nor one cut off at both ends (it always fills the view).
    static func isUsable(_ frame: CGRect, viewport v: CGRect) -> Bool {
        guard frame.width > 1, frame.height > 1 else { return false }
        return frame.minY > v.minY || frame.maxY < v.maxY || frame.minY < v.minY - 1 || frame.maxY > v.maxY + 1
    }

    /// The smallest element under a point that is large enough to hold a map or a canvas (B-068), window points.
    struct Pane: @unchecked Sendable {
        static let minSide: CGFloat = 150
        let element: AXUIElement
        let frame: CGRect
        /// The part of it in sight.
        let shown: CGRect
        /// Nothing smaller is under the point: a mark there is on its picture, not on a button over it.
        let bare: Bool
    }

    struct Found: Sendable {
        var chain: [ContentAnchor] = []
        var pane: Pane?
    }

    /// The element of app `pid` at `point` (window points) and the ones around it, inside the nearest scrolling view: the
    /// smallest first, the others for when an app replaces it. No chain when nothing there scrolls or the app doesn't say.
    static func find(at point: CGPoint, pid: pid_t, window: CGPoint) -> Found {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        _ = value(app, kAXRoleAttribute)  // Chromium makes its page's elements only once its app is asked for its role
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(window.x + point.x), Float(window.y + point.y), &hit) == .success, let hit else { return Found() }
        var inside: [(element: AXUIElement, frame: CGRect)] = []
        func pane(in view: CGRect?) -> Pane? {
            guard let i = inside.firstIndex(where: { min($0.frame.width, $0.frame.height) >= Pane.minSide }) else { return nil }
            let frame = inside[i].frame
            return Pane(element: inside[i].element, frame: frame, shown: view.map(frame.intersection) ?? frame, bare: i == 0)
        }
        var next: AXUIElement? = hit
        while let e = next, inside.count < 60, case .success(let global) = read(e) {
            let frame = global.offsetBy(dx: -window.x, dy: -window.y)
            if value(e, kAXRoleAttribute) as? String == kAXScrollAreaRole {
                var names: CFArray?
                AXUIElementCopyAttributeNames(hit, &names)
                let cuts = (names as? [String])?.contains("ChromeAXNodeId") ?? false
                return Found(chain: inside.filter { isUsable($0.frame, viewport: frame) }
                    .map { ContentAnchor(element: $0.element, frame: $0.frame, viewport: frame, cuts: cuts) }, pane: pane(in: frame))
            }
            inside.append((e, frame))
            next = value(e, kAXParentAttribute).flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
        }
        return Found(pane: pane(in: nil))
    }

    enum Place { case at(CGVector), outOfSight, noAnswer }

    /// Where a mark's content is now, by the first of its `chains` (one per place looked at on the mark) that is in sight.
    /// Content that no longer exists (the page was left) is out of sight.
    static func place(_ chains: [[ContentAnchor]], window: CGPoint) -> Place {
        for chain in chains {
            for a in chain {
                switch read(a.element) {
                case .success(let global):
                    let now = global.offsetBy(dx: -window.x, dy: -window.y)
                    if let d = shift(from: a.frame, to: now, viewport: a.viewport, cuts: a.cuts) { return .at(d) }
                case .failure(.gone): continue
                case .failure(.noAnswer): return .noAnswer
                }
                break
            }
        }
        return .outOfSight
    }

    /// A hung app must not hold up the marks of the others.
    private static let timeout: Float = 0.25
    private enum Unread: Error { case gone, noAnswer }

    /// An element's frame, Quartz global.
    private static func read(_ e: AXUIElement) -> Result<CGRect, Unread> {
        AXUIElementSetMessagingTimeout(e, timeout)
        var values: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(e, [kAXPositionAttribute, kAXSizeAttribute] as CFArray, [], &values)
        if error == .cannotComplete { return .failure(.noAnswer) }
        var frame = CGRect.zero
        guard error == .success, let v = values as? [AXValue], v.count == 2,
              AXValueGetValue(v[0], .cgPoint, &frame.origin), AXValueGetValue(v[1], .cgSize, &frame.size) else { return .failure(.gone) }
        return .success(frame)
    }

    private static func value(_ e: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success ? v : nil
    }
}

/// Keeps the marks on their content while recording (B-066). Every question to the app is asked off the main thread.
/// What a drag or a scroll moves inside a map or a canvas (B-068) is measured on the recording's frames by `tracker`.
@MainActor
final class ContentFollower {
    /// Chromium's positions are right again this long after the last scroll event.
    static let settle = 0.6

    /// A map or a canvas marks are on, or one being dragged. `total`: how far its picture moved since it was first seen.
    @MainActor private final class Picture {
        let element: AXUIElement
        var total = CGVector.zero
        var lost = false
        init(_ element: AXUIElement) { self.element = element }
    }

    /// A drag or a scroll moving a picture. `start`: its `total` then; `shifts`: where its marks' elements were.
    private struct Gesture {
        let picture: Picture
        let isScroll: Bool
        let start: (total: CGVector, lost: Bool)
        let shifts: [UUID: CGVector]
        var moved = false
    }

    private let marks: RecordingMarks
    private let area: () -> CGRect?
    private let tracker: PictureTracker
    /// What is at a point of a window (window points); injectable for tests.
    var find: @Sendable (CGPoint, RecordingMarks.Mark.Owner) -> ContentAnchor.Found = { point, window in
        guard AXIsProcessTrusted(), let frame = RecordingSession.windowFrame(window.id) else { return .init() }
        return ContentAnchor.find(at: point, pid: window.pid, window: frame.origin)
    }
    private var chains: [UUID: [[ContentAnchor]]] = [:]
    private var pictures: [Picture] = []
    /// The picture a mark is on, and its `total` when the mark was made.
    private var on: [UUID: (picture: Picture, from: CGVector)] = [:]
    private var gesture: Gesture?
    /// The picture `tracker` measured last: it can go on from where it lost it.
    private weak var tracked: Picture?
    private var pressedAt: CGPoint?
    private var isDown = false
    private var changedAt = Date.distantPast
    private var scrolledAt = Date.distantPast
    private var monitor: Any?
    private var loop: Task<Void, Never>?
    private var pause: Task<Void, Never>?

    init(marks: RecordingMarks, area: @escaping () -> CGRect? = { nil }, tracker: PictureTracker = PictureTracker()) {
        self.marks = marks
        self.area = area
        self.tracker = tracker
        marks.onAdd = { [weak self] in self?.attach($0) }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel, .magnify, .leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let at = event.cgEvent?.location else { return }
            let type = event.type
            if type == .scrollWheel, event.scrollingDeltaX == 0, event.scrollingDeltaY == 0 { return }
            MainActor.assumeIsolated {
                switch type {
                case .leftMouseDown: self?.pressed(at: at)
                case .leftMouseDragged: self?.dragged(to: at)
                case .leftMouseUp: self?.released()
                default: self?.scrolled(at: at)
                }
            }
        }
        loop = Task { [weak self] in
            while !Task.isCancelled, let wait = await self?.follow() {
                let pause = Task { _ = try? await Task.sleep(for: wait) }
                self?.pause = pause
                await pause.value
            }
        }
    }

    func close() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        loop?.cancel()
        pause?.cancel()
        tracker.end()
        marks.onAdd = { _ in }
    }

    /// A scroll at `global` (Quartz). One over another window doesn't move these marks' content.
    func scrolled(at global: CGPoint) {
        guard marks.front?.frame.contains(global) == true else { return }
        scrolledAt = .now
        guard !marks.scrolling else { return }
        marks.scrolling = true
        pause?.cancel()
        if gesture == nil { tracker.hold() }
        track(at: global, isScroll: true)
    }

    /// The left button went down at `global` (Quartz): what is on screen now is where a drag starts.
    func pressed(at global: CGPoint) {
        isDown = true
        pressedAt = marks.front?.frame.contains(global) == true ? global : nil
        if gesture == nil { tracker.hold() }
    }

    func dragged(to global: CGPoint) {
        guard let from = pressedAt, hypot(global.x - from.x, global.y - from.y) > DrawHandler.threshold else { return }
        pressedAt = nil
        track(at: from, isScroll: false)
    }

    func released() {
        isDown = false
        pressedAt = nil
        changedAt = .now
    }

    /// Measures the picture under `global` until the drag or scroll that starts there has come to rest.
    private func track(at global: CGPoint, isScroll: Bool) {
        guard let front = marks.front, let window = RecordingMarks.Mark.Owner(front, areaOrigin: .zero), let area = area() else { return }
        let point = CGPoint(x: global.x - front.frame.minX, y: global.y - front.frame.minY), find = find
        Task { [weak self] in
            guard let pane = await Task.detached(priority: .userInitiated, operation: { find(point, window).pane }).value, let self else { return }
            let picture = self.picture(pane.element)
            if let g = self.gesture, g.picture === picture, g.isScroll == isScroll { return }  // still moving from the last one
            if self.gesture != nil { self.finish(); self.tracker.hold() }
            let shown = pane.shown.offsetBy(dx: front.frame.minX - area.minX, dy: front.frame.minY - area.minY)
                .intersection(CGRect(origin: .zero, size: area.size))
            let resume = picture.lost && self.tracked === picture
            guard min(shown.width, shown.height) >= ContentAnchor.Pane.minSide, resume || !picture.lost else { return }
            self.gesture = Gesture(picture: picture, isScroll: isScroll, start: (picture.total, picture.lost), shifts: self.shifts(picture))
            self.changedAt = .now
            if !resume { self.base = picture.total }
            self.tracked = picture
            self.tracker.begin(pane: shown, area: area.size, resume: resume) { [weak self] motion in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.measured(motion, of: picture) } }
            }
        }
    }

    /// `tracked`'s total when its measurement began.
    private var base = CGVector.zero

    private func measured(_ motion: CGVector?, of picture: Picture) {
        guard let g = gesture, g.picture === picture else { return }
        let was = (picture.total, picture.lost)
        if let motion {
            picture.total = CGVector(dx: base.dx + motion.dx, dy: base.dy + motion.dy)
            picture.lost = false
            if picture.total != g.start.total { gesture?.moved = true }
        } else if g.isScroll || g.moved {  // dragging over a playing video isn't moving a map
            picture.lost = true
        }
        guard was != (picture.total, picture.lost) else { return }
        changedAt = .now
        update(g)
    }

    /// The marks' places on a gesture's picture. If their element itself moved, the page did: Accessibility says how far, and
    /// what was measured is the same motion.
    private func update(_ g: Gesture) {
        let now = shifts(g.picture)
        if g.shifts.contains(where: { id, s in now[id].map { hypot($0.dx - s.dx, $0.dy - s.dy) > 1 } ?? false }) {
            (g.picture.total, g.picture.lost) = g.start
        }
        for (id, o) in on where o.picture === g.picture { show(id) }
    }

    private func finish() {
        guard let g = gesture else { return }
        update(g)
        gesture = nil
        tracker.end()
    }

    private func picture(_ element: AXUIElement) -> Picture {
        if let p = pictures.first(where: { CFEqual($0.element, element) }) { return p }
        pictures.append(Picture(element))
        return pictures[pictures.count - 1]
    }

    private func shifts(_ picture: Picture) -> [UUID: CGVector] {
        Dictionary(uniqueKeysWithValues: marks.marks.compactMap { m in on[m.id]?.picture === picture ? m.content.map { (m.id, $0.shift) } : nil })
    }

    private func show(_ id: UUID) {
        guard let o = on[id], var content = marks.marks.first(where: { $0.id == id })?.content else { return }
        content.picture = CGVector(dx: o.picture.total.dx - o.from.dx, dy: o.picture.total.dy - o.from.dy)
        content.lost = o.picture.lost
        marks.place(id, content)
    }

    private var settled: Bool { Date.now.timeIntervalSince(scrolledAt) > Self.settle }

    /// Finds what a new mark sits on. Chromium builds its page's elements only when first asked, and after a scroll it takes a
    /// moment for them to be where they are on screen, so it is asked again for up to a second.
    // ponytail: scrolling on in that second leaves the mark without an anchor; add up the scroll events if that bites.
    private func attach(_ mark: RecordingMarks.Mark) {
        guard let window = mark.window else { return }
        let points = mark.places.map { CGPoint(x: $0.x + window.offset.dx, y: $0.y + window.offset.dy) }
        let made = Date.now, find = find
        let totals = pictures.map { ($0, $0.total) }
        let then = Dictionary(uniqueKeysWithValues: marks.marks.compactMap { m in m.content.map { (m.id, $0) } })
        Task { [weak self] in
            for attempt in 0..<10 {
                let found = await Task.detached(priority: .userInitiated) { points.map { find($0, window) } }.value
                guard let self else { return }
                let stale = self.marks.scrolling || self.scrolledAt > made
                let chains = found.map(\.chain).filter { !$0.isEmpty }
                // Chromium may still be building the page at the first places and have it at the next.
                let pane = found.lazy.compactMap(\.pane).first.flatMap { $0.bare ? $0 : nil }
                let anchor = chains.first?.first
                // Only a pane: a map that fills its window, or a page Chromium hasn't built yet, so not at once.
                if let anchor, !anchor.cuts || !stale { self.chains[mark.id] = chains } else if anchor != nil || pane == nil || attempt < 3 || stale {
                    guard self.scrolledAt <= made else { return }
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                if let pane {
                    let picture = self.picture(pane.element)
                    self.on[mark.id] = (picture, totals.first { $0.0 === picture }?.1 ?? .zero)
                }
                self.marks.attach(mark.id, .init(shift: .zero, inSight: true, viewport: anchor?.viewport ?? pane!.shown, lags: anchor?.cuts ?? false,
                                                 pane: pane?.frame), then: then)
                self.show(mark.id)
                return
            }
        }
    }

    /// Moves the marks of the window in front to where their content is now. Returns how long to wait before the next time.
    private func follow() async -> Duration {
        let settled = settled
        if let front = marks.front?.id {
            let shown = marks.marks.compactMap { m in m.window?.id == front ? chains[m.id].map { (id: m.id, chains: $0) } : nil }
            if !shown.isEmpty {
                let places = await Task.detached(priority: .userInitiated) { () -> [(UUID, ContentAnchor.Place)] in
                    guard let frame = RecordingSession.windowFrame(front) else { return [] }
                    var out: [(UUID, ContentAnchor.Place)] = []
                    for s in shown {
                        let place = ContentAnchor.place(s.chains, window: frame.origin)
                        if case .noAnswer = place { break }
                        out.append((s.id, place))
                    }
                    return out
                }.value
                for (id, place) in places {
                    guard var content = marks.marks.first(where: { $0.id == id })?.content else { continue }
                    if case .at(let shift) = place { content.shift = shift; content.inSight = true } else { content.inSight = false }
                    marks.place(id, content)
                }
                if let gesture { update(gesture) }
            }
        }
        if settled, self.settled {
            // A picture that was dragged may glide on after the button is up.
            if let g = gesture, g.isScroll || !isDown && Date.now.timeIntervalSince(changedAt) > Self.settle { finish() }
            if marks.scrolling { marks.scrolling = false }
        }
        return .milliseconds(marks.scrolling ? 16 : 100)
    }
}
