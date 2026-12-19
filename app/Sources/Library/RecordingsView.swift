import AVKit
import SwiftUI

/// Index of the last item whose time is ≤ t (items sorted by time), or nil if none is.
func latestIndex<T>(_ items: [T], atOrBefore t: Double, time: (T) -> Double) -> Int? {
    var lo = 0, hi = items.count
    while lo < hi {
        let mid = (lo + hi) / 2
        if time(items[mid]) <= t { lo = mid + 1 } else { hi = mid }
    }
    return lo == 0 ? nil : lo - 1
}

/// Canvas 5.2. 039: Recordings | Meetings above the list; each list shows only its kind.
struct RecordingsView: View {
    let library: Library
    let agent: AgentMonitor
    @State private var selection: String?

    private var showsMeetings: Bool { library.shownKind == .meeting }

    var body: some View {
        NavigationSplitView {
            // The footer sits below the list, not in a safe-area inset over it (B-022).
            VStack(spacing: 0) {
                Picker("Show", selection: Binding(get: { library.shownKind }, set: { library.shownKind = $0 })) {
                    Text("Recordings").tag(PackageKind.recording)
                    Text("Meetings").tag(PackageKind.meeting)
                }
                .pickerStyle(.segmented).labelsHidden()
                .padding(.horizontal, 12).padding(.vertical, 8)
                if showsMeetings {
                    List(library.meetings, selection: $selection) {
                        MeetingRow(meeting: $0, read: agent.snapshot.lastRead(of: $0.id) != nil).tag($0.id)
                    }
                } else {
                    List(library.recordings, selection: $selection) {
                        RecordingRow(recording: $0, read: agent.snapshot.lastRead(of: $0.id) != nil).tag($0.id)
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    Text(showsMeetings
                         ? "\(library.meetings.count) meetings · \(library.meetings.reduce(0) { $0 + $1.sizeBytes }.formatted(.byteCount(style: .file)))"
                         : "\(library.recordings.count) recordings · \(library.totalBytes.formatted(.byteCount(style: .file)))")
                    Text("Kept until you delete them").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 320)
        } detail: {
            if showsMeetings, let meeting = library.meetings.first(where: { $0.id == selection }) {
                MeetingDetail(meeting: meeting, library: library, agent: agent) { selection = nil }
                    .id(meeting.id)
            } else if !showsMeetings, let recording = library.recordings.first(where: { $0.id == selection }) {
                RecordingDetail(recording: recording, library: library, agent: agent, isLatest: recording.id == library.ready.first?.id) {
                    selection = nil
                }
                .id(recording.id)
            } else if showsMeetings {
                ContentUnavailableView("No meeting selected", systemImage: "waveform",
                                       description: Text("Meetings appear here after you stop one (Meeting in the capture bar)."))
            } else {
                ContentUnavailableView("No recording selected", systemImage: "record.circle",
                                       description: Text("Recordings appear here after you stop one."))
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .toolbar { ToolbarItem(placement: .primaryAction) { AgentPill(state: agent.state) } }
        .onAppear {
            pick(library.selectedID ?? selection)
            NSApp.activate()
        }
        .onChange(of: library.selectedID) { _, id in if let id { pick(id) } }
        .onChange(of: library.shownKind) { pick(library.selectedID) }
    }

    /// Selects `id` if listed, else keeps the selection if listed, else the first row.
    private func pick(_ id: String?) {
        let ids = showsMeetings ? library.meetings.map(\.id) : library.recordings.map(\.id)
        selection = [id, selection].compactMap { $0 }.first(where: ids.contains) ?? ids.first
    }
}

struct RecordingRow: View {
    let recording: Recording
    let read: Bool

    var body: some View {
        let m = recording.manifest
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(m.title).lineLimit(2)
                if read { Spacer(minLength: 0); ReadBadge() }
            }
            HStack(spacing: 8) {
                Text(Self.date(m.createdAt))
                if m.status == .failed {
                    Text("Failed").foregroundStyle(.red)
                } else {
                    Text(formatDuration(m.durationSec)).monospacedDigit().foregroundStyle(LengthLevel(seconds: m.durationSec).listColor)
                }
                Spacer()
                Text(recording.sizeBytes.formatted(.byteCount(style: .file)))
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }

    nonisolated static func date(_ d: Date) -> String {
        let time = d.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(d) { return "Today, \(time)" }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday, \(time)" }
        return d.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}

/// 039: a meeting in the list: title, Read, date, length and what was shared, size.
struct MeetingRow: View {
    let meeting: MeetingEntry
    let read: Bool

    var body: some View {
        let m = meeting.manifest
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(m.title, systemImage: "waveform").lineLimit(2)
                if read { Spacer(minLength: 0); ReadBadge() }
            }
            HStack(spacing: 8) {
                Text(RecordingRow.date(m.createdAt))
                if m.status == .failed {
                    Text("Failed").foregroundStyle(.red)
                } else {
                    Text(formatDuration(m.durationSec)).monospacedDigit()
                    Text(m.capture.mode.title)
                }
                Spacer()
                Text(meeting.sizeBytes.formatted(.byteCount(style: .file)))
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}

extension LengthLevel {
    /// Length colour on a regular window background.
    var listColor: Color {
        switch self { case .ok: .secondary; case .warn: .orange; case .over: .red }
    }
}

/// AppKit's player view. SwiftUI's `VideoPlayer` aborts at launch of this window on macOS 27
/// (type metadata failure inside `_AVKit_SwiftUI`), so it is not used.
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    var controls: AVPlayerViewControlsStyle = .inline

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = controls
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

@Observable @MainActor
final class PlayerModel {
    let player = AVPlayer()
    private(set) var url: URL?
    private(set) var time: Double = 0
    private(set) var isPlaying = false
    @ObservationIgnored private var observer: Any?

    func load(_ url: URL) {
        self.url = url
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        guard observer == nil else { return }
        // Also called when playback starts or stops, which keeps `isPlaying` current.
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = t.seconds
                self.isPlaying = self.player.rate != 0
            }
        }
    }

    /// Same video at a new path (the `.partial` folder renamed): keeps the position and play state.
    func replace(with url: URL) {
        guard url != self.url else { return }
        let t = time, playing = player.rate != 0
        load(url)
        seek(t)
        if playing { player.play() }
    }

    func toggle() {
        if player.rate != 0 {
            player.pause()
        } else {
            // At the end, play from the start again.
            if let d = player.currentItem?.duration.seconds, d.isFinite, time >= d - 0.1 { seek(0) }
            player.play()
        }
        isPlaying = player.rate != 0
    }

    func seek(_ t: Double) {
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        time = t
    }

    func unload() {
        player.pause()
        isPlaying = false
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
    }
}

private struct RecordingDetail: View {
    let recording: Recording
    let library: Library
    let agent: AgentMonitor
    let isLatest: Bool
    let deleted: () -> Void

    @State private var package: RecordingPackage?
    @State private var title = ""
    @State private var player = PlayerModel()
    @State private var showClicks = true
    @State private var showCursor = false
    @State private var confirmDelete = false
    @State private var error: String?

    private var m: Manifest { recording.manifest }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if m.status == .failed {
                    Label("Processing failed, so this recording has no key frames or transcript. Delete it and record again.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
                if let error { Text(error).foregroundStyle(.red) }
                video
                HStack(alignment: .top, spacing: 24) {
                    transcript.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 16) {
                        packageCard
                        handOff
                    }
                    .frame(width: 300)
                }
            }
            .padding(20)
        }
        .task {
            title = m.title
            package = try? RecordingPackage.load(from: recording.url)
            player.load(recording.url.appendingPathComponent("video.mp4"))
        }
        .onDisappear { player.unload() }
        .confirmationDialog("Move “\(m.title)” to the Trash?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) {
                do { try library.trash(recording); deleted() } catch { self.error = error.localizedDescription }
            }
        } message: {
            Text("The video and the package for Claude Code go to the Trash. Empty the Trash to free the space.")
        }
    }

    private var header: some View {
        HStack {
            TextField("Recording name", text: $title)
                .font(.title2.weight(.semibold)).textFieldStyle(.plain)
                .onSubmit {
                    do { try library.rename(recording, to: title) } catch { self.error = error.localizedDescription }
                }
            Spacer()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([recording.url]) }
            Button("Delete", role: .destructive) { confirmDelete = true }
        }
    }

