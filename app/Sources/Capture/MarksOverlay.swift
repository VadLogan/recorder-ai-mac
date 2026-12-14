@preconcurrency import CoreGraphics
import AppKit
import SwiftUI

/// Design 031 colours for marks while recording.
enum MarkStyle {
    static let orange = Color(red: 0xC2 / 255, green: 0x41 / 255, blue: 0x0C / 255)
    static let grey = Color(red: 0x6B / 255, green: 0x72 / 255, blue: 0x80 / 255)
    static let ink = Color(red: 0x16 / 255, green: 0x18 / 255, blue: 0x1D / 255)
    static let blue = Color(red: 0x24 / 255, green: 0x57 / 255, blue: 0xD6 / 255)
    static let red = Color(red: 0xB4 / 255, green: 0x23 / 255, blue: 0x18 / 255)
    /// Marks on the dark after-recording window: headings and seek-bar dots (034).
    static let accent = Color(red: 0xE8 / 255, green: 0x76 / 255, blue: 0x2E / 255)
}

/// Whether a mouse event goes to one of Recorder's own windows (the HUD, a mark, an input): the window server's answer,
/// so transparent pixels and windows that ignore the mouse don't count.
enum OwnWindows {
    static func hit(_ event: CGEvent) -> Bool {
        let n = event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)
        guard n > 0, let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(n)) as? [[String: Any]])?.first else {
            return false
        }
        return (info[kCGWindowOwnerPID as String] as? pid_t) == getpid()
    }
}

/// The active event tap behind Draw (033). Needs Accessibility; runs on the main run loop only while Draw is selected.
@MainActor
final class DrawTap {
    let handler: DrawHandler
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// The swallowed mouse-down, replayed if the press turns out to be a click.
    private var held: CGEvent?

    init(handler: DrawHandler) { self.handler = handler }

