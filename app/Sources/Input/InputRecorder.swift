import AppKit

/// Clicks via a global mouse-down monitor plus a 10 Hz cursor sampler. No keyboard events, by design.
/// A global monitor for mouse events needs no Accessibility permission (only key events do), and it
/// never sees clicks on this app's own windows, so the HUD's Stop button stays out of the package.
@Observable @MainActor
final class InputRecorder {
    private(set) var clicks: [Click] = []
    private(set) var cursor: [CursorSample] = []
    @ObservationIgnored private let start: Date
    /// Capture area in Quartz global points, re-read on every event so window mode follows the window.
    @ObservationIgnored private let area: () -> CGRect?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var timer: Timer?
    /// Each click kept (inside the area), with its Quartz global point and whether it hit one of Recorder's windows (033 marks).
    @ObservationIgnored var onClick: ((Click, _ global: CGPoint, _ onOwnWindow: Bool) -> Void)?

    init(start: Date, area: @escaping () -> CGRect?) {
        self.start = start
        self.area = area
    }

    func begin() {
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            let button: Click.Button = switch event.type {
            case .leftMouseDown: .left
            case .rightMouseDown: .right
            default: .other
            }
            let own = event.cgEvent.map(OwnWindows.hit) ?? false
            MainActor.assumeIsolated { self?.record(button, at: Self.mouse, onOwnWindow: own) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sampleCursor() }
        }
    }

    func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        timer?.invalidate()
        timer = nil
    }

    private var now: Double { (Date().timeIntervalSince(start) * 100).rounded() / 100 }

    /// The pointer in Quartz global points.
    private static var mouse: CGPoint {
        AreaGeometry.cocoaToQuartz(NSEvent.mouseLocation, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
    }

    /// Pointer position relative to the area, or nil when it is outside (dropped).
    private func areaPoint(_ global: CGPoint = mouse) -> CGPoint? {
        guard let area = area() else { return nil }
        return AreaGeometry.areaPoint(global, area: area)
    }

    func record(_ button: Click.Button, at global: CGPoint, onOwnWindow: Bool = false) {
        guard let p = areaPoint(global) else { return }
        let click = Click(t: now, x: p.x.rounded(), y: p.y.rounded(), button: button)
        clicks.append(click)
        onClick?(click, global, onOwnWindow)
    }

    private func sampleCursor() {
        guard let p = areaPoint() else { return }
        cursor.append(CursorSample(t: now, x: p.x.rounded(), y: p.y.rounded()))
    }
}
