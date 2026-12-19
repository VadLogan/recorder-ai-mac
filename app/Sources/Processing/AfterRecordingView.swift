import AppKit
import SwiftUI

/// Spec 013: the window that opens on Stop. One instance, reused for the newest recording; hidden while recording
/// and left out of screen capture.
final class AfterRecordingWindow: NSWindow {
    private(set) var job: ProcessingJob?
    private(set) var player = PlayerModel()
    private let library: Library
    private let agent: AgentMonitor
    private let recordNext: (CaptureKind) -> Void
    private let showRecordings: (String) -> Void
    private let host = NSHostingController(rootView: AnyView(EmptyView()))

    init(library: Library, agent: AgentMonitor, recordNext: @escaping (CaptureKind) -> Void, showRecordings: @escaping (String) -> Void) {
        self.library = library
        self.agent = agent
        self.recordNext = recordNext
        self.showRecordings = showRecordings
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 900),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        title = "Recorder AI"
        isReleasedWhenClosed = false
        sharingType = .none
        appearance = NSAppearance(named: .darkAqua)
        backgroundColor = NSColor(Palette.titleBar)
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .line
        collectionBehavior = Self.joinsActiveSpace
        contentMinSize = NSSize(width: 940, height: 640)
        host.sizingOptions = []
        contentViewController = host
        setContentSize(NSSize(width: 1180, height: 900))

        let status = NSTitlebarAccessoryViewController()
        status.layoutAttribute = .trailing
        let statusView = NSHostingView(rootView: AgentTitleStatus(agent: agent))
        statusView.frame.size = statusView.fittingSize
        status.view = statusView
        addTitlebarAccessoryViewController(status)
        NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.collectionBehavior = Self.joinsActiveSpace }
        }
    }

    /// B-027: open on the active Space, over a full-screen app too, not on the Space the window was first shown on.
    static let joinsActiveSpace: NSWindow.CollectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

    /// An auxiliary window can't enter full screen: be a primary one while in it; leaving it restores `joinsActiveSpace`.
    override func toggleFullScreen(_ sender: Any?) {
        if !styleMask.contains(.fullScreen) { collectionBehavior = .fullScreenPrimary }
        super.toggleFullScreen(sender)
    }

    /// Shows `job`, replacing whatever the window showed before. The previous job keeps processing.
    func show(_ job: ProcessingJob) {
        if job !== self.job {
            player.unload()
            player = PlayerModel()
            player.load(job.media)
            self.job = job
            let recordNext = recordNext
            host.rootView = AnyView(AfterRecordingView(
                job: job, player: player, library: library, startsFullScreen: styleMask.contains(.fullScreen),
                // 039: after a meeting, the next one (the bar opens in Meeting with the same target).
                recordNext: { recordNext(job.isMeeting ? .meeting : .video) }, showRecordings: showRecordings,
                close: { [weak self] in self?.close() }
            )
            .id(ObjectIdentifier(job)))
        }
        bringForward()
    }

    private func bringForward() {
        if !isVisible { center() }
        makeKeyAndOrderFront(nil)
        NSApp.activate()
        // Where macOS still keeps it off this Space, at least tell the user it's ready.
        if !isOnActiveSpace { NSApp.requestUserAttention(.informationalRequest) }
    }

    /// Hides the window for a new recording. Returns whether it was on screen.
    func hideForRecording() -> Bool {
        let wasVisible = isVisible
        player.player.pause()
        if styleMask.contains(.fullScreen) { toggleFullScreen(nil) }
        orderOut(nil)
        return wasVisible
    }

    override func close() {
        player.player.pause()
        super.close()
    }
}

