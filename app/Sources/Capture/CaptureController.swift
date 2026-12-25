import AppKit
import os
import SwiftUI

private let log = Logger(subsystem: "io.github.vadlogan.recorder", category: "capture")

/// Idle → picking → recording → idle. Owns the session and its panels.
@Observable @MainActor
final class CaptureController {
    enum State { case idle, picking, recording(RecordingSession) }

    private(set) var state = State.idle
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let installer: ModelInstaller
    @ObservationIgnored private let agent: AgentMonitor
    @ObservationIgnored private var panels: [NSPanel] = []
    /// Dots, strokes and Draw's event tap while recording (033).
    @ObservationIgnored private var marksOverlay: MarksOverlay?
    /// 045: the bot's "Draw only draws" bubble.
    @ObservationIgnored private var drawOnly: DrawOnlyBubblePanel?
    @ObservationIgnored private let permissions: Permissions
    /// The main window (046): one, created on first use, reused for every Stop and every menu item.
    @ObservationIgnored private(set) var main: MainWindow?
    let nav = MainNav()
    /// Every Stop of this run, newest first. Processing ones head their section of the list; finished ones keep
    /// feeding their detail, so the player and steps carry on where they were.
    private(set) var jobs: [ProcessingJob] = []
    /// Make Secure's runs (047).
    let secure: SecureQueue
    /// Which project each item is about (021).
    let projects: ProjectStore
    /// Claude Code's work on the items (021).
    let runs: AgentRuns
    @ObservationIgnored let notifier = AgentNotifier()

    init(library: Library, installer: ModelInstaller, agent: AgentMonitor, permissions: Permissions = Permissions()) {
        self.library = library
        self.installer = installer
        self.agent = agent
        self.permissions = permissions
        secure = SecureQueue(library: library)
        projects = ProjectStore(file: library.projectsFile, agent: agent)
        nav.projects = projects
        runs = AgentRuns(file: library.runsFile, projects: projects)
        nav.runs = runs
        runs.title = { [weak self] id in
            self?.library.recordings.first { $0.id == id }?.manifest.title ?? self?.library.meetings.first { $0.id == id }?.manifest.title ?? "Untitled"
        }
        runs.onAttention = { [weak self] run in
            guard let self, !(NSApp.isActive && main?.isKeyWindow == true) else { return }
            notifier.run(run.state, item: run.item, title: runs.title(run.item), project: runs.projectName(run.record.project))
        }
        notifier.onOpen = { [weak self] item in self?.showRun(item) }
        secure.onReplaced = { [weak self] in self?.replaced($0) }
        HotKey.register { [weak self] in self?.toggle() }
        nav.resolve = { [weak self] id in
            guard let self else { return nil }
            if let job = jobs.first(where: { $0.itemID == id }) { return job }
            let recording = secure.recordings.first { $0.id == id }, meeting = secure.meetings.first { $0.id == id }
            // An unchanged item keeps its page and the player's place, also through a Make Secure that is canceled (047).
            if let open = nav.detail, open.id == id, open.job.isPackage(recording?.manifest, meeting?.manifest) { return open.job }
            return (recording?.url ?? meeting?.url).map { ProcessingJob(package: $0) }
        }
        nav.listIDs = { [weak self] in
            guard let self else { return [] }
            return jobs.filter { !$0.isFinished }.map(\.itemID) + secure.recordings.map(\.id) + secure.meetings.map(\.id)
        }
        nav.kindOf = { [weak self] id in
            guard let self else { return nil }
            if let job = jobs.first(where: { $0.itemID == id }) { return job.isMeeting ? .meeting : .recording }
            return secure.meetings.contains { $0.id == id } ? .meeting : secure.recordings.contains { $0.id == id } ? .recording : nil
        }
        nav.changed = { [weak self] in
            guard let self else { return }
            // A finished job whose folder went to the Trash would still resolve.
            jobs.removeAll { $0.isFinished && !FileManager.default.fileExists(atPath: $0.folder.path) }
            library.refresh()
            nav.updateDetail()
        }
    }

