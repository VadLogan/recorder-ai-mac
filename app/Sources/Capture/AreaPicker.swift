import AppKit
import SwiftUI

/// What the picker returns. `rect` is display-local points, top-left origin.
struct CaptureTarget {
    var mode: Manifest.Capture.Mode
    var displayID: CGDirectDisplayID
    var rect: CGRect
    /// Window mode: the picked window, or every window it is drawn from (B-017). Empty otherwise.
    var windowIDs: [CGWindowID] = []
    /// Window mode: the app the window belongs to, for error messages (B-019).
    var appName: String?
    /// A meeting's choices (037); nil for a Video recording.
    var meeting: Meeting?

    /// What the recording HUD sits next to: the area or the recorded window (B-020, B-021). Nil = This screen, or no window.
    var barAnchor: CGRect? {
        mode == .screen || rect.isEmpty ? nil : rect
    }
}

/// What the capture bar calls each mode (B-018: "Whole screen" read as every monitor, "Window" as this screen).
extension Manifest.Capture.Mode {
    var title: String {
        switch self {
        case .screen: "This screen"
        case .window: "App window"
        case .area: "Area"
        }
    }

    /// Shown in the capture bar; Area needs none, its W × H fields say it.
    var summary: String? {
        switch self {
        case .screen: "Records everything on this screen as you move between apps on it. The other screens aren't recorded."
        case .window: "Records the window of the app you're using, even full screen. Switch apps (⌘-Tab) to change it. Whatever covers it isn't recorded."
        case .area: nil
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    static func with(displayID: CGDirectDisplayID) -> NSScreen? { screens.first { $0.displayID == displayID } }
}

/// Borderless panel that can take keyboard focus (Esc, Return, the W/H fields).
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    convenience init(frame: NSRect, level: NSWindow.Level) {
        self.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }
}

/// Canvas row 3. Opens on the screen under the pointer.
// ponytail: one screen per pick (the one under the pointer); a panel per display if multi-monitor picking matters.
@MainActor
enum AreaPicker {
    static func model() -> PickerModel? {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return nil }
        // The app the user was in, read before we take focus (B-019).
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return PickerModel(screen: screen, focusPID: front == getpid() ? nil : front)
    }

    /// Nil when cancelled (Cancel, Esc).
    static func pick(_ model: PickerModel) async -> CaptureTarget? {
        let center = NSWorkspace.shared.notificationCenter
        let observer = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            guard let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier else { return }
            MainActor.assumeIsolated { model.appActivated(pid: pid) }
        }
        // M and V switch Meeting and Video (037); not while typing in the W / H fields.
        let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard modifiers.isEmpty, !(NSApp.keyWindow?.firstResponder is NSText),
                  let chars = event.charactersIgnoringModifiers else { return event }
            return MainActor.assumeIsolated { model.key(chars) } ? nil : event
        }

        return await withCheckedContinuation { continuation in
            let panel = KeyPanel(frame: NSScreen.with(displayID: model.displayID)?.frame ?? .zero, level: .screenSaver)
            // Never in a video.
            panel.sharingType = .none
            var finished = false
            model.finish = { outcome in
                guard !finished else { return }
                finished = true
                center.removeObserver(observer)
                if let keys { NSEvent.removeMonitor(keys) }
                if outcome != nil { model.save() }
                panel.orderOut(nil)
                continuation.resume(returning: outcome)
            }
            panel.contentView = NSHostingView(rootView: PickerView(model: model))
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
        }
    }
}

@Observable @MainActor
final class PickerModel {
    let bounds: CGRect
    let displayID: CGDirectDisplayID
    /// Quartz global origin of this display, for window hit-testing.
    let displayOrigin: CGPoint
    var mode: Manifest.Capture.Mode {
        didSet { if mode == .window && oldValue != .window { refit() } }
    }
    /// Video or Meeting (037). Video every time the bar opens.
    var kind = CaptureKind.video {
        didSet { if kind != oldValue { kindChanged() } }
    }
    /// Meeting's Audio only: no picture, `mode` stays as it was underneath.
    var audioOnly = false
    /// Whose sound is Others; nil = all apps.
    var others: OthersApp?
    /// The Others pop-up's apps, read when Meeting is picked.
    private(set) var othersApps: [OthersMenu.Entry] = []
    /// Video's mode while Meeting is picked, restored on the way back.
    @ObservationIgnored private var videoMode: Manifest.Capture.Mode?
    @ObservationIgnored private let defaults: UserDefaults
    var rect: CGRect
    var hover: Picked?
    var picked: Picked?
    /// The app the user is working in (B-019): App window mode records its window. Nil = whichever window is on top.
    var focusPID: pid_t?
    @ObservationIgnored var finish: (CaptureTarget?) -> Void = { _ in }