/// Design 013 hexes: the window is always dark, like the HUD.
enum Palette {
    static let ground = Color(hex: 0x0E0F11)
    static let window = Color(hex: 0x1A1C20)
    static let titleBar = Color(hex: 0x15171A)
    static let card = Color(hex: 0x15171A)
    static let line = Color(hex: 0x2C2F35)
    static let control = Color(hex: 0x22252A)
    static let controlBorder = Color(hex: 0x3A3D44)
    static let track = Color(hex: 0x34373E)
    static let well = Color(hex: 0x0B0C0E)
    static let cream = Color(hex: 0xF2EDE3)
    static let text = Color(hex: 0xE4DFD5)
    static let secondary = Color(hex: 0xB9B4AA)
    static let tertiary = Color(hex: 0x9C978E)
    static let green = Color(hex: 0x3DDC74)
    static let yellow = Color(hex: 0xFFC83D)
    static let red = Color(hex: 0xFF4F3A)
    static let redText = Color(hex: 0xFF8A7A)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// 010/011's bot glyph with the agent light, and the agent state text, on the right of the title bar.
private struct AgentTitleStatus: View {
    let agent: AgentMonitor

    var body: some View {
        let state = agent.state
        HStack(spacing: 6) {
            Canvas { context, _ in
                let pose = BotPose(eyes: state == .none ? .closed : .open, light: state.color?.cgColor)
                context.withCGContext { Bot.draw($0, pose, ink: NSColor(Palette.cream).cgColor) }
            }
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
            Text(state.title).font(.system(size: 12)).foregroundStyle(Palette.secondary)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Design 013/01.
struct AfterRecordingView: View {
    let job: ProcessingJob
    let player: PlayerModel
    let library: Library
    let recordNext: () -> Void
    let showRecordings: (String) -> Void
    let close: () -> Void
    @State private var isFullScreen: Bool

    init(job: ProcessingJob, player: PlayerModel, library: Library, startsFullScreen: Bool = false,
         recordNext: @escaping () -> Void, showRecordings: @escaping (String) -> Void, close: @escaping () -> Void) {
        self.job = job
        self.player = player
        self.library = library
        self.recordNext = recordNext
        self.showRecordings = showRecordings
        self.close = close
        _isFullScreen = State(initialValue: startsFullScreen)
    }

    @AppStorage(Prefs.afterFramesOpen) private var framesOpen = true
    @AppStorage(Prefs.afterTranscriptOpen) private var transcriptOpen = true
    @State private var confirmDelete = false
    @State private var deleteError: String?
    /// The ready recording's marks (034); nil without marks or until ready.
    @State private var marks: MarksModel?

    private var duration: Double { job.durationSec }
    private var noun: String { job.isMeeting ? "meeting" : "recording" }

    var body: some View {
        Group {
            if isFullScreen {
                FullScreenVideo(job: job, player: player)
            } else {
                ScrollView {
                    HStack(alignment: .top, spacing: 28) {
                        left.frame(maxWidth: .infinity)
                        right.frame(width: 340)
                    }
                    .padding(28)
                }
                .background(Palette.window)
            }
        }
        .foregroundStyle(Palette.cream)
        .environment(\.colorScheme, .dark)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) {
            if $0.object is AfterRecordingWindow { isFullScreen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) {
            if $0.object is AfterRecordingWindow { isFullScreen = false }
        }
        .onChange(of: job.url) { _, url in
            if url != nil { player.replace(with: job.media) }
        }
        // B-040: the video is playable once the capture is finalized.
        .onChange(of: job.isFinishing) { _, finishing in
            if !finishing { player.replace(with: job.media) }
        }
        .onChange(of: job.isReady, initial: true) { _, ready in
            guard ready, marks == nil, let url = job.url, let rect = job.manifest?.capture.rect else { return }
            marks = MarksModel(dir: url, size: CGSize(width: rect.width, height: rect.height))
        }
        .confirmationDialog("Move this \(noun) to the Trash?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) { delete() }
        } message: {
            Text("The \(job.isAudioOnly ? "audio" : "video") and the package for Claude Code go to the Trash. Empty the Trash to free the space.")
        }
    }

    // MARK: Left column

    private var left: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(Self.heading(job)).font(.system(size: 22, weight: .bold))
                Spacer()
                Text(Self.summary(job, marks: marks?.marks.count ?? 0)).font(.system(size: 13)).foregroundStyle(Palette.secondary)
            }
            if job.isAudioOnly {
                // 039: Audio only plays audio.m4a with a plain bar, no picture and no click ticks.
                PlayerControls(player: player, duration: duration, clicks: [])
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Palette.well, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
            } else {
                VideoBox(player: player, duration: duration, clicks: job.clicks, marks: marks?.marks.map(\.t) ?? [], aspect: job.aspect)
            }
            HStack(spacing: 10) {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([job.folder]) }
                Button(job.isMeeting ? "All meetings" : "All recordings") { if let id = job.id { showRecordings(id) } }
                    .disabled(!job.isReady)
                Button("Delete") { confirmDelete = true }
                    .buttonStyle(DarkButton(destructive: true))
                    .disabled(!job.isFinished)
                if let deleteError { Text(deleteError).font(.caption).foregroundStyle(Palette.redText) }
            }
            .buttonStyle(DarkButton())
            keyFrames
            if let marks { MarksSection(model: marks, player: player) }
            transcript
        }
    }