    // MARK: Video, timeline, overlays

    private var video: some View {
        VStack(alignment: .leading, spacing: 8) {
            PlayerView(player: player.player)
                .overlay { overlay }
                .aspectRatio(CGFloat(m.capture.frameSize.width) / CGFloat(max(m.capture.frameSize.height, 1)), contentMode: .fit)
                .frame(maxHeight: 480)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            timeline
            HStack {
                if let frames = package?.frames, !frames.isEmpty {
                    let i = latestIndex(frames, atOrBefore: player.time + 0.05) { $0.t } ?? 0
                    Text("Key frame \(i + 1) of \(frames.count) · \(formatDuration(frames[i].t))")
                }
                Spacer()
                Text("\(formatDuration(player.time)) / \(formatDuration(m.durationSec))").monospacedDigit()
                Toggle("Clicks", isOn: $showClicks)
                Toggle("Cursor", isOn: $showCursor)
            }
            .toggleStyle(.checkbox)
            .font(.callout).foregroundStyle(.secondary)
        }
    }

    /// Click rings near the current time and the recorded cursor, drawn in capture-area points scaled to the video.
    private var overlay: some View {
        GeometryReader { geo in
            let scale = geo.size.width / max(m.capture.rect.width, 1)
            ZStack(alignment: .topLeading) {
                if showClicks, let clicks = package?.clicks {
                    ForEach(Array(clicks.enumerated()), id: \.offset) { _, c in
                        if abs(c.t - player.time) < 0.6 {
                            Circle().strokeBorder(.red, lineWidth: 3).frame(width: 28, height: 28)
                                .position(x: c.x * scale, y: c.y * scale)
                        }
                    }
                }
                if showCursor, let cursor = package?.cursor,
                   let i = latestIndex(cursor, atOrBefore: player.time, time: { $0.t }) {
                    Circle().fill(.blue.opacity(0.7)).frame(width: 12, height: 12)
                        .position(x: cursor[i].x * scale, y: cursor[i].y * scale)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var timeline: some View {
        ClickTimeline(player: player, duration: m.durationSec, clicks: showClicks ? package?.clicks ?? [] : [],
                      accessibilityClicks: package?.clicks.count ?? 0)
    }

    // MARK: Transcript and hand-off

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Transcript").font(.headline)
            if let segments = package?.transcript, !segments.isEmpty {
                TranscriptList(segments: segments, player: player)
            } else {
                Text("No speech was transcribed.").foregroundStyle(.secondary)
            }
        }
    }

    private var packageCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Package for the agent").font(.headline)
            Text("\(m.counts.frames) key frames")
            Text("\(m.counts.clicks) clicks")
            Text("≈ \(TokenEstimator.format(Double(m.tokenEstimate))) tokens to hand over")
            Text("schemaVersion \(m.schemaVersion)").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private var handOff: some View {
        let command = isLatest ? "/recorder:last" : "/recorder:list"
        let state = agent.state
        return VStack(alignment: .leading, spacing: 8) {
            // Design 010/02: connection status in the card header.
            HStack(spacing: 6) {
                Text("Hand off to agent").font(.headline)
                Spacer(minLength: 4)
                AgentDotView(state: state)
                Text(state.title).font(.caption.weight(.semibold))
                    .foregroundStyle(state.color.map { Color(nsColor: $0) } ?? .secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            HStack {
                Text(command).monospaced()
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
            }
            .padding(10)
            .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 8))
            .foregroundStyle(.white)
            Text(isLatest ? "This is your latest recording. For an older one, run /recorder:list and pick it."
                          : "Run /recorder:list in Claude Code and pick “\(m.title)”.")
                .font(.caption).foregroundStyle(.secondary)
            if state == .none {
                HStack(alignment: .firstTextBaseline) {
                    Text("The command works once Claude Code has the Recorder plugin.").foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Link("How to connect", destination: AgentMonitor.connectHelp).fontWeight(.semibold)
                }
                .font(.caption)
            }
            if let read = agent.snapshot.lastRead(of: m.id) {
                Label {
                    Text("Claude read this recording at \(readTime(read.at)) — transcript and \(read.frames) key frames.")
                } icon: {
                    Image(systemName: "checkmark").foregroundStyle(.green).fontWeight(.semibold)
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .disabled(m.status != .ready)
    }
}

/// Progress bar with a marker per click; click a marker or anywhere on the bar to seek.
struct ClickTimeline: View {
    let player: PlayerModel
    let duration: Double
    let clicks: [Click]
    /// Mark times (034), drawn as dots.
    var marks: [Double] = []
    var accessibilityClicks: Int?
    var track: AnyShapeStyle = AnyShapeStyle(.quaternary)
    var fill: Color = .accentColor
    var marker: Color = .red
    var height: CGFloat = 6
    var markerHeight: CGFloat = 16

    var body: some View {
        GeometryReader { geo in
            let duration = max(duration, 0.1)
            ZStack(alignment: .leading) {
                Capsule().fill(track).frame(height: height)
                Capsule().fill(fill).frame(width: geo.size.width * min(1, player.time / duration), height: height)
                ForEach(Array(clicks.enumerated()), id: \.offset) { _, c in
                    Rectangle().fill(marker).frame(width: 2, height: markerHeight)
                        .offset(x: geo.size.width * c.t / duration - 1)
                        .allowsHitTesting(false)
                }
                ForEach(Array(marks.enumerated()), id: \.offset) { _, t in
                    Circle().fill(MarkStyle.accent).frame(width: 8, height: 8)
                        .offset(x: geo.size.width * t / duration - 4)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 20)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                player.seek(min(max(0, v.location.x / geo.size.width), 1) * duration)
            })
            .accessibilityElement()
            .accessibilityLabel("Timeline, \(accessibilityClicks ?? clicks.count) click markers" + (marks.isEmpty ? "" : ", \(marks.count) marks"))
            .accessibilityValue(formatDuration(player.time))
        }
        .frame(height: 20)
    }
}

/// Transcript segments with their start time; click one to seek. The current one is highlighted.
struct TranscriptList: View {
    let segments: [TranscriptSegment]
    let player: PlayerModel
    var timeColor: Color = .secondary
    var highlight: Color = .accentColor
    /// A meeting's speaker names (044: renamed speakers).
    var name: (String) -> String = Speaker.name

    var body: some View {
        ForEach(Array(segments.enumerated()), id: \.offset) { _, s in
            let current = player.time >= s.start && player.time < s.end
            Button { player.seek(s.start) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(formatDuration(s.start)).monospacedDigit().foregroundStyle(timeColor)
                    // 039: a meeting's speaker before the text.
                    if let speaker = s.speaker {
                        Text(name(speaker)).fontWeight(.semibold).foregroundStyle(Speaker.color(speaker))
                            .lineLimit(1).frame(minWidth: 48, maxWidth: 120, alignment: .leading)
                    }
                    Text(s.text).multilineTextAlignment(.leading)
                }
                .padding(.vertical, 2).padding(.horizontal, 6)
                .background(current ? highlight.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(formatDuration(s.start)), \(s.speaker.map { name($0) + ": " } ?? "")\(s.text)")
            .accessibilityHint("Plays the recording from here")
        }
    }
}

/// A meeting's speakers (039): Me and Others in two colours that also differ in lightness, on light and dark backgrounds.
/// 044: the other voices s1, s2, … in orange, teal, purple, pink, green, yellow, each its own lightness too,
/// at least 4.5:1 on both windows' backgrounds; a seventh voice starts the list again.
enum Speaker {
    /// "me" → "Me", "others" → "Others"; any other name as written.
    static func name(_ speaker: String) -> String {
        switch speaker {
        case "me": "Me"
        case "others": "Others"
        default: speaker
        }
    }

    static func color(_ speaker: String) -> Color {
        if speaker == "me" { return me }
        guard speaker.first == "s", let n = Int(speaker.dropFirst()), n > 0 else { return others }
        return voices[(n - 1) % voices.count]
    }

    /// (dark, light) per voice, s1 first.
    static let voiceHexes: [(dark: UInt32, light: UInt32)] = [
        (0xE8852F, 0x974D0C), (0x17D3BA, 0x085F53), (0xAC71EF, 0x38096F),
        (0xF28DC3, 0x6D093F), (0xA0F184, 0x267A0A), (0xFFEE81, 0x5A4907),
    ]
    static let voices = voiceHexes.map { hex in
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: hex.dark) : NSColor(hex: hex.light) })
    }

    /// Light blue on dark, dark blue on light: the lighter (dark) or darker (light) of the two.
    static let me = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(red: 0xA9 / 255, green: 0xD1 / 255, blue: 1, alpha: 1)
        : NSColor(red: 0x12 / 255, green: 0x3F / 255, blue: 0x85 / 255, alpha: 1) })
    static let others = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(red: 0xE0 / 255, green: 0x8A / 255, blue: 0x3C / 255, alpha: 1)
        : NSColor(red: 0xA8 / 255, green: 0x5A / 255, blue: 0x12 / 255, alpha: 1) })
}