    /// Make Secure replaced a package (047). A finished job still holds its old transcript, title and marks, and the open
    /// detail plays the old video: both are made again from the new files.
    private func replaced(_ dir: URL) {
        jobs.removeAll { $0.isFinished && $0.folder.lastPathComponent == dir.lastPathComponent }
        if nav.detail?.job.folder.lastPathComponent == dir.lastPathComponent { nav.reloadDetail() }
    }

    /// Opens the main window at `destination` (nil keeps what it shows) and brings it forward.
    func showMain(_ destination: Destination? = nil) {
        mainWindow().show(destination)
    }

    /// A notification was clicked.
    func showRun(_ item: String) {
        runs.run(of: item)?.isOpen = true
        showMain(.item(item))
    }

    /// Global hot key: start from idle, stop while recording; nothing while the bar is open.
    func toggle() {
        switch state {
        case .idle: start()
        case .recording: stop()
        case .picking: break
        }
    }

    var session: RecordingSession? {
        if case .recording(let s) = state { s } else { nil }
    }

    var isIdle: Bool {
        if case .idle = state { true } else { false }
    }

    /// `kind` .meeting (Record next after a meeting, 039) opens the bar in Meeting with the last meeting's target.
    func start(kind: CaptureKind = .video) {
        guard isIdle else { return }
        state = .picking
        Task {
            // Never in the recording: it shrinks toward the HUD's spot and is fully hidden before anything is captured
            // (and excluded from capture anyway, sharingType).
            var wasShowing = false
            if let main {
                wasShowing = await main.close(plan: WindowMotion.close(hud: WindowMotion.predictedHUD(on: main.screen),
                                                                       statusItem: WindowMotion.statusItemFrame,
                                                                       reduceMotion: WindowMotion.reduceMotion))
            }
            guard let model = AreaPicker.model() else {
                state = .idle
                if wasShowing { main?.show() }
                return
            }
            model.kind = kind
            guard let target = await AreaPicker.pick(model) else {
                state = .idle
                if wasShowing { main?.show() }
                return
            }
            do {
                let session = try await RecordingSession(target: target, root: library.root)
                session.failed = { [weak session] error in
                    guard let session, self.session === session else { return }
                    self.end()
                    Task { await session.discard() }
                    Self.alert("The meeting stopped", CaptureError.systemAudio(error.localizedDescription))
                }
                state = .recording(session)
                showPanels(for: session)
            } catch {
                state = .idle
                Self.alert("Couldn't start recording", error)
            }
        }
    }

    func quit() { NSApp.terminate(nil) }