    static func heading(_ job: ProcessingJob) -> String { job.isMeeting ? "Meeting finished" : "Recording finished" }

    /// "Today, 14:32 · 2:14 · 38 clicks · 2 marks"; a meeting's "Today, 14:32 · 52:10 · Me + Others (Zoom)" (039).
    static func summary(_ job: ProcessingJob, marks k: Int) -> String {
        guard let date = job.createdAt else { return "" }
        let start = "\(RecordingRow.date(date)) · \(formatDuration(job.durationSec))"
        if let meeting = job.meeting { return "\(start) · \(meeting.people)" }
        let n = job.clicks.count
        return "\(start) · \(n) \(n == 1 ? "click" : "clicks")" + (k == 0 ? "" : " · \(k) \(k == 1 ? "mark" : "marks")")
    }

    static let audioOnlyFrames = "Audio only: no frames"

    /// The key-frames area's text in place of the strip: nil when the strip shows.
    static func framesNote(_ job: ProcessingJob) -> String? {
        if job.isAudioOnly { return audioOnlyFrames }
        guard job.frames == nil else { return nil }
        return job.isMeeting ? "Key frames show here once they are picked, where the shared screen changes."
                             : "Key frames show here once they are picked, one around each click."
    }

    private var keyFrames: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionToggle(title: "Key frames",
                          badge: job.isAudioOnly ? "None" : job.frames.map { "\($0.count) · \(job.isMeeting ? "where the screen changed" : "one around each click")" } ?? "Waiting",
                          isOpen: $framesOpen)
            if framesOpen {
                if let note = Self.framesNote(job) {
                    Text(note)
                        .font(.system(size: 13)).foregroundStyle(Palette.tertiary)
                        .frame(maxWidth: .infinity, minHeight: 75)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.controlBorder, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                } else if let frames = job.frames {
                    FrameStrip(frames: frames, folder: job.folder, player: player)
                }
            }
        }
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionToggle(title: "Transcript", badge: job.transcript.map { "\(Self.words($0)) words" } ?? "In progress",
                          isOpen: $transcriptOpen)
            if transcriptOpen {
                Group {
                    if let segments = job.transcript {
                        if segments.isEmpty {
                            Text("No speech in this \(noun).")
                        } else {
                            VStack(alignment: .leading, spacing: 4) {
                                TranscriptList(segments: segments, player: player, timeColor: Palette.yellow, highlight: Palette.yellow,
                                               name: { job.meeting?.speakerName($0) ?? Speaker.name($0) })
                                    .font(.system(size: 14)).foregroundStyle(Palette.text)
                            }
                            .padding(.horizontal, -6)
                        }
                    } else {
                        Text("The transcript shows here when transcription finishes.")
                    }
                }
                .font(.system(size: 13)).foregroundStyle(Palette.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
    }

    /// The hand-off: `/recorder:meeting <id>` for a meeting, else `/recorder:last` (with the id unless it is the latest).
    static func prompt(_ job: ProcessingJob, latestID: String?) -> String {
        if job.isMeeting, let id = job.id { return MeetingEntry.prompt(id) }
        return Recording.prompt(job.id == latestID ? nil : job.id, marks: [])
    }

    static func words(_ transcript: [TranscriptSegment]) -> Int {
        transcript.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
    }

    private func delete() {
        do {
            try FileManager.default.trashItem(at: job.folder, resultingItemURL: nil)
            library.refresh()
            close()
        } catch {
            deleteError = error.localizedDescription
        }
    }

    // MARK: Right column

    private var right: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepsCard(job: job)
            if job.isReady, let meeting = job.meeting, meeting.speakers != nil {
                SpeakersCard(manifest: meeting, transcript: job.transcript ?? [], rename: { id, name in
                    do { try job.renameSpeaker(id, to: name); library.refresh() } catch { deleteError = error.localizedDescription }
                })
            }
            HandOffCard(job: job, mark: marks?.selectedItem?.n, latestID: library.ready.first?.id)
            VStack(spacing: 8) {
                Button(action: recordNext) {
                    HStack(spacing: 10) {
                        Circle().fill(Color(hex: 0x1A0A07)).frame(width: 12, height: 12)
                        Text("Record next").font(.system(size: 15, weight: .bold))
                    }
                    .foregroundStyle(Color(hex: 0x1A0A07))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Palette.red, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Text(job.isMeeting ? "Opens the bar in Meeting · this meeting keeps processing in the background"
                                   : "⌃⌥R · this recording keeps processing in the background")
                    .font(.system(size: 12)).foregroundStyle(Palette.tertiary)
            }
        }
    }
}

