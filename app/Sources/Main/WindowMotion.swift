import AppKit

/// Spec 046: how the main window opens on Stop and closes on Start. Pure, so the choices can be tested.
enum WindowMotion {
    struct Plan: Equatable {
        /// Where the window grows from or shrinks to; nil fades only (Reduce Motion, or no origin found).
        var origin: CGRect?
        var duration: Double
        /// Ease-out when opening, ease-in when closing.
        var easeOut: Bool
    }

    /// The scale the window starts from (opening) or ends at (closing).
    static let scale: CGFloat = 0.2

    /// Where Stop was acted on: the HUD when it was visible, else the menu bar icon.
    static func origin(hud: CGRect?, statusItem: CGRect?) -> CGRect? { hud ?? statusItem }

    /// Opening on Stop. Nil when the window is already visible: it only comes forward (the new row slides in).
    static func open(visible: Bool, hud: CGRect?, statusItem: CGRect?, reduceMotion: Bool) -> Plan? {
        guard !visible else { return nil }
        if reduceMotion { return Plan(origin: nil, duration: 0.15, easeOut: true) }
        return Plan(origin: origin(hud: hud, statusItem: statusItem), duration: 0.3, easeOut: true)
    }

    /// Closing on Start: toward where the HUD will appear, else the menu bar icon.
    static func close(hud: CGRect?, statusItem: CGRect?, reduceMotion: Bool) -> Plan {
        if reduceMotion { return Plan(origin: nil, duration: 0.15, easeOut: false) }
        return Plan(origin: origin(hud: hud, statusItem: statusItem), duration: 0.25, easeOut: false)
    }

    /// `frame` scaled to `scale`, centred on `origin`'s centre.
    static func small(_ frame: CGRect, at origin: CGRect) -> CGRect {
        let size = CGSize(width: frame.width * scale, height: frame.height * scale)
        return CGRect(x: origin.midX - size.width / 2, y: origin.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// The HUD's spot before a recording starts: bottom centre of the screen, where `showPanels` puts it by default.
    static func predictedHUD(on screen: NSScreen?) -> CGRect? {
        guard let f = screen?.frame else { return nil }
        return CGRect(x: f.midX - 100, y: f.minY + 36, width: 200, height: 44)
    }

    /// The menu bar icon's frame on screen.
    @MainActor static var statusItemFrame: CGRect? {
        NSApp.windows.first { "\(type(of: $0))".contains("StatusBarWindow") && $0.isVisible }?.frame
    }

    @MainActor static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

extension MainWindow {
    /// Stop: shows the window at `destination`, growing out of `plan.origin` (or fading in), or just brings it forward.
    func open(_ destination: Destination?, plan: WindowMotion.Plan?) {
        guard let plan else { return show(destination) }
        let target = frame
        alphaValue = 0
        if let origin = plan.origin { setFrame(WindowMotion.small(target, at: origin), display: false) }
        show(destination)
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = plan.duration
            context.timingFunction = CAMediaTimingFunction(name: plan.easeOut ? .easeOut : .easeIn)
            animator().alphaValue = 1
            if plan.origin != nil { animator().setFrame(target, display: true) }
        }
        // Ends where it must even if the display didn't redraw meanwhile (asleep, locked).
        DispatchQueue.main.asyncAfter(deadline: .now() + plan.duration + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                if self.frame != target { self.setFrame(target, display: true) }
                self.alphaValue = 1
            }
        }
    }

    /// Start: shrinks toward `plan.origin` (or fades) and hides; returns once the window is fully hidden, so no frame of
    /// it reaches the recording. Returns whether it was visible.
    func close(plan: WindowMotion.Plan) async -> Bool {
        guard isVisible, !styleMask.contains(.fullScreen) else { return hideForRecording() }
        nav.detail?.player.player.pause()
        let restore = frame
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = plan.duration
            context.timingFunction = CAMediaTimingFunction(name: plan.easeOut ? .easeOut : .easeIn)
            animator().alphaValue = 0
            if let origin = plan.origin { animator().setFrame(WindowMotion.small(restore, at: origin), display: true) }
        }, completionHandler: nil)
        // Waits the animation's length rather than its completion handler: a display that doesn't redraw (asleep,
        // locked) may never call it, and Start must not wait forever.
        try? await Task.sleep(for: .seconds(plan.duration + 0.02))
        orderOut(nil)
        setFrame(restore, display: false)
        alphaValue = 1
        return true
    }
}
