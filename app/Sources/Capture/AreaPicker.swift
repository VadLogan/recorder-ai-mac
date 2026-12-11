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

/// What the capture bar ended with: record a video of the target, or a finished guide (spec 015).
enum PickOutcome {
    case record(CaptureTarget)
    case guide(GuideSession)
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

    /// Nil when cancelled (Cancel, Esc, or Esc while guiding).
    static func pick(_ model: PickerModel) async -> PickOutcome? {
        let center = NSWorkspace.shared.notificationCenter
        let observer = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            guard let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier else { return }
            MainActor.assumeIsolated { model.appActivated(pid: pid) }
        }

        return await withCheckedContinuation { continuation in
            let panel = KeyPanel(frame: NSScreen.with(displayID: model.displayID)?.frame ?? .zero, level: .screenSaver)
            // Never in a still or a video: guide marks, toolbar and label boxes live in this panel.
            panel.sharingType = .none
            var monitor: Any?
            var finished = false
            model.finish = { outcome in
                guard !finished else { return }
                finished = true
                center.removeObserver(observer)
                model.endTargetWatch()
                if outcome != nil { model.save() } else { model.guide?.discard() }
                if let monitor { NSEvent.removeMonitor(monitor) }
                panel.orderOut(nil)
                continuation.resume(returning: outcome)
            }
            // G, P, D, L, ⌘Z and Esc while guiding. Text fields (W/H, a label being typed) get their keys first.
            // A right-click on the panel unchecks the guide tool (B-025), except in a text field (its menu).
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .rightMouseDown]) { event in
                if event.type == .rightMouseDown {
                    guard event.window === panel, !(panel.contentView?.hitTest(event.locationInWindow) is NSText) else { return event }
                    return model.rightClick() ? nil : event
                }
                if NSApp.keyWindow?.firstResponder is NSText { return event }
                return model.key(event) ? nil : event
            }
            panel.contentView = NSHostingView(rootView: PickerView(model: model))
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
        }
    }
}

/// Ways of leaving a guide (spec 017). Done and ⌃⌥R are not leaving: they go to Review.
enum GuideLeave: Equatable {
    case video, cancel, quit, targetClosed

    /// The alert's line under the title.
    var reason: String {
        switch self {
        case .video: "Switching to Video discards it unless you save it first."
        case .cancel: "Closing discards it unless you save it first."
        case .quit: "Quitting Recorder discards it unless you save it first."
        case .targetClosed: "The window you were guiding closed. Leaving discards the guide unless you save it first."
        }
    }
}

/// Guide tools (spec 015), keys P, D, L.
enum GuideTool: String, CaseIterable {
    case point = "Point", draw = "Draw", label = "Label"
    var key: Character { Character(rawValue.prefix(1).lowercased()) }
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
    var rect: CGRect
    var hover: Picked?
    var picked: Picked?
    /// The app the user is working in (B-019): App window mode records its window. Nil = whichever window is on top.
    var focusPID: pid_t?
    /// Set while guiding. Nil is Video, the default every time the bar opens.
    var guide: GuideSession?
    /// Nil: no tool (B-025), clicks on the target reach the app underneath.
    var tool: GuideTool? = .point
    /// The label whose text box is open, and its text.
    var editing: UUID?
    var labelText = ""
    /// The finished mark whose words Edit has open (spec 016), and the text in its box.
    var retyping: UUID?
    var retypeText = ""
    /// Hands each guide mark's audio to the 006 model; set by CaptureController.
    @ObservationIgnored var transcribe: GuideSession.Transcribe = { _ in "" }
    /// Spec 017: the leave alert is open, for this way of leaving.
    var leaving: GuideLeave?
    /// Spec 017: the review panel is open (after Done).
    var reviewing = false
    /// Words edited in the review panel, by mark, applied on Save.
    var reviewText: [UUID: String] = [:]
    /// "Save guide, then switch": writes the guide while the bar goes on. Set by CaptureController.
    @ObservationIgnored var saveGuide: (GuideSession) -> Task<Void, Never> = { _ in Task {} }
    /// Leaves the app; a test replaces it.
    @ObservationIgnored var terminate: () -> Void = { NSApp.terminate(nil) }
    @ObservationIgnored private var targetWatch: Timer?
    /// The stroke being drawn, display-local.
    var stroke: [CGPoint] = []
    @ObservationIgnored var finish: (PickOutcome?) -> Void = { _ in }