/// 039: a meeting in the Recordings window: player (or Audio only's bar), key frames, the transcript with speakers,
/// and the `/recorder:meeting <id>` hand-off.
private struct MeetingDetail: View {
    let meeting: MeetingEntry
    let library: Library
    let agent: AgentMonitor
    let deleted: () -> Void

    @State private var transcript: [TranscriptSegment] = []
    @State private var frames: [KeyFrame] = []
    @State private var player = PlayerModel()
    @State private var confirmDelete = false
    @State private var error: String?

    private var m: MeetingManifest { meeting.manifest }
    private var audioOnly: Bool { m.capture.mode == .audioOnly }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(m.title).font(.title2.weight(.semibold)).lineLimit(2)
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([meeting.url]) }
                    Button("Delete", role: .destructive) { confirmDelete = true }
                }
                Text(m.menuMeta).foregroundStyle(.secondary)
                if m.status == .failed {
                    Label("Processing failed, so this meeting has no key frames or transcript. Delete it and record again.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
                if let error { Text(error).foregroundStyle(.red) }
                media
                if m.speakers != nil {
                    SpeakersCard(manifest: m, transcript: transcript, rename: { id, name in
                        do { try library.renameSpeaker(id, to: name, in: meeting.url) } catch { self.error = error.localizedDescription }
                    }, dark: false)
                    .frame(maxWidth: 420, alignment: .leading)
                }
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Transcript").font(.headline)
                        if transcript.isEmpty {
                            Text("No speech was transcribed.").foregroundStyle(.secondary)
                        } else {
                            TranscriptList(segments: transcript, player: player, name: m.speakerName)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    handOff.frame(width: 300)
                }
            }
            .padding(20)
        }
        .task {
            transcript = (try? JSONDecoder().decode([TranscriptSegment].self,
                                                    from: Data(contentsOf: meeting.url.appendingPathComponent("transcript.json")))) ?? []
            frames = (try? JSONDecoder().decode([KeyFrame].self,
                                                from: Data(contentsOf: meeting.url.appendingPathComponent("frames.json")))) ?? []
            player.load(meeting.url.appendingPathComponent(audioOnly ? "audio.m4a" : "video.mp4"))
        }
        .onDisappear { player.unload() }
        .confirmationDialog("Move “\(m.title)” to the Trash?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) {
                do { try library.trash(at: meeting.url); deleted() } catch { self.error = error.localizedDescription }
            }
        } message: {
            Text("The meeting and its package for Claude Code go to the Trash. Empty the Trash to free the space.")
        }
    }

    @ViewBuilder private var media: some View {
        if audioOnly {
            PlayerControls(player: player, duration: m.durationSec, clicks: [])
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(Palette.well, in: RoundedRectangle(cornerRadius: 8))
                .environment(\.colorScheme, .dark)
            Text(AfterRecordingView.audioOnlyFrames).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                PlayerView(player: player.player)
                    .aspectRatio(CGFloat(m.capture.frameSize?.width ?? 16) / CGFloat(max(m.capture.frameSize?.height ?? 10, 1)), contentMode: .fit)
                    .frame(maxHeight: 480)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                ClickTimeline(player: player, duration: m.durationSec, clicks: [])
                HStack {
                    if !frames.isEmpty {
                        let i = latestIndex(frames, atOrBefore: player.time + 0.05) { $0.t } ?? 0
                        Text("Key frame \(i + 1) of \(frames.count) · \(formatDuration(frames[i].t))")
                    }
                    Spacer()
                    Text("\(formatDuration(player.time)) / \(formatDuration(m.durationSec))").monospacedDigit()
                }
                .font(.callout).foregroundStyle(.secondary)
                if !frames.isEmpty {
                    FrameStrip(frames: frames, folder: meeting.url, player: player, textColor: .secondary)
                }
            }
        }
    }

    private var handOff: some View {
        let state = agent.state
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Hand off to agent").font(.headline)
                Spacer(minLength: 4)
                AgentDotView(state: state)
                Text(state.title).font(.caption.weight(.semibold))
                    .foregroundStyle(state.color.map { Color(nsColor: $0) } ?? .secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            HStack {
                Text(meeting.prompt).monospaced().textSelection(.enabled)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(meeting.prompt, forType: .string)
                }
            }
            .padding(10)
            .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 8))
            .foregroundStyle(.white)
            Text("Run this in Claude Code: the agent reads the meeting and sorts out what was asked for.")
                .font(.caption).foregroundStyle(.secondary)
            if let read = agent.snapshot.lastRead(of: m.id) {
                Label {
                    Text("Claude read this meeting at \(readTime(read.at)).")
                } icon: {
                    Image(systemName: "checkmark").foregroundStyle(.green).fontWeight(.semibold)
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .disabled(m.status != .ready)
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