// MARK: Video

/// 16:10 box with the video, a play button while paused, and the control bar.
struct VideoBox: View {
    let player: PlayerModel
    let duration: Double
    let clicks: [Click]
    var marks: [Double] = []
    let aspect: CGFloat?

    var body: some View {
        // Width from the column, height from 16:10.
        Color.clear.aspectRatio(16 / 10, contentMode: .fit).frame(maxWidth: .infinity).overlay { content }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
    }

    private var content: some View {
        ZStack {
            Palette.well
            PlayerView(player: player.player, controls: .none)
                .aspectRatio(aspect ?? 16 / 10, contentMode: .fit)
                .padding(.bottom, 48)
            if !player.isPlaying {
                Button { player.toggle() } label: {
                    Image(systemName: "play.fill").font(.system(size: 22)).foregroundStyle(Palette.titleBar)
                        .frame(width: 64, height: 64)
                        .background(Palette.cream.opacity(0.92), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play recording")
                .padding(.bottom, 48)
            }
            VStack {
                Spacer()
                PlayerControls(player: player, duration: duration, clicks: clicks, marks: marks, compact: true)
                    .padding(.horizontal, 16)
                    .frame(height: 48)
                    .background(Palette.ground.opacity(0.85))
            }
        }
    }
}

/// Play/pause, time, seek bar with a yellow tick per click, length and the full-screen button.
struct PlayerControls: View {
    let player: PlayerModel
    let duration: Double
    let clicks: [Click]
    /// Mark times (034): orange dots on the seek bar.
    var marks: [Double] = []
    /// The window layout: the play button sits in the video, so the bar starts with the time.
    var compact = false

    var body: some View {
        HStack(spacing: 12) {
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: compact ? 12 : 14))
                    .foregroundStyle(compact ? Palette.cream : Palette.titleBar)
                    .frame(width: compact ? 24 : 36, height: compact ? 24 : 36)
                    .background(compact ? Color.clear : Palette.cream, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            .keyboardShortcut(.space, modifiers: [])
            Text(formatDuration(player.time)).font(.system(size: 12, design: .monospaced))
            ClickTimeline(player: player, duration: duration, clicks: clicks, marks: marks,
                          track: AnyShapeStyle(Palette.track), fill: Palette.cream, marker: Palette.yellow,
                          height: 4, markerHeight: 10)
            Text(formatDuration(duration)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.secondary)
            if compact {
                Button { toggleKeyWindowFullScreen() } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Full screen")
                .keyboardShortcut("f", modifiers: [.control, .command])
            }
        }
        .foregroundStyle(Palette.cream)
    }
}

/// Toggles macOS full screen on the window the click or shortcut came from: it is always the key window.
/// Not a closure in the environment: SwiftUI can't compare closures, so every reader would redraw on each update.
@MainActor func toggleKeyWindowFullScreen() {
    NSApp.keyWindow?.toggleFullScreen(nil)
}

// MARK: Full screen

/// Design 013/02: the video alone, the key-frame strip and controls at the bottom, Exit at the top right.
/// Controls hide after 3 s without mouse movement.
struct FullScreenVideo: View {
    let job: ProcessingJob
    let player: PlayerModel
    @State private var lastMove = Date()
    @State private var controlsShown = true

