import AppKit
import AVFoundation
import SwiftUI

/// Design 013/01, and 046/01–03: the main window's detail of a recording or meeting, live while it processes and the same
/// once ready (007's title, toggles and package card; the marks and prompts the menu's submenus had).
struct AfterRecordingView: View {
    let job: ProcessingJob
    let player: PlayerModel
    let library: Library
    let agent: AgentMonitor
    let secure: SecureQueue
    let recordNext: () -> Void
    /// Moves the item to the Trash (046: through the main window, which selects the next item and offers Undo).
    let delete: () -> Void
    @State private var isFullScreen: Bool

    init(job: ProcessingJob, player: PlayerModel, library: Library, agent: AgentMonitor, secure: SecureQueue, startsFullScreen: Bool = false,
         recordNext: @escaping () -> Void, delete: @escaping () -> Void) {
        self.job = job
        self.player = player
        self.library = library
        self.agent = agent
        self.secure = secure
        self.recordNext = recordNext
        self.delete = delete
        _isFullScreen = State(initialValue: startsFullScreen)
    }

    @AppStorage(Prefs.afterFramesOpen) private var framesOpen = true
    @AppStorage(Prefs.afterTranscriptOpen) private var transcriptOpen = true
    @State private var confirmDelete = false
    @State private var error: String?
    /// The ready recording's marks (034); nil without marks or until ready.
    @State private var marks: MarksModel?
    @State private var title = ""
    /// 007: click rings near the playhead and the recorded cursor, over the video.
    @State private var showClicks = true
    @State private var showCursor = false
    @State private var cursor: [CursorSample] = []
    /// Nil follows the job: open while processing, collapsed to "Ready for Claude" once ready.
    @State private var stepsOpen: Bool?

    /// 047: this item's Make Secure run.
    private var run: SecureJob? { secure.job(job.folder.lastPathComponent) }
    /// From Make Secure until Finish or Cancel nothing else changes the package, and it can't be handed over.
    private var isLocked: Bool { run?.isLocked == true }
    private var isReviewing: Bool { run?.state == .review }
    @State private var drawing = false
    /// Made when a review begins.
    @State private var reviewTexts: SecureReview.Texts?
    /// The video's pixels, once read.
    @State private var videoSize: CGSize?
    @State private var viewport: CGFloat = 0

    private var duration: Double { job.durationSec }
    private var noun: String { job.isMeeting ? "meeting" : "recording" }

