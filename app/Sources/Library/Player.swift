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

/// "Today, 14:07", "Yesterday, 14:07", otherwise "5 Dec, 14:07".
func shortDate(_ d: Date) -> String {
    let time = d.formatted(date: .omitted, time: .shortened)
    if Calendar.current.isDateInToday(d) { return "Today, \(time)" }
    if Calendar.current.isDateInYesterday(d) { return "Yesterday, \(time)" }
    return d.formatted(.dateTime.day().month(.abbreviated).hour().minute())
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

    /// Stops on the picture that shows; `time` is that picture's.
    func pause() {
        guard player.rate != 0 else { return }
        player.pause()
        isPlaying = false
        time = player.currentTime().seconds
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
    /// 047: how some segments, by index, look and are read out instead of their text.
    var lines: [Int: (shown: AttributedString, spoken: String)] = [:]

    var body: some View {
        ForEach(Array(segments.enumerated()), id: \.offset) { n, s in
            let current = player.time >= s.start && player.time < s.end
            Button { player.seek(s.start) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(formatDuration(s.start)).monospacedDigit().foregroundStyle(timeColor)
                    // 039: a meeting's speaker before the text.
                    if let speaker = s.speaker {
                        Text(name(speaker)).fontWeight(.semibold).foregroundStyle(Speaker.color(speaker))
                            .lineLimit(1).frame(minWidth: 48, maxWidth: 120, alignment: .leading)
                    }
                    (lines[n].map { Text($0.shown) } ?? Text(s.text)).multilineTextAlignment(.leading)
                }
                .padding(.vertical, 2).padding(.horizontal, 6)
                .background(current ? highlight.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(formatDuration(s.start)), \(s.speaker.map { name($0) + ": " } ?? "")\(lines[n]?.spoken ?? s.text)")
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

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