    var body: some View {
        // Video between the bars, as on the canvas; hidden controls fade out without moving the video.
        VStack(spacing: 0) {
            HStack {
                Text("\(job.isMeeting ? "Meeting" : "Recording") · \(job.createdAt.map(RecordingRow.date) ?? "")")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                Spacer()
                Button { toggleKeyWindowFullScreen() } label: {
                    Label("Exit full screen · Esc", systemImage: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14).frame(height: 40)
                        .background(Palette.control.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 24).frame(height: 80)
            .opacity(controlsShown ? 1 : 0)
            PlayerView(player: player.player, controls: .none)
                .padding(.horizontal, 80).padding(.bottom, 16)
            VStack(alignment: .leading, spacing: 12) {
                if let frames = job.frames {
                    FrameStrip(frames: frames, folder: job.folder, player: player,
                               size: CGSize(width: 96, height: 60), showsClickNumber: false)
                }
                PlayerControls(player: player, duration: job.durationSec, clicks: job.clicks)
            }
            .padding(EdgeInsets(top: 16, leading: 24, bottom: 20, trailing: 24))
            .background(Palette.ground.opacity(0.92))
            .opacity(controlsShown ? 1 : 0)
        }
        .background(.black)
        .onContinuousHover { _ in
            lastMove = .now
            if !controlsShown { withAnimation(.easeOut(duration: 0.2)) { controlsShown = true } }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                if controlsShown, Date().timeIntervalSince(lastMove) > 3 {
                    withAnimation(.easeIn(duration: 0.3)) { controlsShown = false }
                    NSCursor.setHiddenUntilMouseMoves(true)
                }
            }
        }
    }
}

// MARK: Key frames

struct FrameStrip: View {
    let frames: [KeyFrame]
    let folder: URL
    let player: PlayerModel
    var size = CGSize(width: 120, height: 75)
    var showsClickNumber = true
    /// The time under each frame; `.secondary` on a light window (039's Recordings window).
    var textColor: Color = Palette.secondary

    var body: some View {
        let clickNumbers = Self.clickNumbers(frames)
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 10) {
                ForEach(Array(frames.enumerated()), id: \.offset) { i, f in
                    let label = clickNumbers[i].map { "\(formatDuration(f.t)) · click \($0)" } ?? formatDuration(f.t)
                    Button { player.seek(f.t) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            FrameThumb(url: folder.appendingPathComponent(f.file))
                                .frame(width: size.width, height: size.height)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
                            Text(showsClickNumber ? label : formatDuration(f.t))
                                .font(.system(size: 11, design: .monospaced)).foregroundStyle(textColor)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Key frame at \(label)")
                    .accessibilityHint("Plays the recording from here")
                }
            }
            .padding(.bottom, 4)
        }
        .frame(height: size.height + 26)
    }

    /// "click n" for frames picked for a click, counted in order.
    static func clickNumbers(_ frames: [KeyFrame]) -> [Int?] {
        var n = 0
        return frames.map { f in
            guard f.reason == .click else { return nil }
            n += 1
            return n
        }
    }
}

private struct FrameThumb: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Palette.control
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }
        }
        .task(id: url) { image = NSImage(contentsOf: url) }
    }
}

// MARK: Sections, steps, hand-off

/// A heading that collapses its section: chevron, title, badge.
private struct SectionToggle: View {
    let title: String
    let badge: String
    @Binding var isOpen: Bool

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(badge).font(.system(size: 12)).foregroundStyle(Palette.tertiary)
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(badge)")
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        .accessibilityAddTraits(.isHeader)
    }
}

