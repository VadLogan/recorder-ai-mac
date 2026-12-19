import AppKit
import SwiftUI

/// 045: the HUD bot's "Draw only draws" bubble. Shows for 3 s after a blocked click in Draw; another blocked click restarts
/// the 3 s, hovering holds them. Hidden at once by ×, Point (button or ⌃⌥P) and Stop. × also turns it off for good, in this
/// and every later recording (kept in `defaults`). The clock and defaults are injected for tests.
@Observable @MainActor
final class DrawOnlyBubble {
    static let duration: Double = 3
    static let heading = "Draw only draws"
    static let message = "Clicks don't reach the app while Draw is on. Switch to Point ⌃⌥P to click or do anything else."

    private(set) var isShowing = false
    /// Time left while hovered; nil while the time runs.
    private(set) var held: Double?
    @ObservationIgnored private var deadline = 0.0
    @ObservationIgnored private let now: () -> Double
    @ObservationIgnored private let defaults: UserDefaults
    static let dismissedKey = "drawOnlyBubbleDismissed"
    @ObservationIgnored private var timer: Timer?
    /// The panel: shows on true, hides on false.
    @ObservationIgnored var changed: (Bool) -> Void = { _ in }

    init(now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }, defaults: UserDefaults = .standard) {
        self.now = now
        self.defaults = defaults
    }

    /// The user closed it with ×: it never shows again.
    var isDismissed: Bool { defaults.bool(forKey: Self.dismissedKey) }

    /// Seconds left of the 3 s.
    var remaining: Double { held ?? max(0, deadline - now()) }

    func blocked() {
        guard !isDismissed else { return }
        if held != nil { held = Self.duration } else { deadline = now() + Self.duration }
        schedule()
        guard !isShowing else { return }
        isShowing = true
        changed(true)
    }

    func hover(_ inside: Bool) {
        guard isShowing else { return }
        if inside {
            held = remaining
            timer?.invalidate()
        } else if let held {
            deadline = now() + held
            self.held = nil
            schedule()
        }
    }

    /// Hides once the time is up (the timer calls it; tests call it after moving the clock).
    func tick() {
        guard isShowing, held == nil else { return }
        if now() >= deadline { hide() } else { schedule() }
    }

    /// ×: hides it and turns it off for good. The 3 s running out, Point, ⌃⌥P and Stop only `hide`.
    func dismiss() {
        defaults.set(true, forKey: Self.dismissedKey)
        hide()
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        held = nil
        guard isShowing else { return }
        isShowing = false
        changed(false)
    }

    private func schedule() {
        timer?.invalidate()
        guard held == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: max(0.01, deadline - now()), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }
}

/// The bubble's window: borderless, non-activating, out of every capture, a child of the HUD panel so it moves with it.
/// 8 pt under the HUD with the tail up at the bot, or above it (tail down) when there's no room under.
@MainActor
final class DrawOnlyBubblePanel {
    let bubble: DrawOnlyBubble
    let panel: NSPanel
    private weak var hud: NSWindow?

    init(bubble: DrawOnlyBubble, hud: NSWindow) {
        self.bubble = bubble
        self.hud = hud
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = hud.level
        panel.sharingType = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        bubble.changed = { [weak self] in if $0 { self?.show() } else { self?.hide() } }
    }

    /// Stop: gone at once, no fade.
    func close() {
        bubble.changed = { _ in }
        bubble.hide()
        detach()
    }