    typealias Picked = (ids: [CGWindowID], pid: pid_t, rect: CGRect)

    convenience init(screen: NSScreen, focusPID: pid_t? = nil, defaults: UserDefaults = .standard) {
        self.init(size: screen.frame.size, displayID: screen.displayID, focusPID: focusPID, defaults: defaults)
    }

    init(size: CGSize, displayID: CGDirectDisplayID, focusPID: pid_t? = nil, defaults: UserDefaults = .standard) {
        self.focusPID = focusPID
        self.defaults = defaults
        bounds = CGRect(origin: .zero, size: size)
        self.displayID = displayID
        displayOrigin = CGDisplayBounds(displayID).origin
        mode = defaults.string(forKey: "captureMode").flatMap(Manifest.Capture.Mode.init) ?? .area
        if let saved = defaults.string(forKey: "captureRect") {
            rect = AreaGeometry.clamp(NSRectFromString(saved), within: bounds)
        } else {
            rect = AreaGeometry.centred(AreaGeometry.defaultSize, in: bounds)
        }
        if mode == .window { refit() }
    }

    /// Meeting brings back its last target and Others app (if it is running); Video gets its mode back.
    private func kindChanged() {
        if kind == .meeting {
            videoMode = mode
            othersApps = OthersMenu.current()
            others = OthersMenu.remembered(defaults.string(forKey: Self.meetingOthersKey), in: othersApps)
            if let saved = defaults.string(forKey: Self.meetingTargetKey).flatMap(MeetingManifest.Capture.Mode.init) { choice = saved }
        } else {
            audioOnly = false
            if let videoMode { mode = videoMode }
        }
    }

    static let meetingTargetKey = "meetingTarget"
    static let meetingOthersKey = "meetingOthers"

    /// The target control's segment: Audio only (Meeting only) or a mode.
    var choice: MeetingManifest.Capture.Mode {
        get { audioOnly ? .audioOnly : MeetingManifest.Capture.Mode(rawValue: mode.rawValue) ?? .area }
        set {
            audioOnly = kind == .meeting && newValue == .audioOnly
            if let m = Manifest.Capture.Mode(rawValue: newValue.rawValue) { mode = m }
        }
    }

    /// The target control's segments: Audio only is never offered in Video.
    var choices: [MeetingManifest.Capture.Mode] {
        (kind == .meeting ? [.audioOnly] : []) + [.screen, .window, .area]
    }

    /// What the screen shows as picked: nil with Audio only.
    var shown: Manifest.Capture.Mode? { audioOnly ? nil : mode }

    /// M: Meeting, V: Video. True when the key was used.
    func key(_ chars: String) -> Bool {
        switch chars.lowercased() {
        case "m": kind = .meeting
        case "v": kind = .video
        default: return false
        }
        return true
    }

    /// Fits the frame to the focused app's frontmost window (B-019).
    func refit() {
        picked = focusPID.map { appWindow(pid: $0) } ?? topWindow()
    }