    func stop() {
        guard let session else { return }
        // The HUD fades out while the window grows out of it.
        let hud = self.hud
        hud.map { h in panels.removeAll { $0 === h } }
        hudFrame = hud?.frame
        end()
        if let hud {
            let duration = WindowMotion.reduceMotion ? 0.15 : 0.3
            NSAnimationContext.runAnimationGroup { $0.duration = duration; hud.animator().alphaValue = 0 }
            // After the fade's length, not its completion handler, which a display that doesn't redraw may never call.
            DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.02) { hud.orderOut(nil) }
        }
        let job = ProcessingJob(partial: session.dir, marks: session.marks.marks, finishing: true, meeting: session.meeting != nil)
        finish(job) { try await session.stop() }
    }

    /// B-040: shows `job` at once, in the same run-loop turn as Stop, while `stop` finalizes the capture; then processes it.
    func finish(_ job: ProcessingJob, stop: @escaping () async throws -> URL) {
        showProcessing(job)
        Task {
            do { _ = try await stop() } catch {
                job.finishFailed(job.isMeeting ? "The meeting wasn't saved" : "The recording didn't finish cleanly", error)
                return
            }
            job.finished()
            if job.isMeeting { await processMeeting(job) } else { await process(job) }
        }
    }

    /// Key frames, transcript, package; shows progress in the after-recording window.
    private func process(_ job: ProcessingJob) async {
        let transcribe: PackageWriter.Transcribe = { [installer] video, settings in
            let folder = try await installer.ensure(settings.model)
            return try await Transcriber.transcribe(audio: video, modelFolder: folder, language: settings.language)
        }
        await job.run(transcribe: transcribe)
        library.refresh()
    }

    /// A meeting's key frames and Me / Others transcript (038), shown in the after-recording window (039).
    /// Runs off the main actor, so Record next works meanwhile.
    private func processMeeting(_ job: ProcessingJob) async {
        let transcribe: MeetingProcessor.Transcribe = { [installer] media, settings in
            let folder = try await installer.ensure(settings.model)
            return try await Transcriber.transcribeTracks(media: media, modelFolder: folder, language: settings.language)
        }
        await job.run(meeting: transcribe, diarize: { try await Diarizer.turns(media: $0) })
        if let error = job.error {
            log.error("Meeting failed: \(job.partialURL.path, privacy: .public): \(error, privacy: .public)")
        }
        library.refresh()
    }

    /// Lists `job` first in its section and opens the main window on it (013's live detail). A second Stop selects the
    /// newer job; the older one keeps processing in the list.
    func showProcessing(_ job: ProcessingJob) {
        let window = mainWindow()
        let plan = WindowMotion.open(visible: window.isVisible, hud: hudFrame, statusItem: WindowMotion.statusItemFrame,
                                     reduceMotion: WindowMotion.reduceMotion)
        hudFrame = nil
        if !jobs.contains(where: { $0 === job }) {
            // Already open: the new row slides into the top of the list.
            withAnimation(plan == nil ? .easeOut(duration: 0.3) : nil) { jobs.insert(job, at: 0) }
        }
        if !nav.shows(job.itemID) { nav.projectFilter = .all } // 021: a new recording is always in view
        window.open(.item(job.itemID), plan: plan)
    }

    func mainWindow() -> MainWindow {
        if let main { return main }
        let window = MainWindow(nav: nav, agent: agent, runs: runs, content: MainView(
            nav: nav, capture: self, library: library, agent: agent, permissions: permissions, installer: installer))
        main = window
        return window
    }

    func discard() {
        guard let session else { return }
        end()
        Task { await session.discard() }
    }

    /// The HUD while recording, and its frame at Stop: where the window grows from.
    @ObservationIgnored private weak var hud: KeyPanel?
    @ObservationIgnored private var hudFrame: CGRect?

    private func end() {
        marksOverlay?.close()
        marksOverlay = nil
        drawOnly?.close()
        drawOnly = nil
        HotKey.unregisterTools()
        panels.forEach { $0.orderOut(nil) }
        panels = []
        state = .idle
    }

    private func showPanels(for session: RecordingSession) {
        guard let screen = NSScreen.with(displayID: session.target.displayID) else { return }
        if session.target.mode == .area {
            // Red frame, light dim and label; ignores the mouse so the screen stays usable.
            let overlay = KeyPanel(frame: screen.frame, level: .floating)
            overlay.ignoresMouseEvents = true
            overlay.contentView = NSHostingView(rootView: AreaLockView(session: session, bounds: CGRect(origin: .zero, size: screen.frame.size)))
            overlay.orderFrontRegardless()
            panels.append(overlay)
        }
        // A meeting has no marks: clicks reach the apps untouched (037).
        let marks = session.meeting == nil ? MarksOverlay(session: session) : nil
        marksOverlay = marks
        let bubble = DrawOnlyBubble()
        // 045: after the tap callback returns, so the window server isn't kept waiting.
        marks?.onBlocked = { [weak bubble] in DispatchQueue.main.async { bubble?.blocked() } }
        let select: (MarkTool) -> Void = { [weak marks, weak bubble] tool in
            marks?.select(tool)
            if tool == .point { bubble?.hide() }
        }
        // B-048: ⌃⌥P / ⌃⌥D only while a video records; the same path as the HUD buttons.
        if marks != nil { HotKey.registerTools(select) }
        let hud = KeyPanel(frame: .zero, level: .statusBar)
        let host = NSHostingView(rootView: HUDView(session: session, bubble: bubble, select: select,
                                                   stop: { [weak self] in self?.stop() }))
        hud.contentView = host
        let size = host.fittingSize
        let f = screen.frame
        var origin = CGPoint(x: f.midX - size.width / 2, y: f.minY + 36)
        if let anchor = session.target.barAnchor {
            // Next to the area (B-020) or the recorded window as it was at start (B-021), within the full screen frame.
            // Placed display-local (top-left), then flipped to Cocoa (bottom-left, global).
            let gap: CGFloat = session.target.mode == .window ? AreaGeometry.windowBarGap : 14
            let c = AreaGeometry.barCenter(size: size, around: anchor, within: CGRect(origin: .zero, size: f.size), gap: gap)
            origin = CGPoint(x: f.minX + c.x - size.width / 2, y: f.maxY - c.y - size.height / 2)
        }
        hud.setFrame(NSRect(origin: origin, size: size), display: true)
        hud.orderFrontRegardless()
        panels.append(hud)
        self.hud = hud
        if marks != nil { drawOnly = DrawOnlyBubblePanel(bubble: bubble, hud: hud) }
    }

    private static func alert(_ title: String, _ error: Error) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        NSApp.activate()
        alert.runModal()
    }
}

