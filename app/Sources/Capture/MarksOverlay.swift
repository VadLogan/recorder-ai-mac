@preconcurrency import CoreGraphics
import AppKit
import SwiftUI

/// Design 031 colours for marks while recording.
enum MarkStyle {
    static let orange = Color(red: 0xC2 / 255, green: 0x41 / 255, blue: 0x0C / 255)
    static let ink = Color(red: 0x16 / 255, green: 0x18 / 255, blue: 0x1D / 255)
    static let blue = Color(red: 0x24 / 255, green: 0x57 / 255, blue: 0xD6 / 255)
    /// Marks on the dark after-recording window: headings and seek-bar dots (034).
    static let accent = Color(red: 0xE8 / 255, green: 0x76 / 255, blue: 0x2E / 255)
}

/// Whether a mouse event goes to one of Recorder's own windows (the HUD): the window server's answer,
/// so transparent pixels and windows that ignore the mouse don't count.
enum OwnWindows {
    static func hit(_ event: CGEvent) -> Bool {
        let n = event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)
        guard n > 0, let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(n)) as? [[String: Any]])?.first else {
            return false
        }
        return (info[kCGWindowOwnerPID as String] as? pid_t) == getpid()
    }

    /// Whether a point (Quartz global) is on one of Recorder's visible windows that take the mouse, by frame (B-047).
    /// For the Draw tap: at the head of the session tap the event's window-under-pointer field isn't filled in yet.
    /// The marks overlay and tooltips ignore the mouse, so they don't count.
    @MainActor static func hit(at global: CGPoint) -> Bool {
        guard let height = NSScreen.screens.first?.frame.height else { return false }
        let cocoa = CGPoint(x: global.x, y: height - global.y)
        return NSApp.windows.contains { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(cocoa) }
    }
}

/// The active event tap behind Draw (033). Needs Accessibility; runs on the main run loop only while Draw is selected.
@MainActor
final class DrawTap {
    let handler: DrawHandler
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    init(handler: DrawHandler) { self.handler = handler }

    /// False when the tap can't be made (no Accessibility).
    func start() -> Bool {
        if tap != nil { return true }
        let mask = [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseDragged, .rightMouseUp,
                    .otherMouseDown, .otherMouseDragged, .otherMouseUp, .scrollWheel].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        let callback: CGEventTapCallBack = { proxy, type, event, info in
            let tap = Unmanaged<DrawTap>.fromOpaque(info!).takeUnretainedValue()
            return MainActor.assumeIsolated { tap.handle(type, event) }
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
    }

    /// Runs on the main thread for every mouse event while Draw is on, and the window server waits for it: keep it cheap
    /// (B-039). Drawing only appends a point and marks the live view dirty.
    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let kind: DrawHandler.Event
        switch type {
        case .leftMouseDown: kind = .down
        case .leftMouseDragged: kind = .dragged
        case .leftMouseUp: kind = .up
        case .rightMouseDown, .otherMouseDown: kind = .press
        case .rightMouseDragged, .rightMouseUp, .otherMouseDragged, .otherMouseUp, .scrollWheel:
            kind = .other
        default:
            // Disabled by a timeout or user input: turn it back on.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        switch handler.handle(kind, at: event.location, onOwnWindow: OwnWindows.hit(at: event.location)) {
        case .pass: return Unmanaged.passUnretained(event)
        case .swallow: return nil
        }
    }
}

/// The Draw stroke being dragged (B-039), apart from the finished marks so they don't redraw on every mouse event.
/// `needsDisplay` is set per event; AppKit draws at most once per display frame.
final class LiveStrokeView: NSView {
    let marks: RecordingMarks
    /// Capture area now, Quartz global (B-049: the stroke shows only over its window, clipped to it).
    let area: () -> CGRect?

    init(marks: RecordingMarks, area: @escaping () -> CGRect? = { nil }) {
        self.marks = marks
        self.area = area
        super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let points = marks.liveStroke
        guard points.count > 1, marks.liveWindow?.id == marks.front?.id,
              let context = NSGraphicsContext.current?.cgContext else { return }
        if let area = area(), let clip = marks.visible(in: area).clip { context.clip(to: clip) }
        context.addLines(between: points)
        context.setStrokeColor(NSColor(MarkStyle.orange).cgColor)
        context.setLineWidth(3)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
    }
}