    typealias Picked = (ids: [CGWindowID], pid: pid_t, rect: CGRect)

    init(screen: NSScreen, focusPID: pid_t? = nil) {
        self.focusPID = focusPID
        bounds = CGRect(origin: .zero, size: screen.frame.size)
        displayID = screen.displayID
        displayOrigin = CGDisplayBounds(screen.displayID).origin
        let defaults = UserDefaults.standard
        mode = defaults.string(forKey: "captureMode").flatMap(Manifest.Capture.Mode.init) ?? .area
        if let saved = defaults.string(forKey: "captureRect") {
            rect = AreaGeometry.clamp(NSRectFromString(saved), within: bounds)
        } else {
            rect = AreaGeometry.centred(AreaGeometry.defaultSize, in: bounds)
        }
        if mode == .window { refit() }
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
    func save() {
        UserDefaults.standard.set(mode.rawValue, forKey: "captureMode")
        UserDefaults.standard.set(NSStringFromRect(rect), forKey: "captureRect")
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
        guard let selection else { return nil }
        guard mode == .window else { return CaptureTarget(mode: mode, displayID: displayID, rect: selection) }
        return CaptureTarget(mode: mode, displayID: displayID, rect: selection, windowIDs: picked?.ids ?? [],
                             appName: app?.localizedName)
    }

    // MARK: Guide (spec 015)

    /// Guide starts guiding at once on what the bar has picked.
    func startGuide(_ session: GuideSession? = nil) {
        guard guide == nil, target != nil else { return }
        guide = session ?? GuideSession(transcribe: transcribe)
        tool = .point
        targetWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchTarget() }
        }
    }

    func endTargetWatch() {
        targetWatch?.invalidate()
        targetWatch = nil
    }

    /// Back to Video; the marks are dropped. Use `leave(.video)` to ask first.
    func stopGuide() {
        endTargetWatch()
        guide?.discard()
        guide = nil
        retyping = nil
        editing = nil
        leaving = nil
        reviewing = false
        reviewText = [:]
        stroke = []
    }

    // MARK: Leaving and review (spec 017)

    /// At least one mark not saved yet.
    var hasDraft: Bool { !(guide?.marks.isEmpty ?? true) }

    /// Switching to Video, Esc, Cancel, quitting or the target window closing. With a draft the alert asks first and the
    /// microphone stops (the listening mark keeps what was said before), so the question isn't in the words.
    func leave(_ how: GuideLeave) {
        guard guide != nil, leaving == nil else { return }
        commitLabel()
        commitRetype()
        guard hasDraft, let guide else { return close(how) }
        guide.stop()
        if let id = guide.notice { guide.clearNotice(id) }  // no "next mark" hint under the alert
        leaving = how
    }

    /// The alert's default (↵, Esc).
    func keepGuiding() { leaving = nil }

    func discardAndLeave() {
        guard let how = leaving else { return }
        close(how)
    }

    /// Saved in the background (CaptureController shows it once the bar closes), then leaves.
    func saveAndLeave() {
        guard let how = leaving, let guide else { return }
        applyReviewText()
        self.guide = nil
        let saving = saveGuide(guide)
        if how == .quit {
            Task { await saving.value; terminate() }
        } else {
            close(how)
        }
    }

    private func close(_ how: GuideLeave) {
        switch how {
        case .video, .targetClosed: stopGuide()
        case .cancel: finish(nil)
        case .quit: stopGuide(); terminate()
        }
    }

    /// The window being guided is gone (closed, or its app quit): that is leaving too.
    func watchTarget(_ list: [[String: Any]] = PickerModel.windowList()) {
        guard guide != nil, leaving == nil, mode == .window, let p = picked else { return }
        guard Self.resolve(ids: p.ids, pid: p.pid, list, ownPID: getpid(), display: displayRect) == nil else { return }
        picked = nil
        leave(.targetClosed)
    }

    /// Review's Save: the edited words win, then the guide is saved (CaptureController opens the Ready window).
    func saveReview() {
        guard let guide, !guide.marks.isEmpty else { return }
        applyReviewText()
        finish(.guide(guide))
    }

    /// Review's Add more marks: back to guiding, nothing lost.
    func addMoreMarks() {
        applyReviewText()
        reviewing = false
    }

    /// Review's Discard, after its confirmation.
    func discardReview() { finish(nil) }

    func reviewText(of mark: GuideSession.Mark) -> String { reviewText[mark.id] ?? mark.fix }

    private func applyReviewText() {
        guard let guide else { return }
        for (id, text) in reviewText {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, text != guide.marks.first(where: { $0.id == id })?.fix { guide.retype(text, of: id) }
        }
        reviewText = [:]
    }

    /// A click (Point, Label) or a finished stroke (Draw) inside the target, display-local.
    func place(at p: CGPoint) {
        commitLabel()
        commitRetype()
        guard let guide, let target = currentTarget() else { return }
        switch tool {
        case .point: guide.addPoint(p, target: target)
        case .draw, nil: break
        case .label:
            editing = guide.addLabel(p, target: target).id
            labelText = ""
        }
    }

    /// A tool's button: picks it, or unchecks it when it is the one picked (B-025).
    func choose(_ t: GuideTool) {
        if tool == t { uncheck() } else { tool = t }
    }

    /// Right-click while guiding (B-025): unchecks the tool. False when there is none to uncheck, so the click goes on.
    func rightClick() -> Bool {
        guard guide != nil, !reviewing, leaving == nil, tool != nil else { return false }
        uncheck()
        return true
    }

    /// An open label keeps its text, as when another mark is placed. Listening goes on.
    private func uncheck() {
        commitLabel()
        tool = nil
    }

    func finishStroke() {
        defer { stroke = [] }
        commitRetype()
        guard let guide, let target = currentTarget() else { return }
        guide.addDrawing(stroke, target: target)
    }

    /// ↵: the label keeps its text. An empty label is dropped.
    func commitLabel() {
        guard let id = editing, let guide else { return }
        let text = labelText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { guide.remove(id) } else { guide.setText(text, of: id) }
        editing = nil
    }

    /// Esc while typing: the label's mark goes.
    func cancelLabel() {
        if let id = editing { guide?.remove(id) }
        editing = nil
    }

    func undo() {
        if editing != nil { cancelLabel() } else { retyping = nil; guide?.undo() }
    }

    // MARK: Listening (spec 016)

    /// Stop on the listening bot, or Esc: an open label or retype box is placed first.
    func stopListening() {
        commitLabel()
        commitRetype()
        guide?.stop()
    }

    /// Edit on a finished mark's card: its words in a box to retype, and the mark listens again to be said again.
    func edit(_ id: UUID) {
        commitLabel()
        commitRetype()
        guard let guide, let mark = guide.marks.first(where: { $0.id == id }) else { return }
        retypeText = mark.fix
        retyping = id
        guide.listen(to: id)
    }

    /// ↵ in the retype box. Changed text wins over what is said; unchanged, the mark keeps listening's result.
    func commitRetype() {
        guard let id = retyping, let guide else { return }
        retyping = nil
        let text = retypeText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, text != guide.marks.first(where: { $0.id == id })?.fix {
            guide.retype(text, of: id)
        } else if guide.listening == id {
            guide.stop()
        }
    }

    /// Esc in the retype box: the words stay as they were; anything said is still heard.
    func cancelRetype() {
        retypeText = ""
        commitRetype()
    }

    func delete(_ id: UUID) {
        if retyping == id { retyping = nil }
        guide?.remove(id)
    }

    /// Done or ⌃⌥R: the microphone stops and the review panel opens (017). Saving is Review's.
    func done() {
        guard let guide, leaving == nil else { return }
        commitLabel()
        commitRetype()
        guide.stop()
        reviewing = true
    }

    /// The global hot key while the bar is open: Done when guiding, nothing otherwise (as before 015).
    func hotKey() { if guide != nil, !reviewing { done() } }

    /// Keys the panel handles itself; true when used.
    func key(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        let char = event.charactersIgnoringModifiers?.lowercased().first
        guard guide != nil else {
            if mods.isEmpty, char == "g" { startGuide(); return true }
            return false
        }
        // The leave alert: ↵ and Esc keep guiding; nothing else reaches the guide underneath.
        if leaving != nil {
            if event.keyCode == 53 || event.keyCode == 36 || event.keyCode == 76 { keepGuiding() }
            return true
        }
        // Review: Esc goes back to the marks; the tools are off.
        if reviewing {
            if event.keyCode == 53 { addMoreMarks(); return true }
            return false
        }
        // Esc: Stop while a mark listens (016), else leave the guide (017 asks first if there is a draft).
        if event.keyCode == 53 {
            if guide?.listening != nil { stopListening() } else { leave(.cancel) }
            return true
        }
        if mods == .command, char == "z" { undo(); return true }
        if mods.isEmpty, let tool = GuideTool.allCases.first(where: { $0.key == char }) { self.tool = tool; return true }
        return false
    }

    /// The target now; the picked windows are read again in case they moved or closed (B-017, B-019 `resolvePick`).
    private func currentTarget() -> CaptureTarget? {
        resolvePick()
        return target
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
        if model.mode == .area { return AreaGeometry.barCenter(size: barSize, around: model.rect, within: model.bounds) }
        if let barCenter { return barCenter }
        if model.mode == .window, let w = model.picked?.rect {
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
            if model.mode == .window { windowLayer }
            if let guide = model.guide, let r = model.selection {
                GuideMarksLayer(model: model, guide: guide, target: r)
                    .allowsHitTesting(!model.reviewing && model.leaving == nil)
            }
            if model.mode == .area { areaFrame.allowsHitTesting(!model.reviewing) }
            // Which app's window is picked (or why none is), just above the bar so it moves with it (B-019).
            if !model.reviewing {
                captureBar
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { barSize = $0 }
                    .overlay(alignment: .top) {
                        if model.mode == .window { windowStatus.frame(height: 0, alignment: .bottom).offset(y: -12) }
                    }
                    .overlay(alignment: noticeBelow ? .bottom : .top) {
                        if let guide = model.guide { notice(guide) }
                    }
                    .position(barPosition)
            }
            // 017: review after Done, and the leave alert over everything.
            if let guide = model.guide, model.reviewing {
                let f = reviewFrame(model.selection ?? model.bounds)
                ReviewPanel(model: model, guide: guide).frame(width: f.width, height: f.height).position(x: f.midX, y: f.midY)
            }
            if let guide = model.guide, let how = model.leaving {
                let r = model.selection ?? model.bounds
                Color.black.opacity(0.35).allowsHitTesting(true)
                LeaveAlert(model: model, guide: guide, how: how)
                    .position(x: min(max(r.midX, 170), model.bounds.maxX - 170), y: min(max(r.midY, 220), model.bounds.maxY - 220))
            }
        }
        .frame(width: model.bounds.width, height: model.bounds.height)
        // A drag lasts until the picked window or the mode changes (B-021).
        .onChange(of: model.picked?.ids) { barCenter = nil }
        .onChange(of: model.picked?.rect) { barCenter = nil }
        .onChange(of: model.mode) { barCenter = nil }
        .coordinateSpace(.named("picker"))
        .environment(\.colorScheme, .dark)
    }

    /// The review panel: inside the target's right edge when it is wide, else beside it, always on this screen.
    private func reviewFrame(_ r: CGRect) -> CGRect {
        let w: CGFloat = 320
        let h = min(max(r.height - 32, 380), model.bounds.height - 40)
        let x = min(max(r.width >= 2 * w ? r.maxX - 16 - w : r.maxX + 16, 20), model.bounds.maxX - 20 - w)
        let y = min(max(r.minY + 16, 20), model.bounds.maxY - 20 - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Under the bar when there is room, else above it (clear of the window status there).
    private var noticeBelow: Bool { barPosition.y + barSize.height / 2 + 60 < model.bounds.maxY }

    /// Design 14: "Mark n saved…" after Stop; fades after 4 s or on the next mark.
    @ViewBuilder private func notice(_ guide: GuideSession) -> some View {
        Group {
            if let id = guide.notice, let n = guide.number(of: id) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.white)
                        .frame(width: 22, height: 22).background(Color(red: 0x1E / 255, green: 0x7F / 255, blue: 0x45 / 255), in: Circle())
                    Text("Mark \(n) saved. Click or draw on the next thing to show me.")
                }
                .font(.callout)
                .padding(.vertical, 9).padding(.leading, 10).padding(.trailing, 14)
                .background(.white, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.3), radius: 15, y: 12)
                .environment(\.colorScheme, .light)
                .fixedSize()
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.updatesFrequently)
                .task(id: id) {
                    try? await Task.sleep(for: .seconds(4))
                    guide.clearNotice(id)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.3), value: guide.notice)
        .frame(height: 0, alignment: noticeBelow ? .top : .bottom)
        .offset(y: noticeBelow ? 12 : (model.mode == .window ? -52 : -12))
        .allowsHitTesting(false)
    }

    /// Everything outside the selection is dimmed and not recorded.
    private var dim: some View {
        let hole = model.mode == .window && model.guide == nil ? (model.picked ?? model.hover)?.rect : model.selection
        return Path { p in
            p.addRect(model.bounds)
            if let hole { p.addRect(hole) }
        }
        .fill(.black.opacity(model.mode == .screen ? 0.15 : model.guide != nil ? 0.42 : 0.5), style: FillStyle(eoFill: true))
        .allowsHitTesting(false)
    }

    private var areaFrame: some View {
        let r = model.rect
        return ZStack(alignment: .topLeading) {
            Rectangle().strokeBorder(model.guide == nil ? .white : GuideStyle.blue, lineWidth: 2)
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
                    // While guiding a click on the desktop keeps the current window (clicks on it place marks instead).
                    if let w = model.window(at: p) { model.picked = w } else if model.guide == nil { model.picked = nil }
                }
            // Another window under the pointer: clicking it overrides the focused app's pick.
            if let h = model.hover, h.ids != model.picked?.ids {
                Rectangle().strokeBorder(.white.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .frame(width: h.rect.width, height: h.rect.height)
                    .offset(x: h.rect.minX, y: h.rect.minY)
                    .allowsHitTesting(false)
            }
            // While guiding, GuideMarksLayer outlines the target in blue.
            if let w = model.picked, model.guide == nil {
                Rectangle().strokeBorder(Color.accentColor, lineWidth: 3)
                    .frame(width: w.rect.width, height: w.rect.height)
                    .offset(x: w.rect.minX, y: w.rect.minY)
                    .allowsHitTesting(false)
            }
        }
    }

    /// "[icon] Google Chrome · 1728 × 1084" for the picked window, else the no-window message.
    private var windowStatus: some View {
        HStack(spacing: 8) {
            if let w = model.picked {
                let app = NSRunningApplication(processIdentifier: w.pid)
                if let icon = app?.icon { Image(nsImage: icon).resizable().frame(width: 24, height: 24) }
                Text(verbatim: "\(app?.localizedName ?? "App window") · \(Int(w.rect.width)) × \(Int(w.rect.height))").monospacedDigit()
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
        HStack(spacing: 14) {
            Picker("Video or Guide", selection: Binding(get: { model.guide != nil },
                                                        set: { $0 ? model.startGuide() : model.leave(.video) })) {
                Text("Video").tag(false)
                Text("Guide").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help("Video records the screen. Guide (G): point at things and say what to change, one still per mark.")
            Divider().frame(height: 20)
            if let guide = model.guide { guideControls(guide) } else { videoControls }
        }
        .padding(10)
        // Drag by the bar's background; the controls keep their own clicks.
        // Light bar on the dark dim: the dark one vanished against a dark Dock.
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.965).opacity(0.97))
            .shadow(color: .black.opacity(0.5), radius: 15, y: 10)
            .pointerStyle(model.mode == .area ? nil : barDragStart == nil ? .grabIdle : .grabActive)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("picker"))
                .onChanged { v in
                    let start = barDragStart ?? barPosition
                    barDragStart = start
                    barCenter = clampBar(CGPoint(x: start.x + v.translation.width, y: start.y + v.translation.height))
                }
                .onEnded { _ in
                    barDragStart = nil
                    if model.mode == .screen, let barCenter { savedBar = NSStringFromPoint(barCenter) }
                }, including: model.mode == .area ? .subviews : .all))
        .environment(\.colorScheme, .light)
        .fixedSize()
    }

    /// The guide toolbar (design 03): target, tools, token count, Done. No timer. Placed like the capture bar (B-020, B-021).
    @ViewBuilder private func guideControls(_ guide: GuideSession) -> some View {
        Picker("What to show", selection: $model.mode) {
            ForEach([Manifest.Capture.Mode.area, .window, .screen], id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        Divider().frame(height: 20)
        HStack(spacing: 4) {
            ForEach(GuideTool.allCases, id: \.self) { tool in
                let on = model.tool == tool
                Button(tool.rawValue) { model.choose(tool) }
                    .buttonStyle(.bordered)
                    .tint(on ? GuideStyle.orange : nil)
                    .fontWeight(on ? .semibold : .regular)
                    .help(on ? "Click or right-click to turn \(tool.rawValue) off" : "\(tool.rawValue) (\(String(tool.key).uppercased()))")
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityValue(on ? "Selected" : "Not selected")
            }
        }
        Divider().frame(height: 20)
        Text("\(TokenEstimator.format(guide.tokens)) tokens").fontWeight(.semibold).monospacedDigit()
            .help("Approximate cost of handing over the guide")
        Button("Done") { model.done() }
            .buttonStyle(.borderedProminent)
            .help("Save the guide (⌃⌥R)")
    }

    /// The 004 bar (with B-018–B-021), unchanged.
    @ViewBuilder private var videoControls: some View {
        let size = model.selection?.size ?? model.bounds.size
        HStack(spacing: 14) {
            Picker("What to record", selection: $model.mode) {
                ForEach([Manifest.Capture.Mode.screen, .window, .area], id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()

            if model.mode == .area {
                HStack(spacing: 6) {
                    sizeField("W", \.width)
                    sizeField("H", \.height)
                }
            } else if let summary = model.mode.summary {
                Text(summary).font(.callout).foregroundStyle(.secondary)
                    .frame(width: 300, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("≈ \(TokenEstimator.format(TokenEstimator.perMinute(area: size))) tokens / min").fontWeight(.semibold).monospacedDigit()
                Text("this screen ≈ \(TokenEstimator.format(TokenEstimator.perMinute(area: model.bounds.size)))")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Button("Cancel") { model.finish(nil) }.keyboardShortcut(.cancelAction)
            Button {
                model.resolvePick()
                if let target = model.target { model.finish(.record(target)) }
            } label: { Label("Record", systemImage: "circle.fill") }
                .buttonStyle(.borderedProminent).tint(.red)
                .keyboardShortcut(.defaultAction)
                .disabled(model.target == nil)
        }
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