extension RecordingStatus.Color {
    /// Design 011/03 hexes: the HUD is always dark.
    var hud: Color {
        switch self {
        case .green: Color(red: 0x3D / 255, green: 0xDC / 255, blue: 0x74 / 255)
        case .yellow: Color(red: 1, green: 0xC8 / 255, blue: 0x3D / 255)
        case .red: Color(red: 1, green: 0x4F / 255, blue: 0x3A / 255)
        }
    }
}

/// Canvas 4.1–4.2 with design 011/04–05. Fixed width so a status appearing later isn't clipped.
private struct HUDView: View {
    let session: RecordingSession
    let bubble: DrawOnlyBubble
    let select: (MarkTool) -> Void
    let stop: () -> Void

    var body: some View {
        if let meeting = session.meeting {
            MeetingHUDContent(elapsed: session.elapsed, meLevel: session.micLevel, othersLevel: session.othersLevel,
                              others: MeetingText.othersLabel(meeting.others, quit: session.othersQuit,
                                                              notice: session.target.mode == .area && !meeting.audioOnly && session.elapsed < 5,
                                                              noAccess: session.othersNoAccess),
                              sharing: MeetingText.sharing(session.target), tokens: session.tokens,
                              movable: session.target.mode != .area || meeting.audioOnly, stop: stop)
        } else {
            videoHUD
        }
    }

    private var videoHUD: some View {
        HUDContent(elapsed: session.elapsed, status: session.status, micLevel: session.micLevel,
                   tokens: session.tokens, clicks: session.input.clicks.count,
                   movable: session.target.mode != .area, tool: session.marks.tool, botOrange: bubble.isShowing,
                   select: select, stop: stop)
    }
}

/// The HUD from plain values, so it can be rendered without a recording.
struct HUDContent: View {
    let elapsed: Double
    let status: RecordingStatus
    let micLevel: Float
    let tokens: Double
    let clicks: Int
    var animated = true
    /// B-021: dragged by its background in This screen / App window; Area keeps it next to the area (B-020).
    var movable = false
    /// 033: Point | Draw, between the counts and Stop.
    var tool = MarkTool.point
    /// 045: the bot's headband is orange while its "Draw only draws" bubble shows.
    var botOrange = false
    var select: (MarkTool) -> Void = { _ in }
    let stop: () -> Void