    var body: some View {
        Group {
            if isFullScreen {
                FullScreenVideo(job: job, player: player).environment(\.colorScheme, .dark)
            } else {
                ScrollView {
                    HStack(alignment: .top, spacing: 24) {
                        left.frame(maxWidth: .infinity)
                        right.frame(width: 320)
                    }
                    .padding(24)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
                .background(Palette.window)
            }
        }
        .foregroundStyle(Palette.cream)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) {
            if $0.object is MainWindow { isFullScreen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) {
            if $0.object is MainWindow { isFullScreen = false }
        }
        .onChange(of: job.url) { _, url in
            if url != nil { player.replace(with: job.media) }
        }
        // B-040: the video is playable once the capture is finalized.
        .onChange(of: job.isFinishing) { _, finishing in
            if !finishing { player.replace(with: job.media) }
        }
        .onChange(of: job.isReady, initial: true) { _, ready in
            guard ready, let url = job.url else { return }
            title = job.manifest?.title ?? job.meeting?.title ?? ""
            cursor = (try? JSONDecoder().decode([CursorSample].self, from: Data(contentsOf: url.appendingPathComponent("cursor.json")))) ?? []
            guard marks == nil, let rect = job.manifest?.capture.rect else { return }
            marks = MarksModel(dir: url, size: CGSize(width: rect.width, height: rect.height))
        }
        .onChange(of: run?.state, initial: true) { _, state in
            drawing = false
            reviewTexts = state == .review ? run.map { SecureReview.Texts($0.items, $0.options, job.transcript ?? []) } : nil
        }
        .task(id: job.url) {
            guard job.isReady, !job.isAudioOnly else { return }
            videoSize = try? await AVURLAsset(url: job.media).loadTracks(withMediaType: .video).first?.load(.naturalSize)
        }
        .confirmationDialog("Move this \(noun) to the Trash?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive, action: delete)
        } message: {
            Text("The \(job.isAudioOnly ? "audio" : "video") and the package for Claude Code go to the Trash. Empty the Trash to free the space.")
        }
    }

    // MARK: Left column

    private var left: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if job.isAudioOnly {
                // 039: Audio only plays audio.m4a with a plain bar, no picture and no click ticks.
                PlayerControls(player: player, duration: duration, clicks: [])
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Palette.well, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
            } else {
                VideoBox(player: player, duration: duration, clicks: job.clicks, marks: marks?.marks.map(\.t) ?? [], aspect: job.aspect, isDrawing: drawing) {
                    overlay
                    if isReviewing, let run, let videoSize {
                        SecureOverlay(job: run, player: player, video: videoSize, frames: job.frames ?? [], drawing: $drawing)
                    }
                }
                if job.isReady, !job.isMeeting {
                    HStack(spacing: 16) {
                        Toggle("Click rings", isOn: $showClicks)
                        Toggle("Cursor", isOn: $showCursor).disabled(cursor.isEmpty)
                    }
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13)).foregroundStyle(Palette.secondary)
                }
            }
            keyFrames
            if let marks { MarksSection(model: marks, player: player, isLocked: isLocked) }
            transcript
        }
    }

    /// Design 046/01–03: the heading while processing, the editable title once ready; Show in Finder and Delete on its right.
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            if job.isReady {
                Text(job.isMeeting ? "MEETING" : "TITLE")
                    .font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(Palette.tertiary)
            }
            // The buttons sit right of the title, or wrap under it when the column is too narrow for both.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 10) {
                    titleField.frame(minWidth: 240)
                    actions
                }
                VStack(alignment: .leading, spacing: 10) {
                    titleField
                    actions
                }
            }
            Text(Self.summary(job, marks: marks?.marks.count ?? 0)).font(.system(size: 13)).foregroundStyle(Palette.secondary)
            if job.isReady { PackageChips(job: job) }
            if let error { Text(error).font(.caption).foregroundStyle(Palette.redText) }
        }
    }

    @ViewBuilder private var titleField: some View {
        if job.isReady {
            TextField("Title", text: $title)
                .textFieldStyle(.plain)
                .font(.system(size: 18, weight: .bold))
                .padding(.horizontal, 10).frame(height: 38)
                .background(Palette.field, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.controlBorder))
                .onSubmit(rename)
                .disabled(isLocked).opacity(isLocked ? 0.6 : 1)
                .accessibilityLabel("Title")
        } else {
            Text(Self.heading(job)).font(.system(size: 22, weight: .bold)).fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 046 (02): Record next, a compact red button, then Show in Finder and Delete.
    private var actions: some View {
        HStack(spacing: 8) {
            Button(action: recordNext) {
                HStack(spacing: 8) {
                    Circle().fill(Palette.onRed).frame(width: 10, height: 10)
                    Text(job.isMeeting ? "Record next meeting" : "Record next").font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(Palette.onRed)
                .padding(.horizontal, 12).frame(height: 34)
                .background(Palette.red, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([job.folder]) }
                .buttonStyle(DarkButton())
            Button("Delete") { confirmDelete = true }
                .buttonStyle(DarkButton(destructive: true))
                .disabled(!job.isFinished || isLocked)
        }
        .fixedSize()
    }

    private func rename() {
        guard let url = job.url else { return }
        do { try library.rename(at: url, to: title) } catch { self.error = error.localizedDescription }
    }

    /// 007: click rings near the current time and the recorded cursor, in capture-area points scaled to the video.
    @ViewBuilder private var overlay: some View {
        if let rect = job.manifest?.capture.rect, job.isReady {
            GeometryReader { geo in
                let scale = geo.size.width / max(rect.width, 1)
                ZStack(alignment: .topLeading) {
                    if showClicks {
                        ForEach(Array(job.clicks.enumerated()), id: \.offset) { _, c in
                            if abs(c.t - player.time) < 0.6 {
                                Circle().strokeBorder(Palette.red, lineWidth: 3).frame(width: 28, height: 28)
                                    .position(x: c.x * scale, y: c.y * scale)
                            }
                        }
                    }
                    if showCursor, let i = latestIndex(cursor, atOrBefore: player.time, time: { $0.t }) {
                        Circle().fill(Palette.blue.opacity(0.8)).frame(width: 12, height: 12)
                            .position(x: cursor[i].x * scale, y: cursor[i].y * scale)
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }

    static func heading(_ job: ProcessingJob) -> String { job.isMeeting ? "Meeting finished" : "Recording finished" }

    /// "Today, 14:32 · 2:14 · 38 clicks · 2 marks"; a meeting's meta line (039): "Today, 10:00 · 52:10 · Me + Others (Zoom) · App window".
    static func summary(_ job: ProcessingJob, marks k: Int) -> String {
        if let meeting = job.meeting { return meeting.menuMeta }
        guard let date = job.createdAt else { return "" }
        let start = "\(shortDate(date)) · \(formatDuration(job.durationSec))"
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
                    FrameStrip(frames: frames, folder: job.folder, player: player, secure: run)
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
                                               name: { job.meeting?.speakerName($0) ?? Speaker.name($0) }, lines: chips(segments))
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

    /// 047: segments with a chip for what is hidden, or will be once the review is finished.
    private func chips(_ segments: [TranscriptSegment]) -> [Int: (shown: AttributedString, spoken: String)] {
        var out: [Int: (shown: AttributedString, spoken: String)] = [:]
        if let run, let reviewTexts {
            let visible = Set(run.items.filter { !$0.isTicked }.map(\.id))
            for (n, s) in segments.enumerated() { out[n] = reviewTexts.line(n, s.text, visible: visible) }
        } else if secure.redactions(job.folder)?.isEmpty == false {
            for (n, s) in segments.enumerated() { out[n] = SecureReview.Texts.secured(s.text).map { ($0, s.text) } }
        }
        return out
    }

    /// The hand-off (007's rule): `/recorder:meeting <id>` for a meeting, `/recorder:last` for the latest recording,
    /// `/recorder:list` for an older one.
    static func prompt(_ job: ProcessingJob, latestID: String?) -> String {
        if job.isMeeting, let id = job.id { return MeetingEntry.prompt(id) }
        // A recording still processing is the newest one: it is the latest once ready.
        return !job.isFinished || job.id == latestID ? "/recorder:last" : "/recorder:list"
    }

    static func words(_ transcript: [TranscriptSegment]) -> Int {
        transcript.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
    }

    // MARK: Right column

    /// 046 (02): the hand-off first, then marks; the steps stay on top while processing and move to the bottom, as
    /// the "Ready for Claude" row, once done.
    private var right: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !job.isReady { steps }
            if job.isReady {
                SecureCard(job: job, player: player, queue: secure, texts: reviewTexts,
                           isSmall: videoSize.map { SecureCheck.isSmall($0, job.manifest?.capture.rect ?? job.meeting?.capture.rect) } ?? false,
                           viewport: viewport, drawing: $drawing)
            }
            // A locked recording isn't in the library, but may be the latest again when it is done.
            HandOffCard(job: job, mark: marks?.selectedItem?.n, isPaused: isLocked,
                        latestID: (isLocked ? secure.recordings.first { $0.manifest.status == .ready } : library.ready.first)?.id)
            if job.isReady, let meeting = job.meeting, meeting.speakers != nil {
                SpeakersCard(manifest: meeting, transcript: job.transcript ?? [], rename: { id, name in
                    do { try job.renameSpeaker(id, to: name); library.refresh() } catch { self.error = error.localizedDescription }
                })
                .disabled(isLocked)
            }
            if let marks { MarksCard(model: marks, id: job.id, isLocked: isLocked) }
            if job.isReady { steps }
        }
    }

    @ViewBuilder private var steps: some View {
        let open = stepsOpen ?? !job.isReady
        if job.isReady && !open {
            Button { stepsOpen = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(Palette.ground)
                        .frame(width: 20, height: 20).background(Palette.green, in: Circle())
                    Text("Ready for Claude").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text(Self.readyNote(job, read: job.id.map { agent.snapshot.lastRead(of: $0) != nil } ?? false))
                        .font(.system(size: 12)).foregroundStyle(Palette.tertiary)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.tertiary)
                }
                .padding(.horizontal, 14).frame(height: 44)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ready for Claude, \(Self.readyNote(job, read: false))")
            .accessibilityValue("Collapsed")
        } else {
            StepsCard(job: job, collapse: job.isReady ? { stepsOpen = false } : nil)
        }
    }

    /// "5 of 5 steps", or "Read by the agent" once an agent read it.
    static func readyNote(_ job: ProcessingJob, read: Bool) -> String {
        read ? "Read by the agent" : "\(StepsCard.rows(job).count) of \(StepsCard.rows(job).count) steps"
    }
}

/// 046/02: the marks with a checkbox each (ticks the mark done, 034) and the two prompts the menu's submenu had.
/// 046 (02): the marks with a checkbox each and the two Copy Prompt buttons. The heading (chevron, "Marks", the count)
/// collapses them; the count stays. Starts expanded.
struct MarksCard: View {
    let model: MarksModel
    let id: String?
    /// 047: being secured, so nothing is ticked or handed over.
    var isLocked = false
    @State var open = true

    var body: some View {
        let left = model.marks.map(\.n).filter { !model.isDone($0) }
        VStack(alignment: .leading, spacing: 10) {
            let count = MarkState(done: model.marks.count - left.count, of: model.marks.count).text
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text("Marks").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text(count).font(.system(size: 12)).foregroundStyle(Palette.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Marks, \(count)")
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            if open { marksList(left) }
        }
        .padding(16)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
    }

    @ViewBuilder private func marksList(_ left: [Int]) -> some View {
            ForEach(model.marks, id: \.n) { mark in
                let done = model.isDone(mark.n)
                Toggle(isOn: Binding(get: { done }, set: { _ in model.toggleDone(mark.n) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mark \(mark.n)" + (mark.fix.isEmpty ? "" : " · \(Self.short(mark.fix))")).font(.system(size: 13.5)).foregroundStyle(Palette.cream)
                        Text(model.progress.status(of: mark.n)).font(.system(size: 12))
                            .foregroundStyle(done ? Palette.green : Palette.tertiary)
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(isLocked)
            }
            VStack(spacing: 6) {
                Button("Copy Prompt for What’s Left") { copy(Recording.prompt(id, marks: left)) }
                    .disabled(left.isEmpty)
                Button("Copy Prompt for All Marks") { copy(Recording.prompt(id, marks: [])) }
            }
            .buttonStyle(DarkButton(fill: true))
            .disabled(isLocked)
            .padding(.top, 4)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// A mark's fix on one line, cut to 60 characters.
    static func short(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > 60 ? line.prefix(59) + "…" : line
    }
}

/// 007's package card, as design 046/02's grid: frames, clicks (not for a meeting), ≈ tokens, schema version.
/// 046 (02): the package's frames, clicks (not for meetings), ≈ tokens and schema as chips under the date line.
struct PackageChips: View {
    let job: ProcessingJob

    static func cells(_ job: ProcessingJob) -> [(value: String, label: String)] {
        let counts = job.manifest?.counts ?? job.meeting?.counts
        let tokens = job.manifest?.tokenEstimate ?? job.meeting?.tokenEstimate ?? 0
        let schema = job.manifest?.schemaVersion ?? job.meeting?.schemaVersion ?? 0
        var cells = [("\(counts?.frames ?? 0)", "frames")]
        if !job.isMeeting { cells.append(("\(counts?.clicks ?? 0)", "clicks")) }
        return cells + [("≈\(TokenEstimator.format(Double(tokens)))", "tokens"), ("\(schema)", "schema")]
    }

    var body: some View {
        let cells = Self.cells(job)
        HStack(spacing: 8) {
            ForEach(cells, id: \.label) { cell in
                // "schema 1": the label leads; the counts lead with their number.
                let value = Text(cell.value).fontWeight(.semibold).foregroundColor(Palette.cream)
                let label = Text(cell.label)
                (cell.label == "schema" ? label + Text(" ") + value : value + Text(" ") + label)
                    .font(.system(size: 12)).foregroundStyle(Palette.tertiary)
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Package for the agent: " + cells.map { "\($0.value) \($0.label)" }.joined(separator: ", "))
    }
}

// MARK: Video

/// 16:10 box with the video, a play button while paused, and the control bar.
struct VideoBox<Overlay: View>: View {
    let player: PlayerModel
    let duration: Double
    let clicks: [Click]
    var marks: [Double] = []
    let aspect: CGFloat?
    /// 047: Draw Blur Area is on, so nothing lies over the picture.
    var isDrawing = false
    /// Drawn over the picture, in its frame (046: 007's click rings and cursor).
    @ViewBuilder var overlay: () -> Overlay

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
                .overlay { overlay() }
                .aspectRatio(aspect ?? 16 / 10, contentMode: .fit)
                .padding(.bottom, 48)
            if !player.isPlaying, !isDrawing {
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
                    .background(Palette.controlBar)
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
                Text("\(job.isMeeting ? "Meeting" : "Recording") · \(job.createdAt.map(shortDate) ?? "")")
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
    /// 047: the check that is running or being reviewed; its results show on the frames.
    var secure: SecureJob?

    var body: some View {
        let clickNumbers = Self.clickNumbers(frames)
        let results = secure.map { [.checking, .checkingTexts, .review].contains($0.state) ? $0.results : [:] } ?? [:]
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
                                .overlay(alignment: .topTrailing) { results[f.file].map(FrameResult.init) }
                            Text(showsClickNumber ? label : formatDuration(f.t))
                                .font(.system(size: 11, design: .monospaced)).foregroundStyle(textColor)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Key frame at \(label)" + (results[f.file].map { ", \($0) found" } ?? ""))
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
    /// 046: once ready, the heading folds the card back to its "Ready for Claude" line.
    var collapse: (() -> Void)?

    enum Phase: Equatable { case done, current, pending, failed }
    struct Row: Equatable { var title, detail: String; var state: Phase }

    init(rows: [Row], header: String, failed: Bool) {
        self.rows = rows
        self.header = header
        self.failed = failed
    }

    init(job: ProcessingJob, collapse: (() -> Void)? = nil) {
        self.init(rows: Self.rows(job), header: Self.header(job), failed: job.error != nil)
        self.collapse = collapse
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { collapse?() } label: {
                HStack {
                    if collapse != nil {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).rotationEffect(.degrees(90))
                    }
                    Text("Getting it ready for Claude").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text(header).font(.system(size: 12)).foregroundStyle(failed ? Palette.redText : header == "Ready" ? Palette.green : Palette.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(collapse == nil)
            .accessibilityValue(collapse == nil ? "" : "Expanded")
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
    /// 047: being secured, so Claude can't open it.
    var isPaused = false
    /// The latest ready recording's id.
    var latestID: String?

    /// The recording's id when it isn't the latest.
    private var id: String? { job.id == latestID ? nil : job.id }
    private var isReady: Bool { job.isReady && !isPaused }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(job.isMeeting ? "Triage it in Claude Code" : "Hand it to Claude Code").font(.system(size: 15, weight: .semibold))
            Text(isPaused ? "Paused: Claude can’t open this \(job.isMeeting ? "meeting" : "recording") until you finish or cancel."
                 : job.isReady ? (job.isMeeting ? "The agent splits the meeting into bugs, features and goals, with an owner for each."
                                              : "Ready. Run this in Claude Code and the agent will watch the recording and do what you showed.")
                 : job.error != nil ? "Processing failed, so there is nothing to hand over. Delete it and record again."
                 : "Available when the package is ready.")
                .font(.system(size: 13)).lineSpacing(3).foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if job.isMeeting {
                PromptRow(title: "", prompt: AfterRecordingView.prompt(job, latestID: latestID), enabled: isReady)
            } else if let mark {
                PromptRow(title: "Selected mark only", prompt: Recording.prompt(id, marks: [mark]), enabled: isReady)
                PromptRow(title: "All marks", prompt: Recording.prompt(id, marks: []), enabled: isReady)
            } else {
                PromptRow(title: "", prompt: AfterRecordingView.prompt(job, latestID: latestID), enabled: isReady)
            }
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isReady ? Palette.green : Palette.line))
    }
}

/// 36 pt secondary button from the canvas; Delete is the outlined red variant.
struct DarkButton: ButtonStyle {
    var destructive = false
    /// Full width (046's Marks card).
    var fill = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(destructive ? Palette.redText : Palette.cream)
            .padding(.horizontal, 14).frame(maxWidth: fill ? .infinity : nil).frame(height: 34)
            .background(destructive ? Color.clear : Palette.control, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.controlBorder))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}