struct StepsCard: View {
    let rows: [Row]
    let header: String
    let failed: Bool

    enum Phase: Equatable { case done, current, pending, failed }
    struct Row: Equatable { var title, detail: String; var state: Phase }

    init(rows: [Row], header: String, failed: Bool) {
        self.rows = rows
        self.header = header
        self.failed = failed
    }

    init(job: ProcessingJob) {
        self.init(rows: Self.rows(job), header: Self.header(job), failed: job.error != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Getting it ready for Claude").font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(header).font(.system(size: 12)).foregroundStyle(failed ? Palette.red : Palette.secondary)
            }
            ForEach(rows, id: \.title) { row in
                HStack(alignment: .top, spacing: 12) {
                    icon(row.state)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.title).font(.system(size: 14, weight: .medium))
                            .foregroundStyle(row.state == .pending ? Palette.tertiary : Palette.cream)
                        Text(row.detail).font(.system(size: 12))
                            .foregroundStyle(row.state == .failed ? Palette.redText : Palette.tertiary)
                            .textSelection(.enabled)
                        if row.state == .current { IndeterminateBar().padding(.top, 6) }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(row.title), \(Self.stateText(row.state)). \(row.detail)")
            }
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
    }

    @ViewBuilder private func icon(_ state: Phase) -> some View {
        switch state {
        case .done:
            Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(Palette.ground)
                .frame(width: 22, height: 22).background(Palette.green, in: Circle())
        case .current:
            Circle().strokeBorder(Palette.yellow, lineWidth: 2).frame(width: 22, height: 22)
                .overlay(Circle().fill(Palette.yellow).frame(width: 8, height: 8))
        case .pending:
            Circle().strokeBorder(Palette.controlBorder, lineWidth: 2).frame(width: 22, height: 22)
        case .failed:
            Circle().strokeBorder(Palette.red, lineWidth: 2).frame(width: 22, height: 22)
                .overlay(Image(systemName: "xmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(Palette.red))
        }
    }

    static func stateText(_ state: Phase) -> String {
        switch state { case .done: "done"; case .current: "in progress"; case .pending: "waiting"; case .failed: "failed" }
    }

    /// Index of the running (or failed) step; the step count once ready. Step 0, the media, is done when the window opens.
    /// A meeting has no matching step (039).
    static func current(_ job: ProcessingJob) -> Int {
        // B-040: step 0 runs while the capture is finalized, and fails there if finalizing does.
        if job.isFinishing { return 0 }
        if job.isMeeting {
            guard !job.isReady else { return 5 }
            switch job.step { case .transcript?: return 2; case .speakers?: return 3; case .package?: return 4; default: return 1 }
        }
        return job.isReady ? 5 : job.step == .package ? 4 : (job.step?.rawValue ?? 0) + 1
    }

    static func header(_ job: ProcessingJob) -> String {
        job.error != nil ? "Failed" : job.isReady ? "Ready" : "Step \(current(job) + 1) of 5"
    }

    static func rows(_ job: ProcessingJob) -> [Row] {
        let words = job.transcript.map(AfterRecordingView.words)
        if job.isMeeting {
            let meeting = job.meeting
            return rows([
                ("Meeting saved", "Finishing the meeting",
                 meeting.map { "\(formatDuration(job.durationSec)) · \($0.people) · \($0.capture.mode.title)" } ?? ""),
                job.isAudioOnly ? ("Picking key frames", AfterRecordingView.audioOnlyFrames, AfterRecordingView.audioOnlyFrames)
                    : ("Picking key frames", "Where the shared screen changes", Self.frames(job.frames?.count ?? 0) + " where the screen changed"),
                ("Transcribing voices", "Me and Others, on-device", "\(words ?? 0) words"),
                ("Telling voices apart", "Others split by voice, on-device", Self.voicesDetail(meeting?.speakers)),
                ("Packaging for the agent", "Transcript and frames", "Available to the recorder MCP server"),
            ], at: current(job), error: job.error)
        }
        return rows([
            ("Video saved", "Finishing the recording", "\(formatDuration(job.manifest?.durationSec ?? 0)) · screen, voice and clicks"),
            ("Picking key frames", "One around each click", "\(job.frames?.count ?? 0) frames around your clicks"),
            ("Transcribing voice", "On-device speech recognition", "\(words ?? 0) words"),
            ("Matching words to marks", "What you said after each mark", Self.marksDetail(job)),
            ("Packaging for the agent", "Transcript, frames and click log", "Available to the recorder MCP server"),
        ], at: current(job), error: job.error)
    }

    /// 044: "2 other voices"; nil means diarization failed (or the meeting is from before 044) and Others stayed whole.
    static func voicesDetail(_ speakers: [MeetingManifest.Speaker]?) -> String {
        guard let n = speakers?.count else { return "Kept as Others" }
        return n == 0 ? "No other voice" : "\(n) other \(n == 1 ? "voice" : "voices")"
    }

    static func frames(_ n: Int) -> String { "\(n) \(n == 1 ? "frame" : "frames")" }

    /// "2 marks". Every mark is kept, with or without words (042).
    static func marksDetail(_ job: ProcessingJob) -> String {
        let n = job.keptMarks ?? job.marks.count
        return n == 0 ? "No marks" : "\(n) \(n == 1 ? "mark" : "marks")"
    }

    /// (title, detail while pending or running, detail once done) per step; `at` is the running or failed step.
    static func rows(_ defs: [(String, String, String)], at: Int, error: String?) -> [Row] {
        defs.enumerated().map { i, d in
            if i < at { return Row(title: d.0, detail: d.2, state: .done) }
            if i == at, let error { return Row(title: d.0, detail: error, state: .failed) }
            return Row(title: d.0, detail: d.1, state: i == at ? .current : .pending)
        }
    }
}

/// A yellow segment sliding along the track: transcription has no real progress (spec, out of scope).
private struct IndeterminateBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            GeometryReader { geo in
                let w = geo.size.width, seg = w * 0.35
                let p = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                Capsule().fill(Palette.yellow).frame(width: seg, height: 4)
                    .offset(x: -seg + (w + seg) * p)
            }
        }
        .frame(height: 4)
        .background(Palette.line)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}

