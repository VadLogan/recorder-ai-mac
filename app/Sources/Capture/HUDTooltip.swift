import AppKit
import SwiftUI

/// B-041: the HUD's tooltips. Recorder is an LSUIElement app and the HUD a non-activating panel, so the recorded app
/// stays active and AppKit never shows `.help` there. One small panel, shown 0.5 s after the pointer enters a control
/// (from an `.activeAlways` tracking area), hidden when it leaves or clicks. Kept out of every capture, never clicked.
@MainActor
final class HUDTooltip {
    static let shared = HUDTooltip()

    let panel: NSPanel
    private(set) var text: String?
    private let delay: TimeInterval
    private weak var owner: NSView?
    private var pending: Task<Void, Never>?
    private var monitor: Any?

    init(delay: TimeInterval = 0.5) {
        self.delay = delay
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.sharingType = .none
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        // Clicks on the HUD reach this app even while another one is active.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.clicked()
            return event
        }
    }

    /// `rect` is the control's frame in screen coordinates.
    func enter(_ owner: NSView, text: String, around rect: NSRect) {
        pending?.cancel()
        self.owner = owner
        let delay = delay
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.owner === owner else { return }
            self.show(text, around: rect)
        }
    }

    func exit(_ owner: NSView) {
        guard self.owner === owner else { return }
        hide()
    }

    func clicked() { hide() }

    private func hide() {
        pending?.cancel()
        pending = nil
        owner = nil
        text = nil
        panel.orderOut(nil)
    }

    private func show(_ text: String, around rect: NSRect) {
        self.text = text
        let host = NSHostingView(rootView: Bubble(text: text))
        panel.contentView = host
        let size = host.fittingSize
        // Above the control, or below it if that would leave the screen; kept inside the screen sideways.
        let screen = (NSScreen.screens.first { $0.frame.intersects(rect) } ?? NSScreen.main)?.visibleFrame ?? .infinite
        var origin = CGPoint(x: rect.midX - size.width / 2, y: rect.maxY + 6)
        if origin.y + size.height > screen.maxY { origin.y = rect.minY - 6 - size.height }
        origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - 4 - size.width)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
    }

    /// Styled like a macOS tooltip.
    private struct Bubble: View {
        let text: String
        var body: some View {
            Text(text)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 280, alignment: .leading)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
                .fixedSize()
        }
    }
}

/// The hover region behind a HUD control. Never hit, so clicks and drags go to the control.
final class HUDHelpRegion: NSView {
    var text = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        // .inVisibleRect follows the view's size, so one area is enough. .activeAlways: fires while another app is active.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func mouseEntered(with event: NSEvent) {
        guard let window else { return }
        HUDTooltip.shared.enter(self, text: text, around: window.convertToScreen(convert(bounds, to: nil)))
    }

    override func mouseExited(with event: NSEvent) { HUDTooltip.shared.exit(self) }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { HUDTooltip.shared.exit(self) }
        super.viewWillMove(toWindow: newWindow)
    }
}

private struct HUDHelp: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> HUDHelpRegion { HUDHelpRegion() }
    func updateNSView(_ view: HUDHelpRegion, context: Context) { view.text = text }
}

extension View {
    /// `.help` for the HUD: a tooltip that shows while another app is active (B-041), plus the accessibility hint.
    func hudHelp(_ text: String) -> some View {
        background(HUDHelp(text: text)).accessibilityHint(text)
    }
}