    var body: some View {
        let color = status.color.hud
        // Compact: long texts live in the tooltip (and in the menu).
        HStack(spacing: 12) {
            HUDBot(status: status, animated: animated,
                   tint: botOrange ? NSColor(DrawOnlyBubbleView.orange).cgColor : nil)
            VStack(alignment: .leading, spacing: 1) {
                Text(formatDuration(elapsed)).font(.title3.weight(.semibold)).monospacedDigit()
                Text(status.short).font(.caption).opacity(0.85)
            }
            .foregroundStyle(color)
            // The panel is sized once at start; room for "10:00" and "Can't hear you" so nothing clips later.
            .frame(width: 92, alignment: .leading)
            .hudHelp(status.help)
            Capsule().fill(.white.opacity(0.2)).frame(width: 32, height: 6)
                .overlay(alignment: .leading) { Capsule().fill(color).frame(width: 32 * CGFloat(micLevel), height: 6) }
                .accessibilityLabel("Microphone level")
            VStack(alignment: .leading, spacing: 1) {
                Text("≈ \(TokenEstimator.format(tokens)) tokens").fontWeight(.semibold).monospacedDigit()
                Text("\(clicks) clicks").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .fixedSize()
            .hudHelp("Approximate cost of handing over the recording")
            Rectangle().fill(Color(white: 0.24)).frame(width: 1, height: 22).accessibilityHidden(true)
            MarkToolPicker(tool: tool, select: select)
            Button("Stop", action: stop).buttonStyle(.borderedProminent).tint(.red)
                .hudHelp(Self.stopHelp)
                .accessibilityLabel("Stop recording")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.11).opacity(0.95))
            .gesture(WindowDragGesture(), including: movable ? .all : .subviews))
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }

    static let stopHelp = "Stop recording (⌃⌥R)"
}

/// Design 037/02: the meeting HUD. Red dot, timer, a level for Me and one for Others, what is shared, tokens, Stop.
/// No status bot (a meeting has no length warning or voice check) and no Point | Draw.
struct MeetingHUDContent: View {
    let elapsed: Double
    let meLevel: Float
    let othersLevel: Float
    /// "Others", "Others · Zoom", "Zoom quit" or "No access to app sound".
    let others: String
    /// "Audio only", "This screen", "App window · Zoom", "Area".
    let sharing: String
    let tokens: Double
    var movable = false
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(RecordingStatus.Color.red.hud).frame(width: 9, height: 9).accessibilityHidden(true)
            Text(formatDuration(elapsed)).font(.title3.weight(.semibold)).monospacedDigit()
                // Room for "10:00" so the fixed-size panel doesn't clip later.
                .frame(width: 52, alignment: .leading)
            level("Me", meLevel, help: "Your microphone")
            level(others, othersLevel, help: "System audio: the others in the call")
            Text(sharing).font(.callout).foregroundStyle(.secondary).fixedSize()
            // The panel is sized once at start: room for "≈ 12.3k tokens".
            Text("≈ \(TokenEstimator.format(tokens)) tokens").fontWeight(.semibold).monospacedDigit().fixedSize()
                .frame(minWidth: 112, alignment: .leading)
                .hudHelp("Approximate cost of handing over the meeting")
            Button("Stop", action: stop).buttonStyle(.borderedProminent).tint(.red)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.11).opacity(0.95))
            .gesture(WindowDragGesture(), including: movable ? .all : .subviews))
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }

    private func level(_ label: String, _ value: Float, help: String) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.callout).foregroundStyle(.secondary).fixedSize()
            Capsule().fill(.white.opacity(0.2)).frame(width: 40, height: 6)
                .overlay(alignment: .leading) {
                    Capsule().fill(RecordingStatus.Color.green.hud).frame(width: 40 * CGFloat(value), height: 6)
                }
        }
        .hudHelp(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) level")
        .accessibilityValue("\(Int(value * 100)) percent")
    }
}

