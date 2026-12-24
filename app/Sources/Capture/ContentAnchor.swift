import AppKit
import ApplicationServices

/// What a mark sits on (B-066): the Accessibility element under it and where that was when the mark was made, so the mark follows
/// it when the page scrolls. Frames are points from the window's top-left. Works in anything that scrolls and reports its
/// elements: Safari, Chrome and Electron, AppKit. Where it can't be told (no Accessibility, a canvas) a mark has no anchor and
/// stays put in its window.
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

    /// The element of app `pid` at `point` (window points) and the ones around it, inside the nearest scrolling view: the
    /// smallest first, the others for when an app replaces it. Empty when nothing there scrolls or the app doesn't say.
    static func chain(at point: CGPoint, pid: pid_t, window: CGPoint) -> [ContentAnchor] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        _ = value(app, kAXRoleAttribute)  // Chromium makes its page's elements only once its app is asked for its role
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(window.x + point.x), Float(window.y + point.y), &hit) == .success, let hit else { return [] }
        var inside: [(element: AXUIElement, frame: CGRect)] = []
        var next: AXUIElement? = hit
        while let e = next, inside.count < 60, case .success(let global) = read(e) {
            let frame = global.offsetBy(dx: -window.x, dy: -window.y)
            if value(e, kAXRoleAttribute) as? String == kAXScrollAreaRole {
                var names: CFArray?
                AXUIElementCopyAttributeNames(hit, &names)
                let cuts = (names as? [String])?.contains("ChromeAXNodeId") ?? false
                return inside.filter { isUsable($0.frame, viewport: frame) }
                    .map { ContentAnchor(element: $0.element, frame: $0.frame, viewport: frame, cuts: cuts) }
            }
            inside.append((e, frame))
            next = value(e, kAXParentAttribute).flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
        }
        return []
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
@MainActor
final class ContentFollower {
    /// Chromium's positions are right again this long after the last scroll event.
    static let settle = 0.6

    private let marks: RecordingMarks
    private var chains: [UUID: [[ContentAnchor]]] = [:]
    private var scrolledAt = Date.distantPast
    private var monitor: Any?
    private var loop: Task<Void, Never>?
    private var pause: Task<Void, Never>?

    init(marks: RecordingMarks) {
        self.marks = marks
        marks.onAdd = { [weak self] in self?.attach($0) }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0, let at = event.cgEvent?.location else { return }
            MainActor.assumeIsolated { self?.scrolled(at: at) }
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
        marks.onAdd = { _ in }
    }

    /// A scroll at `global` (Quartz). One over another window doesn't move these marks' content.
    func scrolled(at global: CGPoint) {
        guard marks.front?.frame.contains(global) == true else { return }
        scrolledAt = .now
        guard !marks.scrolling else { return }
        marks.scrolling = true
        pause?.cancel()
    }

    private var settled: Bool { Date.now.timeIntervalSince(scrolledAt) > Self.settle }

    /// Finds what a new mark sits on. Chromium builds its page's elements only when first asked, and after a scroll it takes a
    /// moment for them to be where they are on screen, so it is asked again for up to a second.
    // ponytail: scrolling on in that second leaves the mark without an anchor; add up the scroll events if that bites.
    private func attach(_ mark: RecordingMarks.Mark) {
        guard let window = mark.window, AXIsProcessTrusted() else { return }
        let points = mark.places.map { CGPoint(x: $0.x + window.offset.dx, y: $0.y + window.offset.dy) }
        let made = Date.now
        Task { [weak self] in
            for _ in 0..<10 {
                let found = await Task.detached(priority: .userInitiated) { () -> [[ContentAnchor]] in
                    guard let frame = RecordingSession.windowFrame(window.id) else { return [] }
                    return points.map { ContentAnchor.chain(at: $0, pid: window.pid, window: frame.origin) }.filter { !$0.isEmpty }
                }.value
                guard let self else { return }
                let stale = self.marks.scrolling || self.scrolledAt > made
                if let a = found.first?.first, !a.cuts || !stale {
                    self.chains[mark.id] = found
                    self.marks.attach(mark.id, .init(shift: .zero, inSight: true, viewport: a.viewport, lags: a.cuts))
                    return
                }
                guard self.scrolledAt <= made else { return }
                try? await Task.sleep(for: .milliseconds(100))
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
            }
        }
        if settled, self.settled, marks.scrolling { marks.scrolling = false }
        return .milliseconds(marks.scrolling ? 16 : 100)
    }
}
