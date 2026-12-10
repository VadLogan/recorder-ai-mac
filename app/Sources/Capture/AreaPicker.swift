import AppKit
import SwiftUI

/// What the picker returns. `rect` is display-local points, top-left origin.
struct CaptureTarget {
    var mode: Manifest.Capture.Mode
    var displayID: CGDirectDisplayID
    var rect: CGRect
    /// Window mode: the picked window, or every window it is drawn from (B-017). Empty otherwise.
    var windowIDs: [CGWindowID] = []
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
        return PickerModel(screen: screen)
    }

    /// Nil when cancelled (Cancel, Esc, or Esc while guiding).
    static func pick(_ model: PickerModel) async -> PickOutcome? {
        await withCheckedContinuation { continuation in
            let panel = KeyPanel(frame: NSScreen.with(displayID: model.displayID)?.frame ?? .zero, level: .screenSaver)
            // Never in a still or a video: guide marks, toolbar and label boxes live in this panel.
            panel.sharingType = .none
            var monitor: Any?
            var finished = false
            model.finish = { outcome in
                guard !finished else { return }
                finished = true
                if outcome != nil { model.save() }
                if let monitor { NSEvent.removeMonitor(monitor) }
                panel.orderOut(nil)
                continuation.resume(returning: outcome)
            }
            // G, P, D, L, ⌘Z and Esc while guiding. Text fields (W/H, a label being typed) get their keys first.
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                if NSApp.keyWindow?.firstResponder is NSText { return event }
                return model.key(event) ? nil : event
            }
            panel.contentView = NSHostingView(rootView: PickerView(model: model))
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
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
        didSet { if mode == .window && picked == nil { picked = topWindow() } }
    }
    var rect: CGRect
    var hover: (ids: [CGWindowID], rect: CGRect)?
    var picked: (ids: [CGWindowID], rect: CGRect)?
    /// Set while guiding. Nil is Video, the default every time the bar opens.
    var guide: GuideSession?
    var tool = GuideTool.point
    /// The label whose text box is open, and its text.
    var editing: UUID?
    var labelText = ""
    /// The stroke being drawn, display-local.
    var stroke: [CGPoint] = []
    @ObservationIgnored var finish: (PickOutcome?) -> Void = { _ in }

    init(screen: NSScreen) {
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
        if mode == .window { picked = topWindow() }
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
        return CaptureTarget(mode: mode, displayID: displayID, rect: selection, windowIDs: mode == .window ? picked?.ids ?? [] : [])
    }

    // MARK: Guide (spec 015)

    /// Guide starts guiding at once on what the bar has picked.
    func startGuide() {
        guard guide == nil, target != nil else { return }
        guide = GuideSession()
        tool = .point
    }

    /// Back to Video. Marks are discarded (017 adds the leave alert).
    func stopGuide() {
        guide = nil
        editing = nil
        stroke = []
    }

    /// A click (Point, Label) or a finished stroke (Draw) inside the target, display-local.
    func place(at p: CGPoint) {
        commitLabel()
        guard let guide, let target = currentTarget() else { return }
        switch tool {
        case .point: guide.addPoint(p, target: target)
        case .draw: break
        case .label:
            editing = guide.addLabel(p, target: target).id
            labelText = ""
        }
    }

    func finishStroke() {
        defer { stroke = [] }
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
        if editing != nil { cancelLabel() } else { guide?.undo() }
    }

    /// Done or ⌃⌥R: saving is the caller's (CaptureController).
    func done() {
        guard let guide else { return }
        commitLabel()
        finish(.guide(guide))
    }

    /// The global hot key while the bar is open: Done when guiding, nothing otherwise (as before 015).
    func hotKey() { if guide != nil { done() } }

    /// Keys the panel handles itself; true when used.
    func key(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        let char = event.charactersIgnoringModifiers?.lowercased().first
        guard guide != nil else {
            if mods.isEmpty, char == "g" { startGuide(); return true }
            return false
        }
        if event.keyCode == 53 { finish(nil); return true }  // Esc: cancel the guide
        if mods == .command, char == "z" { undo(); return true }
        if mods.isEmpty, let tool = GuideTool.allCases.first(where: { $0.key == char }) { self.tool = tool; return true }
        return false
    }

    /// The target now; a picked window's frame (all the windows it is drawn from, B-017) is read again in case it moved.
    private func currentTarget() -> CaptureTarget? {
        if mode == .window, let ids = picked?.ids, !ids.isEmpty {
            let frames = ids.compactMap(RecordingSession.windowFrame)
            if frames.count == ids.count, let first = frames.first {
                picked = (ids, frames.dropFirst().reduce(first) { $0.union($1) }.offsetBy(dx: -displayOrigin.x, dy: -displayOrigin.y))
            }
        }
        return target
    }

    /// Frontmost normal window under a display-local point, not ours.
    func window(at p: CGPoint) -> (ids: [CGWindowID], rect: CGRect)? {
        let global = CGPoint(x: p.x + displayOrigin.x, y: p.y + displayOrigin.y)
        return frontmostWindow { $0.contains(global) }
    }

    /// Frontmost visible window on this display, pre-picked in Window mode.
    func topWindow() -> (ids: [CGWindowID], rect: CGRect)? {
        let display = CGRect(origin: displayOrigin, size: bounds.size)
        // ponytail: 100 pt floor skips invisible helper windows some apps keep at layer 0.
        return frontmostWindow { $0.intersects(display) && $0.width >= 100 && $0.height >= 100 }
    }

    private func frontmostWindow(where match: (CGRect) -> Bool) -> (ids: [CGWindowID], rect: CGRect)? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let w = Self.pickWindow(list, ownPID: getpid(), where: match) else { return nil }
        return (w.ids, w.frame.offsetBy(dx: -displayOrigin.x, dy: -displayOrigin.y))
    }

    /// Normal windows (layer 0, not ours, visible) front to back; the first whose Quartz global frame matches,
    /// joined with the windows its app draws it from. Chrome is a page window with toolbar overlays in front of it,
    /// all with the same left edge and width, so same-app windows lined up like that and touching are one window (B-017).
    // ponytail: same-x-and-width heuristic; two separate windows of one app stacked exactly in a column would merge.
    nonisolated static func pickWindow(_ list: [[String: Any]], ownPID: pid_t, where match: (CGRect) -> Bool) -> (ids: [CGWindowID], frame: CGRect)? {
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
        return (ids, frame)
    }
}