/// Dots and strokes over the target (033, 042), in a borderless panel kept out of every capture. It ignores the mouse:
/// a click on a mark is just the app's click (042: marks only say where; words are added after recording).
@MainActor
final class MarksOverlay {
    let panel: NSPanel
    private let session: RecordingSession
    private let tap: DrawTap
    private let live: LiveStrokeView
    private let follower: ContentFollower

    init(session: RecordingSession) {
        self.session = session
        let handler = DrawHandler(marks: session.marks, area: session.area, now: { [weak session] in session?.now ?? 0 })
        tap = DrawTap(handler: handler)
        panel = KeyPanel(frame: .zero, level: .floating)
        panel.sharingType = .none
        panel.ignoresMouseEvents = true
        session.marks.refreshFront()
        let marksView = NSHostingView(rootView: MarksLayer(marks: session.marks, size: session.target.rect.size, area: session.area))
        let live = LiveStrokeView(marks: session.marks, area: session.area)
        self.live = live
        follower = ContentFollower(marks: session.marks, area: session.area, tracker: session.pictures)
        handler.redraw = { [weak live] in live?.needsDisplay = true }
        let content = NSView(frame: NSRect(origin: .zero, size: session.target.rect.size))
        for view in [marksView, live] {
            view.frame = content.bounds
            view.autoresizingMask = [.width, .height]
            content.addSubview(view)
        }
        panel.contentView = content
        follow()
        panel.orderFrontRegardless()
        session.tick = { [weak self] in self?.follow() }
    }

    /// 045: a blocked click in the target while Draw is on (called from the tap: keep it cheap).
    var onBlocked: () -> Void {
        get { tap.handler.onBlocked }
        set { tap.handler.onBlocked = newValue }
    }

    /// Point or Draw from the HUD. Draw needs Accessibility: without it macOS is asked and Point stays.
    func select(_ tool: MarkTool) {
        if tool == .draw, !tap.start() {
            AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            return
        }
        if tool == .point { tap.stop() }
        session.marks.tool = tool
    }

    func close() {
        tap.stop()
        follower.close()
        session.tick = nil
        panel.orderOut(nil)
    }

    /// Window mode: marks move with the window, as the capture does. Every mode: marks follow the front window (B-049).
    private func follow() {
        if session.marks.refreshFront() { live.needsDisplay = true }
        guard let area = session.area() else { return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let frame = NSRect(x: area.minX, y: primaryHeight - area.minY - session.target.rect.height, width: session.target.rect.width,
                           height: session.target.rect.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }
}

/// Designs 1–2 (031 canvas, as 042 changes them): 8 pt dots and 3 pt strokes, always solid orange. Area points.
/// Finished marks only: the stroke being drawn is `LiveStrokeView`, on top.
/// Only the marks made on the window in front, where that window and their content are now, clipped to it (B-049, B-066).
struct MarksLayer: View {
    let marks: RecordingMarks
    let size: CGSize
    /// Capture area now, Quartz global; nil: at the origin.
    var area: () -> CGRect? = { nil }

    var body: some View {
        let shown = marks.visible(in: area() ?? CGRect(origin: .zero, size: size))
        let clip = shown.clip ?? CGRect(origin: .zero, size: size)
        ZStack(alignment: .topLeading) {
            Color.clear.frame(width: size.width, height: size.height)
            ForEach(shown.marks, id: \.mark.id) { n, mark, view in
                Group { if mark.kind == .click { dot(mark) } else { stroke(mark.stroke) } }
                    .mask(alignment: .topLeading) { window(view ?? clip) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Mark \(n), \(mark.kind == .click ? "point" : "drawing")")
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .mask(alignment: .topLeading) { window(clip) }
        .allowsHitTesting(false)
    }

    private func window(_ r: CGRect) -> some View { Rectangle().frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY) }

    private func dot(_ mark: RecordingMarks.Mark) -> some View {
        let p = mark.point ?? .zero
        return Circle().fill(MarkStyle.orange).frame(width: 8, height: 8)
            .background(Circle().fill(.white).padding(-1.5))
            .shadow(color: .black.opacity(0.4), radius: 1.5, y: 1)
            .offset(x: p.x - 4, y: p.y - 4)
    }

    private func stroke(_ points: [CGPoint]) -> some View {
        Path { $0.addLines(points) }
            .stroke(MarkStyle.orange, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}