/// Design 031/1–2: the mark tool. Exactly one is selected.
struct MarkToolPicker: View {
    let tool: MarkTool
    let select: (MarkTool) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(MarkTool.allCases, id: \.self) { t in
                let on = t == tool
                let ink = on ? Color(red: 1, green: 0xB4 / 255, blue: 0x8A / 255) : Color(white: 0.8)
                Button { select(t) } label: {
                    Text(t.rawValue).font(.system(size: 12, weight: .semibold)).fixedSize()
                        .foregroundStyle(ink)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(on ? Color(red: 0x3A / 255, green: 0x2A / 255, blue: 0x20 / 255) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hudHelp(Self.help(t))
                .accessibilityLabel(t.rawValue)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color(red: 0x26 / 255, green: 0x2A / 255, blue: 0x33 / 255), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mark tool")
    }

    static func help(_ tool: MarkTool) -> String {
        switch tool {
        case .point: "Point: every click in the target is also a mark (⌃⌥P)"
        case .draw: "Draw: drag in the target to draw a mark (⌃⌥D)"
        }
    }
}

/// B-052, canvas "Bot states": breathes, blinks and pulses the ear light or, while a voice problem is active, squints and
/// rocks its head under a flashing glow. The face takes the status colour. Static with Reduce Motion.
struct HUDBot: View {
    let status: RecordingStatus
    var animated = true
    var size: CGFloat = 28
    /// Overrides the status's accessibility label (016: "Listening, mark 2").
    var label: String?
    var tint: CGColor?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let still = reduceMotion || !animated
        // The head leans past its box, so the canvas overhangs the layout frame.
        let overhang = size / 4
        TimelineView(.animation(paused: still)) { timeline in
            let pose = Self.pose(status, at: still ? nil : timeline.date.timeIntervalSinceReferenceDate)
            Canvas { context, _ in
                context.translateBy(x: overhang, y: overhang)
                context.withCGContext { Bot.drawHead($0, pose, tint: tint, side: size) }
            }
            .frame(width: size + 2 * overhang, height: size + 2 * overhang)
        }
        .padding(-overhang)
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(label ?? status.accessibilityLabel)
    }

    /// The pose at time `t` in seconds; nil is the static pose.
    static func pose(_ status: RecordingStatus, at t: Double?) -> BotPose {
        let light = NSColor(status.color.hud).cgColor
        let poor = status.poorVoice
        var pose = BotPose(eyes: poor ? .squint : .open, light: light, glow: poor ? 1 : nil, smile: !poor && status.color == .green)
        guard let t else { return pose }
        /// 0 → 1 → 0 over `period` seconds, eased.
        func wave(_ period: Double) -> CGFloat {
            keyframes(t.truncatingRemainder(dividingBy: period) / period, [(0, 0), (0.5, 1), (1, 0)])
        }
        if poor {
            pose.tilt = -7 + 14 * wave(2.2)
            pose.glow = 1 - 0.65 * wave(0.9)
            pose.lightOpacity = t.truncatingRemainder(dividingBy: 0.6) < 0.3 ? 1 : 0.15
        } else {
            pose.lift = -1.2 * wave(3)
            pose.lightOpacity = 1 - 0.85 * wave(1.2)
            pose.eyeScale = keyframes(t.truncatingRemainder(dividingBy: 4) / 4, [(0, 1), (0.9, 1), (0.94, 0.08), (1, 1)])
        }
        return pose
    }

    /// Eased interpolation between (progress, value) stops.
    private static func keyframes(_ p: Double, _ stops: [(Double, Double)]) -> CGFloat {
        guard let i = stops.firstIndex(where: { $0.0 > p }), i > 0 else { return stops.last!.1 }
        let (p0, v0) = stops[i - 1], (p1, v1) = stops[i]
        let x = (p - p0) / (p1 - p0)
        return v0 + (v1 - v0) * x * x * (3 - 2 * x)
    }
}

/// Canvas 3.4: the area is locked while recording; everything outside is lightly dimmed but usable.
private struct AreaLockView: View {
    let session: RecordingSession
    let bounds: CGRect

    var body: some View {
        let r = session.target.rect
        ZStack(alignment: .topLeading) {
            Path { p in p.addRect(bounds); p.addRect(r) }.fill(.black.opacity(0.15), style: FillStyle(eoFill: true))
            Rectangle().strokeBorder(.red, lineWidth: 2).frame(width: r.width + 4, height: r.height + 4).offset(x: r.minX - 2, y: r.minY - 2)
            HStack(spacing: 6) {
                Circle().fill(.red).frame(width: 8, height: 8)
                Text("\(formatDuration(session.elapsed))  Recording this area · \(Int(r.width)) × \(Int(r.height))").monospacedDigit()
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(.white)
            .offset(x: r.minX, y: max(0, r.minY - 30))
        }
        .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
    }
}