    /// Another app became active while the picker is open: follow it. Our own activation is ignored.
    func appActivated(pid: pid_t) {
        guard pid != getpid() else { return }
        focusPID = pid
        guard mode == .window else { return }
        refit()
        // ⌘-Tab to an app on another Space: its windows are on screen only once the Space has switched.
        if picked == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.mode == .window, self.focusPID == pid, self.picked == nil else { return }
                self.refit()
            }
        }
    }

    /// At Record: the picked window IDs may have gone stale; take the same app's current window if so.
    func resolvePick() {
        guard mode == .window, let p = picked else { return }
        picked = Self.resolve(ids: p.ids, pid: p.pid, Self.windowList(), ownPID: getpid(), display: displayRect)
            .map { ($0.ids, $0.pid, local($0.frame)) }
    }

    /// The app the frame is on, else the focused one.
    var app: NSRunningApplication? {
        (picked?.pid ?? focusPID).flatMap { NSRunningApplication(processIdentifier: $0) }
    }

    nonisolated static func noWindowMessage(appName: String?) -> String {
        let hint = "Switch to the app you want to record (⌘-Tab)"
        guard let appName else { return hint }
        return "\(appName) has no window on this screen. \(hint)"
    }

    /// The last mode and area are reused next time.
    /// Meeting keeps its own last target and Others app, so Video's mode stays as Video left it.
    func save() {
        if kind == .meeting {
            defaults.set(choice.rawValue, forKey: Self.meetingTargetKey)
            defaults.set(others?.bundleID, forKey: Self.meetingOthersKey)
        } else {
            defaults.set(mode.rawValue, forKey: "captureMode")
        }
        defaults.set(NSStringFromRect(rect), forKey: "captureRect")
    }

    /// The rect that will be recorded in the current mode, if any.
    var selection: CGRect? {
        switch mode {
        case .area: rect
        case .screen: bounds
        case .window: picked?.rect
        }
    }

    var target: CaptureTarget? {
        let meeting = kind == .meeting ? CaptureTarget.Meeting(audioOnly: audioOnly, others: meetingOthers) : nil
        if audioOnly { return CaptureTarget(mode: .screen, displayID: displayID, rect: bounds, meeting: meeting) }
        guard let selection else { return nil }
        guard mode == .window else { return CaptureTarget(mode: mode, displayID: displayID, rect: selection, meeting: meeting) }
        return CaptureTarget(mode: mode, displayID: displayID, rect: selection, windowIDs: picked?.ids ?? [],
                             appName: app?.localizedName, meeting: meeting)
    }

    /// Whose sound Others records (043): the pop-up's app in This screen and Audio only, the window's app in App window;
    /// nil in Area, whose app is picked at Start.
    var meetingOthers: OthersApp? {
        OthersSource.others(mode: mode, audioOnly: audioOnly, picked: others, window: app.flatMap(OthersSource.app))
    }

    /// The Others pop-up: This screen and Audio only; App window and Area follow what is recorded (043).
    var showsOthersMenu: Bool { kind == .meeting && (audioOnly || mode == .screen) }

    /// Above the bar in Meeting (037): what is shared and "mic and <Others>". Nil in Video, or with no window picked.
    var meetingLabel: String? {
        guard kind == .meeting else { return nil }
        let sources = shown == .area ? "mic and the front app’s sound" : MeetingText.sources(meetingOthers)
        if audioOnly { return "Audio only · \(sources)" }
        guard let selection else { return nil }
        let size = "\(Int(selection.width)) × \(Int(selection.height))"
        let name = switch mode {
        case .window: app?.localizedName ?? mode.title
        case .screen: NSScreen.with(displayID: displayID)?.localizedName ?? mode.title
        case .area: mode.title
        }
        return "\(name) · \(size) · \(sources)"
    }

    private var displayRect: CGRect { CGRect(origin: displayOrigin, size: bounds.size) }
    private func local(_ global: CGRect) -> CGRect { global.offsetBy(dx: -displayOrigin.x, dy: -displayOrigin.y) }

    /// Frontmost normal window under a display-local point, not ours.
    func window(at p: CGPoint) -> Picked? {
        let global = CGPoint(x: p.x + displayOrigin.x, y: p.y + displayOrigin.y)
        return Self.pickWindow(Self.windowList(), ownPID: getpid()) { $0.contains(global) }.map { ($0.ids, $0.pid, local($0.frame)) }
    }

    /// Frontmost visible window on this display, any app: used when the focused app is unknown.
    func topWindow() -> Picked? {
        let display = displayRect
        return Self.pickWindow(Self.windowList(), ownPID: getpid()) { Self.usable($0, on: display) }.map { ($0.ids, $0.pid, local($0.frame)) }
    }

    func appWindow(pid: pid_t) -> Picked? {
        Self.appWindow(Self.windowList(), pid: pid, ownPID: getpid(), display: displayRect).map { ($0.ids, $0.pid, local($0.frame)) }
    }

    nonisolated static func windowList() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    // ponytail: 100 pt floor skips invisible helper windows some apps keep at layer 0.
    nonisolated static func usable(_ frame: CGRect, on display: CGRect) -> Bool {
        frame.intersects(display) && frame.width >= 100 && frame.height >= 100
    }

    /// The frontmost usable window of app `pid` on `display` (Quartz global), merged as in `pickWindow`.
    nonisolated static func appWindow(_ list: [[String: Any]], pid: pid_t, ownPID: pid_t, display: CGRect) -> (ids: [CGWindowID], pid: pid_t, frame: CGRect)? {
        let own = list.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid }
        return pickWindow(own, ownPID: ownPID) { usable($0, on: display) }
    }

    /// Keeps the picked windows if all are still listed (with their current joint frame), else the same app's current window.
    nonisolated static func resolve(ids: [CGWindowID], pid: pid_t, _ list: [[String: Any]], ownPID: pid_t, display: CGRect) -> (ids: [CGWindowID], pid: pid_t, frame: CGRect)? {
        let frames: [CGRect] = ids.compactMap { id in
            guard let info = list.first(where: { ($0[kCGWindowNumber as String] as? CGWindowID) == id }),
                  let dict = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: dict)
        }
        if !ids.isEmpty, frames.count == ids.count { return (ids, pid, frames.dropFirst().reduce(frames[0]) { $0.union($1) }) }
        return appWindow(list, pid: pid, ownPID: ownPID, display: display)
    }

    /// Normal windows (layer 0, not ours, visible) front to back; the first whose Quartz global frame matches,
    /// joined with the windows its app draws it from. Chrome is a page window with toolbar overlays in front of it,
    /// all with the same left edge and width, so same-app windows lined up like that and touching are one window (B-017).
    // ponytail: same-x-and-width heuristic; two separate windows of one app stacked exactly in a column would merge.
    nonisolated static func pickWindow(_ list: [[String: Any]], ownPID: pid_t, where match: (CGRect) -> Bool) -> (ids: [CGWindowID], pid: pid_t, frame: CGRect)? {
        let normal: [(id: CGWindowID, pid: pid_t, frame: CGRect)] = list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict),
                  let id = info[kCGWindowNumber as String] as? CGWindowID else { return nil }
            return (id, pid, frame)
        }
        guard let hit = normal.first(where: { match($0.frame) }) else { return nil }
        var ids = [hit.id], frame = hit.frame
        var grew = true
        while grew {
            grew = false
            for w in normal where !ids.contains(w.id) && w.pid == hit.pid
                && w.frame.minX == frame.minX && w.frame.width == frame.width
                && w.frame.minY <= frame.maxY && w.frame.maxY >= frame.minY {
                ids.append(w.id)
                frame = frame.union(w.frame)
                grew = true
            }
        }
        return (ids, hit.pid, frame)
    }
}