    private func show() {
        guard let hud, let screen = hud.screen ?? NSScreen.main else { return }
        let content = HoverView { [weak bubble] in bubble?.hover($0) }
        let host = NSHostingView(rootView: DrawOnlyBubbleView(bubble: bubble, tailUp: true, close: { [weak bubble] in bubble?.dismiss() }))
        let size = host.fittingSize
        let pad = DrawOnlyBubbleView.outline
        let gap: CGFloat = 8, tail = DrawOnlyBubbleView.tail.height
        // Body 8 pt from the HUD; the tail reaches back to the HUD's edge.
        var frame = NSRect(x: hud.frame.minX - pad, y: hud.frame.minY - gap + tail + pad - size.height, width: size.width, height: size.height)
        let below = frame.minY >= screen.visibleFrame.minY
        if !below {
            host.rootView = DrawOnlyBubbleView(bubble: bubble, tailUp: false, close: { [weak bubble] in bubble?.dismiss() })
            frame.origin.y = hud.frame.maxY + gap - tail - pad
        }
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        content.frame = host.frame
        content.addSubview(host)
        panel.contentView = content

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var start = frame
        if !reduceMotion { start.origin.y += 6 }  // slides 6 pt down into place
        panel.alphaValue = 0
        panel.setFrame(start, display: false)
        if panel.parent == nil { hud.addChildWindow(panel, ordered: .above) }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(frame, display: true)
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "\(DrawOnlyBubble.heading). \(DrawOnlyBubble.message)",
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func hide() {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.bubble.isShowing else { return }
                self.detach()
            }
        })
    }

    private func detach() {
        hud?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// Hover over the bubble, while another app is active (`.activeAlways`, as B-041's tooltips).
    private final class HoverView: NSView {
        let hover: (Bool) -> Void
        init(hover: @escaping (Bool) -> Void) {
            self.hover = hover
            super.init(frame: .zero)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
        override func mouseEntered(with event: NSEvent) { hover(true) }
        override func mouseExited(with event: NSEvent) { hover(false) }
    }
}

/// Design 045/7: HUD background, 16 pt corners, 2.5 pt dark outline, tail on the bot, ×, and the 3 s line. No shadow.
struct DrawOnlyBubbleView: View {
    let bubble: DrawOnlyBubble
    var tailUp = true
    var close: () -> Void = {}

    static let width: CGFloat = 318
    nonisolated static let tail = CGSize(width: 16, height: 8)
    /// The bot's centre from the HUD's left edge: 16 pt padding plus half of the 28 pt bot.
    nonisolated static let tipX: CGFloat = 30
    /// Room around the shape for the outline.
    static let outline: CGFloat = 2
    static let orange = Color(red: 1, green: 0xB4 / 255, blue: 0x8A / 255)
    static let tagBackground = Color(red: 0x3A / 255, green: 0x2A / 255, blue: 0x20 / 255)
    static let line = Color(red: 0x0B / 255, green: 0x0B / 255, blue: 0x0C / 255)

    var body: some View {
        let shape = BubbleShape(tailUp: tailUp)
        VStack(alignment: .leading, spacing: 4) {
            Text(DrawOnlyBubble.heading).font(.system(size: 13, weight: .semibold)).foregroundStyle(Self.orange)
            Text(message).font(.system(size: 12)).lineSpacing(3)
                .foregroundStyle(Color(red: 0xD6 / 255, green: 0xD9 / 255, blue: 0xDF / 255))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 18, trailing: 40))
        .frame(width: Self.width, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color(red: 0xC9 / 255, green: 0xCE / 255, blue: 0xD8 / 255))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color(red: 0x2E / 255, green: 0x2E / 255, blue: 0x30 / 255)))
                    .overlay(Circle().strokeBorder(Self.line, lineWidth: 2))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .padding(9)
        }
        .overlay(alignment: .bottom) { progress.padding(.horizontal, 16).padding(.bottom, 6) }
        .padding(tailUp ? .top : .bottom, Self.tail.height)
        .background { shape.fill(Color(white: 0.11).opacity(0.95)).overlay(shape.stroke(Self.line, lineWidth: 2.5)) }
        .padding(Self.outline)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
    }

    private var message: AttributedString {
        let text = DrawOnlyBubble.message
        var s = AttributedString(text)
        if let r = s.range(of: "Point ⌃⌥P") {
            s.replaceSubrange(r, with: AttributedString("\u{2009}Point ⌃⌥P\u{2009}"))
            if let r = s.range(of: "\u{2009}Point ⌃⌥P\u{2009}") {
                s[r].backgroundColor = Self.tagBackground
                s[r].foregroundColor = Self.orange
                s[r].font = .system(size: 12, weight: .semibold)
            }
        }
        return s
    }

    /// Time left: a thin orange line that empties over 3 s; still while hovered.
    private var progress: some View {
        TimelineView(.animation(paused: bubble.held != nil || !bubble.isShowing)) { _ in
            let left = bubble.remaining / DrawOnlyBubble.duration
            Capsule().fill(.white.opacity(0.12)).frame(height: 4)
                .overlay(alignment: .leading) {
                    GeometryReader { g in Capsule().fill(MarkStyle.accent).frame(width: g.size.width * left) }
                }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }

    /// The rounded body and its tail as one outline.
    struct BubbleShape: Shape {
        var tailUp: Bool

        func path(in r: CGRect) -> Path {
            let h = DrawOnlyBubbleView.tail.height, w = DrawOnlyBubbleView.tail.width / 2
            let body = tailUp ? CGRect(x: r.minX, y: r.minY + h, width: r.width, height: r.height - h)
                              : CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height - h)
            let x = r.minX + DrawOnlyBubbleView.tipX
            var tail = Path()
            let base = tailUp ? body.minY + 2 : body.maxY - 2
            tail.move(to: CGPoint(x: x - w, y: base))
            tail.addLine(to: CGPoint(x: x, y: tailUp ? r.minY : r.maxY))
            tail.addLine(to: CGPoint(x: x + w, y: base))
            tail.closeSubpath()
            return Path(roundedRect: body, cornerRadius: 16).union(tail)
        }
    }
}
