import AppKit
import SwiftUI

/// Spec 046: the one main window ("Recorder AI"): sidebar and detail. Replaces 013's after-recording window, 007's
/// Recordings window and the Settings window. Hidden while recording and left out of screen capture.
final class MainWindow: NSWindow {
    let nav: MainNav
    private let host: NSHostingController<AnyView>

    static let defaultSize = NSSize(width: 1100, height: 760)
    static let frameName = "RecorderMain"

    init(nav: MainNav, agent: AgentMonitor, runs: AgentRuns? = nil, content: some View) {
        self.nav = nav
        host = NSHostingController(rootView: AnyView(content))
        super.init(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        title = "Recorder AI"
        isReleasedWhenClosed = false
        sharingType = .none
        applyAppearance()
        backgroundColor = Self.ground
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .line
        collectionBehavior = Self.joinsActiveSpace
        contentMinSize = NSSize(width: 900, height: 600)
        host.sizingOptions = []
        contentViewController = host
        setContentSize(Self.defaultSize)
        // Size and place are remembered across launches.
        if !setFrameUsingName(Self.frameName) { center() }
        setFrameAutosaveName(Self.frameName)

        let status = NSTitlebarAccessoryViewController()
        status.layoutAttribute = .trailing
        let statusView = NSHostingView(rootView: AgentTitleStatus(agent: agent, runs: runs))
        statusView.frame.size = statusView.fittingSize
        status.view = statusView
        addTitlebarAccessoryViewController(status)
        // Settings › Appearance applies at once.
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAppearance() }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.collectionBehavior = Self.joinsActiveSpace }
        }
    }

    static let ground = NSColor(name: nil) { $0.isDark ? NSColor(hex: 0x15171A) : NSColor(hex: 0xF6F5F2) }

    /// 021: the page is clear and what is behind the window shows through. The title bar stays solid.
    var isGlass = false {
        didSet {
            guard isGlass != oldValue else { return }
            if isGlass, styleMask.contains(.fullScreen) { toggleFullScreen(nil) } // nothing is behind it there
            isOpaque = !isGlass
            // Not quite clear, so the window keeps its outline and shadow.
            backgroundColor = isGlass ? .white.withAlphaComponent(0.001) : Self.ground
            ignoresMouseEvents = false // said out loud, it holds for the clear parts too
            titleGround.isHidden = !isGlass
            invalidateShadow()
        }
    }

    /// The title bar shows the window's own ground, which Glass takes away.
    private lazy var titleGround: NSView = {
        let view = NSBox()
        view.boxType = .custom
        view.borderWidth = 0
        view.fillColor = Self.ground
        view.autoresizingMask = [.width, .height]
        if let bar = standardWindowButton(.closeButton)?.superview {
            view.frame = bar.bounds
            bar.addSubview(view, positioned: .below, relativeTo: nil)
        }
        return view
    }()

    /// System (nil: follows the Mac and switches with it), Light or Dark.
    func applyAppearance() {
        let wanted = AppearanceChoice.current.appearance
        if appearance?.name != wanted?.name { appearance = wanted }
    }

    /// B-027: open on the active Space, over a full-screen app too, not on the Space the window was first shown on.
    static let joinsActiveSpace: NSWindow.CollectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

    /// An auxiliary window can't enter full screen: be a primary one while in it; leaving it restores `joinsActiveSpace`.
    override func toggleFullScreen(_ sender: Any?) {
        if !styleMask.contains(.fullScreen) { collectionBehavior = .fullScreenPrimary }
        super.toggleFullScreen(sender)
    }

    /// 021: with the focus in the terminal, ⌘F, ⌘C, ⌘V, ⌘+ and ⌘− are its own.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let terminal = RunTerminalView.around(firstResponder), terminal.handleShortcut(event, isFocused: firstResponder === terminal) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// Brings the window forward at `destination` (nil keeps what it shows).
    func show(_ destination: Destination? = nil) {
        if let destination { nav.destination = destination }
        alphaValue = 1
        makeKeyAndOrderFront(nil)
        NSApp.activate()
        // Where macOS still keeps it off this Space, at least tell the user it's ready.
        if !isOnActiveSpace { NSApp.requestUserAttention(.informationalRequest) }
    }

    /// Hides the window for a new recording. Returns whether it was on screen.
    func hideForRecording() -> Bool {
        let wasVisible = isVisible
        nav.detail?.player.player.pause()
        if styleMask.contains(.fullScreen) { toggleFullScreen(nil) }
        orderOut(nil)
        return wasVisible
    }

    override func close() {
        nav.detail?.player.player.pause()
        super.close()
    }
}