    /// False when the tap can't be made (no Accessibility).
    func start() -> Bool {
        if tap != nil { return true }
        let mask = [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        let callback: CGEventTapCallBack = { proxy, type, event, info in
            let tap = Unmanaged<DrawTap>.fromOpaque(info!).takeUnretainedValue()
            return MainActor.assumeIsolated { tap.handle(proxy, type, event) }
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
        held = nil
    }

    private func handle(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let kind: DrawHandler.Event
        switch type {
        case .leftMouseDown: kind = .down
        case .leftMouseDragged: kind = .dragged
        case .leftMouseUp: kind = .up
        default:
            // Disabled by a timeout or user input: turn it back on.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        switch handler.handle(kind, at: event.location, onOwnWindow: kind == .down && OwnWindows.hit(event)) {
        case .pass:
            return Unmanaged.passUnretained(event)
        case .swallow:
            if kind == .down { held = event.copy() } else if kind == .up { held = nil }
            return nil
        case .replay:
            held?.tapPostEvent(proxy)
            held = nil
            return Unmanaged.passUnretained(event)
        }
    }
}

/// Dots, strokes, tooltips and the input over the target (033), in a borderless panel kept out of every capture.
/// Transparent pixels let clicks through to the app; only marks (and the open input) take the mouse.
@MainActor
final class MarksOverlay {
    let panel: KeyPanel
    private let session: RecordingSession
    private let tap: DrawTap

    init(session: RecordingSession) {
        self.session = session
        tap = DrawTap(handler: DrawHandler(marks: session.marks, area: session.area, now: { [weak session] in session?.now ?? 0 }))
        panel = KeyPanel(frame: .zero, level: .floating)
        panel.sharingType = .none
        let size = session.target.rect.size
        let marks = session.marks
        panel.contentView = NSHostingView(rootView: MarksLayer(marks: marks, size: size, close: { [weak self] in self?.closeInput() }))
        follow()
        panel.orderFrontRegardless()
        session.tick = { [weak self] in self?.follow() }
        withObservationTracking { _ = marks.open } onChange: { [weak self] in Task { @MainActor in self?.opened() } }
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
        session.tick = nil
        panel.orderOut(nil)
    }

    /// Window mode: marks move with the window, as the capture does.
    private func follow() {
        guard let area = session.area() else { return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let frame = NSRect(x: area.minX, y: primaryHeight - area.minY - session.target.rect.height, width: session.target.rect.width,
                           height: session.target.rect.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        let mouse = AreaGeometry.cocoaToQuartz(NSEvent.mouseLocation, primaryHeight: primaryHeight)
        let hovered = session.marks.hit(CGPoint(x: mouse.x - area.minX, y: mouse.y - area.minY))
        if hovered != session.marks.hovered { session.marks.hovered = hovered }
    }

    /// An input opened: the panel takes the keyboard. Re-armed for the next change.
    private func opened() {
        if session.marks.open != nil { panel.makeKey() }
        withObservationTracking { _ = session.marks.open } onChange: { [weak self] in Task { @MainActor in self?.opened() } }
    }

    /// ↵, Esc or Delete: the keyboard goes back to the app being recorded.
    private func closeInput() {
        session.marks.open = nil
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }
}

/// Designs 1–3 (031 canvas): 8 pt dots, strokes, the hovered mark's tooltip and the clicked mark's input. Area points.
struct MarksLayer: View {
    @Bindable var marks: RecordingMarks
    let size: CGSize
    let close: () -> Void
    @State private var tipSize = CGSize(width: 220, height: 34)

    /// The input's frame: right of the mark, else left, else below, else above; inside the target where it fits.
    nonisolated static func inputFrame(around mark: CGRect, size: CGSize, in target: CGRect, gap: CGFloat = 8) -> CGRect {
        let y = min(max(mark.midY - size.height / 2, target.minY + 4), target.maxY - 4 - size.height)
        let x = min(max(mark.midX - size.width / 2, target.minX + 4), target.maxX - 4 - size.width)
        let candidates = [
            CGRect(x: mark.maxX + gap, y: y, width: size.width, height: size.height),
            CGRect(x: mark.minX - gap - size.width, y: y, width: size.width, height: size.height),
            CGRect(x: x, y: mark.maxY + gap, width: size.width, height: size.height),
            CGRect(x: x, y: mark.minY - gap - size.height, width: size.width, height: size.height),
        ]
        return candidates.first { target.contains($0) } ?? candidates.first { !$0.intersects(mark) && $0.minX >= target.minX - size.width }
            ?? candidates[0]
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.frame(width: size.width, height: size.height).allowsHitTesting(false)
            ForEach(Array(marks.marks.enumerated()), id: \.element.id) { i, mark in
                if mark.kind == .click { dot(mark, i + 1) } else { stroke(mark, i + 1) }
            }
            if marks.liveStroke.count > 1 {
                Path { $0.addLines(marks.liveStroke) }
                    .stroke(MarkStyle.orange, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    .allowsHitTesting(false)
                    .accessibilityLabel("Drawing in progress")
            }
            if let id = marks.hovered, id != marks.open, let n = marks.number(of: id), let mark = marks.marks[safe: n - 1] {
                let f = Self.inputFrame(around: Self.anchor(mark), size: tipSize, in: bounds, gap: 6)
                MarkTooltip(n: n, text: mark.tooltip)
                    .onGeometryChange(for: CGSize.self, of: \.size) { tipSize = $0 }
                    .offset(x: f.minX, y: f.minY)
                    .allowsHitTesting(false)
            }
            if let id = marks.open, let n = marks.number(of: id), let mark = marks.marks[safe: n - 1] {
                let f = Self.inputFrame(around: Self.anchor(mark), size: MarkNoteInput.size, in: bounds)
                MarkNoteInput(n: n, title: Self.inputTitle(mark),
                              text: Binding(get: { mark.typed }, set: { marks.type($0, of: id) }),
                              close: close, delete: { marks.remove(id); close() })
                    .id(id)
                    .offset(x: f.minX, y: f.minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private var bounds: CGRect { CGRect(origin: .zero, size: size) }

    /// What the tooltip and input must not cover.
    static func anchor(_ mark: RecordingMarks.Mark) -> CGRect {
        if let p = mark.point { return CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12) }
        return (mark.bounds ?? .zero).insetBy(dx: -6, dy: -6)
    }

    /// "Mark 3 · Click on Storage" (design 3).
    static func inputTitle(_ mark: RecordingMarks.Mark) -> String {
        mark.kind == .drawing ? "Drawing" : mark.element.map { "Click on \($0.label ?? $0.role)" } ?? "Click"
    }

    private func dot(_ mark: RecordingMarks.Mark, _ n: Int) -> some View {
        let p = mark.point ?? .zero
        return ZStack {
            // 1% black: invisible, but not transparent, so the window takes the click (B-024).
            Circle().fill(.black.opacity(0.01)).frame(width: 14, height: 14)
            if mark.isLive {
                Circle().fill(MarkStyle.orange).frame(width: 8, height: 8)
                    .background(Circle().fill(.white).padding(-1.5))
                    .shadow(color: .black.opacity(0.4), radius: 1.5, y: 1)
            } else {
                Circle().fill(.white).frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(MarkStyle.grey, style: StrokeStyle(lineWidth: 1.5, dash: [2.2, 1.2])))
            }
        }
        .contentShape(Circle())
        .modifier(MarkHit(marks: marks, mark: mark, n: n))
        .offset(x: p.x - 7, y: p.y - 7)
    }

    private func stroke(_ mark: RecordingMarks.Mark, _ n: Int) -> some View {
        let path = Path { $0.addLines(mark.stroke) }
        // 6 pt each side of the path takes the mouse; the rest stays clear for the app.
        let hit = path.strokedPath(StrokeStyle(lineWidth: 12, lineCap: .round, lineJoin: .round))
        return ZStack(alignment: .topLeading) {
            hit.fill(.black.opacity(0.01))
            if mark.isLive {
                path.stroke(MarkStyle.orange, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            } else {
                path.stroke(MarkStyle.grey, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round, dash: [5, 4]))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .contentShape(hit)
        .modifier(MarkHit(marks: marks, mark: mark, n: n))
    }
}

/// A click opens the input (and never reaches the app: the mark is Recorder's window).
private struct MarkHit: ViewModifier {
    let marks: RecordingMarks
    let mark: RecordingMarks.Mark
    let n: Int

    func body(content: Content) -> some View {
        content
            .onTapGesture { marks.open = mark.id }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(mark.accessibilityLabel(n))
            .accessibilityValue(mark.typedText)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { marks.open = mark.id }
    }
}

/// Design 1–2 tooltip: "Mark n · <task, or how to add one>".
struct MarkTooltip: View {
    let n: Int
    let text: String

    var body: some View {
        (Text("Mark \(n)").bold() + Text(" · \(text)"))
            .font(.system(size: 12)).lineSpacing(2)
            .foregroundStyle(.white)
            .frame(maxWidth: 280, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(MarkStyle.ink, in: RoundedRectangle(cornerRadius: 8))
            .shadow(color: .black.opacity(0.3), radius: 11, y: 8)
            .fixedSize()
    }
}

/// Design 3: a clicked mark's input. ↵ or Esc closes it, Delete removes the mark.
struct MarkNoteInput: View {
    static let size = CGSize(width: 300, height: 98)
    let n: Int
    let title: String
    @Binding var text: String
    let close: () -> Void
    let delete: () -> Void
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mark \(n) · \(title)").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(red: 0x4A / 255, green: 0x50 / 255, blue: 0x5C / 255)).lineLimit(1)
            TextField("", text: $text, prompt: Text("Type what to change here").foregroundStyle(Color(white: 0.55)))
                .textFieldStyle(.plain)
                .font(.system(size: 13)).foregroundStyle(MarkStyle.ink)
                .padding(.horizontal, 8).padding(.vertical, 7)
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(red: 0xC4 / 255, green: 0xC9 / 255, blue: 0xD2 / 255)))
                .focused($typing)
                .onSubmit(close)
                .onExitCommand(perform: close)
                .accessibilityLabel("What to change at mark \(n)")
            HStack(spacing: 8) {
                Text("↵ or Esc closes").font(.system(size: 11)).foregroundStyle(Color(red: 0x5B / 255, green: 0x62 / 255, blue: 0x70 / 255))
                Spacer()
                Button(action: delete) {
                    Text("Delete").font(.system(size: 11, weight: .semibold)).foregroundStyle(MarkStyle.red)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.white, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(red: 0xE3 / 255, green: 0xC5 / 255, blue: 0xC5 / 255)))
                }
                .buttonStyle(.plain)
                .help("Remove this mark")
            }
        }
        .padding(8)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(.white, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(MarkStyle.blue, lineWidth: 2))
        .shadow(color: .black.opacity(0.35), radius: 13, y: 10)
        .environment(\.colorScheme, .light)
        .onAppear { typing = true }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