/// "Hand it to Claude Code": `/recorder:last`, and with a mark selected (034) `/recorder:last <n>`. An older recording
/// than the latest is named by its id. A meeting's is `/recorder:meeting <id>` (039).
private struct HandOffCard: View {
    let job: ProcessingJob
    var mark: Int?
    /// The latest ready recording's id.
    var latestID: String?

    /// The recording's id when it isn't the latest.
    private var id: String? { job.id == latestID ? nil : job.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Hand it to Claude Code").font(.system(size: 15, weight: .semibold))
            Text(job.isReady ? (job.isMeeting ? "Ready. Run this in Claude Code and the agent will read the meeting and sort out what was asked for."
                                              : "Ready. Run this in Claude Code and the agent will watch the recording and do what you showed.")
                 : job.error != nil ? "Processing failed, so there is nothing to hand over. Delete it and record again."
                 : "Available when the package is ready.")
                .font(.system(size: 13)).lineSpacing(3).foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if job.isMeeting {
                PromptRow(title: "", prompt: AfterRecordingView.prompt(job, latestID: latestID), enabled: job.isReady)
            } else if let mark {
                PromptRow(title: "Selected mark only", prompt: Recording.prompt(id, marks: [mark]), enabled: job.isReady)
                PromptRow(title: "All marks", prompt: Recording.prompt(id, marks: []), enabled: job.isReady)
            } else {
                PromptRow(title: "", prompt: AfterRecordingView.prompt(job, latestID: latestID), enabled: job.isReady)
            }
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(job.isReady ? Palette.green : Palette.line))
    }
}

/// 36 pt secondary button from the canvas; Delete is the outlined red variant.
struct DarkButton: ButtonStyle {
    var destructive = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(destructive ? Palette.redText : Palette.cream)
            .padding(.horizontal, 14).frame(height: 36)
            .background(destructive ? Color.clear : Palette.control, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.controlBorder))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}