private struct PickerView: View {
    @Bindable var model: PickerModel
    @State private var dragStart: CGRect?
    /// Capture bar centre while dragging this time; otherwise the saved spot, else bottom-centre.
    @State private var barCenter: CGPoint?
    @State private var barDragStart: CGPoint?
    @AppStorage("captureBarCenter") private var savedBar = ""

    private var barPosition: CGPoint {
        barCenter ?? (savedBar.isEmpty ? CGPoint(x: model.bounds.midX, y: model.bounds.maxY - 64)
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
            if let guide = model.guide, let r = model.selection { GuideMarksLayer(model: model, guide: guide, target: r) }
            if model.mode == .area { areaFrame }
            captureBar.position(barPosition)
        }
        .frame(width: model.bounds.width, height: model.bounds.height)
        .coordinateSpace(.named("picker"))
        .environment(\.colorScheme, .dark)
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
            if model.guide != nil {
                // Hovering highlights another window; a click picks it.
                if let h = model.hover, h.ids != model.picked?.ids {
                    Rectangle().strokeBorder(GuideStyle.blue.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .frame(width: h.rect.width, height: h.rect.height)
                        .offset(x: h.rect.minX, y: h.rect.minY)
                        .allowsHitTesting(false)
                }
            } else if let w = model.picked ?? model.hover {
                Rectangle().strokeBorder(Color.accentColor, lineWidth: 3)
                    .frame(width: w.rect.width, height: w.rect.height)
                    .offset(x: w.rect.minX, y: w.rect.minY)
                    .allowsHitTesting(false)
                Text(model.picked == nil ? "Click to record this window · \(Int(w.rect.width)) × \(Int(w.rect.height))"
                                         : "This window · \(Int(w.rect.width)) × \(Int(w.rect.height)). Windows on top of it are not captured.")
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
                    .position(x: w.rect.midX, y: w.rect.midY)
                    .allowsHitTesting(false)
            }
        }
    }

    private var captureBar: some View {
        HStack(spacing: 14) {
            Picker("Video or Guide", selection: Binding(get: { model.guide != nil },
                                                        set: { $0 ? model.startGuide() : model.stopGuide() })) {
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
            .pointerStyle(barDragStart == nil ? .grabIdle : .grabActive)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("picker"))
                .onChanged { v in
                    let start = barDragStart ?? barPosition
                    barDragStart = start
                    barCenter = clampBar(CGPoint(x: start.x + v.translation.width, y: start.y + v.translation.height))
                }
                .onEnded { _ in
                    barDragStart = nil
                    if let barCenter { savedBar = NSStringFromPoint(barCenter) }
                }))
        .environment(\.colorScheme, .light)
        .fixedSize()
    }

    /// The guide toolbar (design 03): target, tools, token count, Done. No timer.
    @ViewBuilder private func guideControls(_ guide: GuideSession) -> some View {
        Picker("What to show", selection: $model.mode) {
            Text("Area").tag(Manifest.Capture.Mode.area)
            Text("Window").tag(Manifest.Capture.Mode.window)
            Text("Screen").tag(Manifest.Capture.Mode.screen)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        Divider().frame(height: 20)
        HStack(spacing: 4) {
            ForEach(GuideTool.allCases, id: \.self) { tool in
                let on = model.tool == tool
                Button(tool.rawValue) { model.tool = tool }
                    .buttonStyle(.bordered)
                    .tint(on ? GuideStyle.orange : nil)
                    .fontWeight(on ? .semibold : .regular)
                    .help("\(tool.rawValue) (\(String(tool.key).uppercased()))")
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        Divider().frame(height: 20)
        Text("\(TokenEstimator.format(guide.tokens)) tokens").fontWeight(.semibold).monospacedDigit()
            .help("Approximate cost of handing over the guide")
        Button("Done") { model.done() }
            .buttonStyle(.borderedProminent)
            .help("Save the guide (⌃⌥R)")
    }

    /// The 004 bar, unchanged.
    @ViewBuilder private var videoControls: some View {
        let size = model.selection?.size ?? model.bounds.size
        HStack(spacing: 14) {
            Picker("What to record", selection: $model.mode) {
                Text("Whole screen").tag(Manifest.Capture.Mode.screen)
                Text("Window").tag(Manifest.Capture.Mode.window)
                Text("Area").tag(Manifest.Capture.Mode.area)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()

            if model.mode == .area {
                HStack(spacing: 6) {
                    sizeField("W", \.width)
                    sizeField("H", \.height)
                }
            } else if model.mode == .window && model.picked == nil {
                Text("Hover a window, then click it").foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("≈ \(TokenEstimator.format(TokenEstimator.perMinute(area: size))) tokens / min").fontWeight(.semibold).monospacedDigit()
                Text("whole screen ≈ \(TokenEstimator.format(TokenEstimator.perMinute(area: model.bounds.size)))")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Button("Cancel") { model.finish(nil) }.keyboardShortcut(.cancelAction)
            Button { model.target.map { model.finish(.record($0)) } } label: { Label("Record", systemImage: "circle.fill") }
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