struct PickerView: View {
    @Bindable var model: PickerModel
    @State private var dragStart: CGRect?
    /// Capture bar centre while dragging this time; otherwise the saved spot, else bottom-centre.
    @State private var barCenter: CGPoint?
    @State private var barDragStart: CGPoint?
    @AppStorage("captureBarCenter") private var savedBar = ""
    @State private var barSize: CGSize = .zero

    /// Area mode: the bar hugs the area and can't be dragged (B-020). App window: it hugs the picked window until
    /// dragged, and the drag isn't saved (B-021). This screen, or no window: dragged or saved spot.
    private var barPosition: CGPoint {
        if model.shown == .area { return AreaGeometry.barCenter(size: barSize, around: model.rect, within: model.bounds) }
        if let barCenter { return barCenter }
        if model.shown == .window, let w = model.picked?.rect {
            return AreaGeometry.barCenter(size: barSize, around: w, within: model.bounds, gap: AreaGeometry.windowBarGap)
        }
        return (savedBar.isEmpty ? CGPoint(x: model.bounds.midX, y: model.bounds.maxY - 64)
                                              : clampBar(NSPointFromString(savedBar)))
    }

    /// Keeps the centre on this screen (a saved spot may come from a bigger one).
    // ponytail: clamps the centre, so up to half the bar can leave the screen; still always grabbable.
    private func clampBar(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, model.bounds.minX), model.bounds.maxX),
                y: min(max(p.y, model.bounds.minY + 30), model.bounds.maxY - 30))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            dim
            if model.shown == .window { windowLayer }
            if model.shown == .area { areaFrame }
            // Which app's window is picked (or why none is), just above the bar so it moves with it (B-019).
            captureBar
                .onGeometryChange(for: CGSize.self) { $0.size } action: { barSize = $0 }
                .overlay(alignment: .top) {
                    if model.kind == .meeting || model.shown == .window { windowStatus.frame(height: 0, alignment: .bottom).offset(y: -12) }
                }
                .position(barPosition)
        }
        .frame(width: model.bounds.width, height: model.bounds.height)
        // A drag lasts until the picked window or the mode changes (B-021).
        .onChange(of: model.picked?.ids) { barCenter = nil }
        .onChange(of: model.picked?.rect) { barCenter = nil }
        .onChange(of: model.mode) { barCenter = nil }
        .onChange(of: model.audioOnly) { barCenter = nil }
        .coordinateSpace(.named("picker"))
        .environment(\.colorScheme, .dark)
    }

    /// Everything outside the selection is dimmed and not recorded.
    private var dim: some View {
        let hole = model.audioOnly ? nil : model.mode == .window ? (model.picked ?? model.hover)?.rect : model.selection
        return Path { p in
            p.addRect(model.bounds)
            if let hole { p.addRect(hole) }
        }
        .fill(.black.opacity(model.shown == .screen ? 0.15 : 0.5), style: FillStyle(eoFill: true))
        .allowsHitTesting(false)
    }

    private var areaFrame: some View {
        let r = model.rect
        return ZStack(alignment: .topLeading) {
            Rectangle().strokeBorder(.white, lineWidth: 2)
                .frame(width: r.width, height: r.height)
                .offset(x: r.minX, y: r.minY)
                .allowsHitTesting(false)
            // Inside the area, just above the bottom resize handle.
            moveThumb.position(x: r.midX, y: r.maxY - 26)
            Text("\(Int(r.width)) × \(Int(r.height))")
                .monospacedDigit().padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
                .position(x: r.maxX - 60, y: r.maxY - 24)
                .allowsHitTesting(false)
            ForEach(Handle.allCases, id: \.self) { handle in
                handleView(handle).position(handlePoint(handle, r))
            }
        }
    }

    /// Drag here to move the whole area.
    private var moveThumb: some View {
        // Grip: six dots, two rows of three.
        VStack(spacing: 4) {
            ForEach(0..<2, id: \.self) { _ in
                HStack(spacing: 4) { ForEach(0..<3, id: \.self) { _ in Circle().fill(.white).frame(width: 4, height: 4) } }
            }
        }
            .frame(width: 38, height: 22)
            .background(.black.opacity(0.85), in: Capsule())
            .overlay(Capsule().strokeBorder(.white, lineWidth: 1.5))
            .frame(width: 48, height: 32)
            .contentShape(Rectangle())
            .pointerStyle(dragStart == nil ? .grabIdle : .grabActive)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("picker"))
                .onChanged { v in
                    let start = dragStart ?? model.rect
                    dragStart = start
                    model.rect = AreaGeometry.move(start, by: v.translation, within: model.bounds)
                }
                .onEnded { _ in dragStart = nil })
            .accessibilityLabel("Move area")
    }

    private func handlePoint(_ h: Handle, _ r: CGRect) -> CGPoint {
        CGPoint(x: h.movesLeft ? r.minX : h.movesRight ? r.maxX : r.midX,
                y: h.movesTop ? r.minY : h.movesBottom ? r.maxY : r.midY)
    }

    private func handleView(_ h: Handle) -> some View {
        let corner = (h.movesLeft || h.movesRight) && (h.movesTop || h.movesBottom)
        let horizontal = h == .top || h == .bottom
        let size = corner ? CGSize(width: 10, height: 10) : horizontal ? CGSize(width: 24, height: 6) : CGSize(width: 6, height: 24)
        return RoundedRectangle(cornerRadius: corner ? 1 : 3)
            .fill(.white)
            .overlay(RoundedRectangle(cornerRadius: corner ? 1 : 3).strokeBorder(Color.accentColor))
            .frame(width: size.width, height: size.height)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            .pointerStyle(dragStart == nil ? .grabIdle : .grabActive)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("picker"))
                .onChanged { v in
                    let start = dragStart ?? model.rect
                    dragStart = start
                    model.rect = AreaGeometry.resize(start, handle: h, by: v.translation, within: model.bounds)
                }
                .onEnded { _ in dragStart = nil })
            .accessibilityLabel("Resize handle")
    }

    /// Hover highlights a window, click picks it. The recording follows the window if it moves.
    private var windowLayer: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let p) = phase { model.hover = model.window(at: p) } else { model.hover = nil }
                }
                .onTapGesture(coordinateSpace: .local) { p in
                    model.picked = model.window(at: p)
                }
            // Another window under the pointer: clicking it overrides the focused app's pick.
            if let h = model.hover, h.ids != model.picked?.ids {
                Rectangle().strokeBorder(.white.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .frame(width: h.rect.width, height: h.rect.height)
                    .offset(x: h.rect.minX, y: h.rect.minY)
                    .allowsHitTesting(false)
            }
            if let w = model.picked {
                Rectangle().strokeBorder(Color.accentColor, lineWidth: 3)
                    .frame(width: w.rect.width, height: w.rect.height)
                    .offset(x: w.rect.minX, y: w.rect.minY)
                    .allowsHitTesting(false)
            }
        }
    }

    /// "[icon] Google Chrome · 1728 × 1084" for the picked window, else the no-window message.
    /// Meeting (037): every target, with "· mic and <Others>".
    private var windowStatus: some View {
        HStack(spacing: 8) {
            if model.shown == .window, let w = model.picked {
                let app = NSRunningApplication(processIdentifier: w.pid)
                if let icon = app?.icon { Image(nsImage: icon).resizable().frame(width: 24, height: 24) }
                Text(verbatim: model.meetingLabel ?? "\(app?.localizedName ?? "App window") · \(Int(w.rect.width)) × \(Int(w.rect.height))").monospacedDigit()
            } else if let label = model.meetingLabel {
                Text(verbatim: label).monospacedDigit()
            } else {
                Text(PickerModel.noWindowMessage(appName: model.app?.localizedName)).multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
        .fixedSize()
        .allowsHitTesting(false)
    }

    private var captureBar: some View {
        videoControls
        .padding(10)
        // Drag by the bar's background; the controls keep their own clicks.
        // Light bar on the dark dim: the dark one vanished against a dark Dock.
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.965).opacity(0.97))
            .shadow(color: .black.opacity(0.5), radius: 15, y: 10)
            .pointerStyle(model.shown == .area ? nil : barDragStart == nil ? .grabIdle : .grabActive)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("picker"))
                .onChanged { v in
                    let start = barDragStart ?? barPosition
                    barDragStart = start
                    barCenter = clampBar(CGPoint(x: start.x + v.translation.width, y: start.y + v.translation.height))
                }
                .onEnded { _ in
                    barDragStart = nil
                    if model.shown == .screen, let barCenter { savedBar = NSStringFromPoint(barCenter) }
                }, including: model.shown == .area ? .subviews : .all))
        .environment(\.colorScheme, .light)
        .fixedSize()
    }

    /// The 004 bar (with B-018–B-021), with the Video | Meeting switch in front (037). Meeting adds Audio only,
    /// the Others pop-up and its own token figure, and drops the long summaries.
    @ViewBuilder private var videoControls: some View {
        let size = model.selection?.size ?? model.bounds.size
        HStack(spacing: 14) {
            Picker("Video or Meeting", selection: $model.kind) {
                ForEach(CaptureKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help("Video: your screen and voice for one task. Meeting: a call, your voice and the others’ (M / V)")

            Picker("What to record", selection: $model.choice) {
                ForEach(model.choices, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()

            if model.showsOthersMenu {
                othersMenu
            }

            if model.shown == .area {
                HStack(spacing: 6) {
                    sizeField("W", \.width)
                    sizeField("H", \.height)
                }
            } else if model.kind == .video, let summary = model.mode.summary {
                Text(summary).font(.callout).foregroundStyle(.secondary)
                    .frame(width: 300, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }

            if model.kind == .meeting {
                Text("≈ \(TokenEstimator.meetingPerMinuteText) tokens / min").fontWeight(.semibold).monospacedDigit()
                    .help("The transcript, plus a frame at each scene change once recorded")
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text("≈ \(TokenEstimator.format(TokenEstimator.perMinute(area: size))) tokens / min").fontWeight(.semibold).monospacedDigit()
                    Text("this screen ≈ \(TokenEstimator.format(TokenEstimator.perMinute(area: model.bounds.size)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Button("Cancel") { model.finish(nil) }.keyboardShortcut(.cancelAction)
            Button {
                model.resolvePick()
                if let target = model.target { model.finish(target) }
            } label: { Label("Record", systemImage: "circle.fill") }
                .buttonStyle(.borderedProminent).tint(.red)
                .keyboardShortcut(.defaultAction)
                .disabled(model.target == nil)
        }
    }

    /// Whose sound is Others (037): All apps, then the running apps with a window, playing ones first.
    private var othersMenu: some View {
        OthersPopUp(entries: model.othersApps, selected: $model.others)
            .fixedSize()
            .help("Whose sound is the Others voice: every app's, or one app's (a call, a browser playing a video)")
    }

    /// Exact size in points, e.g. 390 × 844 for a phone viewport.
    private func sizeField(_ label: String, _ key: WritableKeyPath<CGSize, CGFloat>) -> some View {
        LabeledContent(label) {
            TextField(label, value: Binding(
                get: { Int(model.rect.size[keyPath: key]) },
                set: { value in
                    var size = model.rect.size
                    size[keyPath: key] = CGFloat(value)
                    model.rect = AreaGeometry.clamp(CGRect(origin: model.rect.origin, size: size), within: model.bounds)
                }), format: .number)
            .labelsHidden().frame(width: 56).multilineTextAlignment(.center)
        }
    }
}

/// The Others pop-up button (037): a native pull-down, so each app has its icon, a check and a "playing" line.
struct OthersPopUp: NSViewRepresentable {
    let entries: [OthersMenu.Entry]
    @Binding var selected: OthersApp?

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.target = context.coordinator
        button.action = #selector(Coordinator.picked(_:))
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.select = { selected = $0 }
        let menu = NSMenu()
        // A pull-down shows its first item as the button's title.
        menu.addItem(withTitle: "Others: \(selected?.name ?? "All apps")", action: nil, keyEquivalent: "")
        let all = menu.addItem(withTitle: "All apps", action: nil, keyEquivalent: "")
        all.state = selected == nil ? .on : .off
        menu.addItem(.separator())
        for entry in entries {
            let item = menu.addItem(withTitle: entry.app.name, action: nil, keyEquivalent: "")
            item.representedObject = entry.app.bundleID
            item.state = selected == entry.app ? .on : .off
            if entry.playing == true { item.subtitle = "playing" }
            if let icon = NSRunningApplication(processIdentifier: entry.pid)?.icon?.copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
                // macOS 27 hides menu images unless asked; the icon tells apps with similar names apart.
                if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
            }
        }
        button.menu = menu
        context.coordinator.entries = entries
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator: NSObject {
        var entries: [OthersMenu.Entry] = []
        var select: (OthersApp?) -> Void = { _ in }

        @objc func picked(_ button: NSPopUpButton) {
            guard let item = button.selectedItem, button.indexOfSelectedItem > 0 else { return }
            let id = item.representedObject as? String
            select(id.flatMap { id in entries.first { $0.app.bundleID == id }?.app })
        }
    }
}
