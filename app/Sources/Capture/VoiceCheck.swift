import Foundation

enum VoiceProblem: Hashable, Sendable {
    case noInput, tooQuiet, clipping
}

/// Spec 011 "Voice check": watches the microphone level per buffer. Pure, so it is tested without audio.
/// Nothing from here goes into the package.
struct VoiceCheck: Sendable {
    // Tune these after real use.
    static let silenceDb: Float = -80    // below: no input
    static let soundDb: Float = -60      // above: something audible
    static let voiceDb: Float = -35      // a voice close to the mic reaches this
    static let clipDb: Float = -0.5      // peak at or above: a clipped sample
    static let noInputAfter = 5.0
    static let quietWindow = 5.0
    static let clipWindow = 2.0
    static let clipCount = 3
    static let recovery = 3.0
    static let grace = 3.0

    /// RMS and peak in dBFS of one buffer of Float32 samples; digital silence floors at -120. Nil when empty.
    static func measure(_ samples: UnsafeBufferPointer<Float>) -> (rms: Float, peak: Float)? {
        guard !samples.isEmpty else { return nil }
        var sum: Float = 0
        var peak: Float = 0
        for s in samples {
            sum += s * s
            peak = max(peak, abs(s))
        }
        return (20 * log10(max(sqrt(sum / Float(samples.count)), 1e-6)), 20 * log10(max(peak, 1e-6)))
    }

    private var buffers: [(time: Double, rms: Float, peak: Float)] = []
    private var firstTime: Double?
    private var silentSince: Double?
    /// When each problem's rule last held.
    private var lastSeen: [VoiceProblem: Double] = [:]

    /// `time` is seconds since the recording started. Returns the problems active now.
    mutating func add(time: Double, rmsDb: Float, peakDb: Float) -> Set<VoiceProblem> {
        firstTime = firstTime ?? time
        buffers.append((time, rmsDb, peakDb))
        // ponytail: linear scan over ~5 s of buffers (a few hundred) per buffer; running counters if it ever shows up in a profile.
        buffers.removeFirst(buffers.prefix { $0.time <= time - Self.quietWindow }.count)
        silentSince = rmsDb < Self.silenceDb ? silentSince ?? time : nil

        guard time >= Self.grace else { return [] }
        if let since = silentSince, time - since >= Self.noInputAfter { lastSeen[.noInput] = time }
        // Too quiet needs a full window, so a quiet first syllable doesn't trigger it.
        if let firstTime, time - firstTime >= Self.quietWindow,
           buffers.contains(where: { $0.rms > Self.soundDb }), !buffers.contains(where: { $0.rms >= Self.voiceDb }) {
            lastSeen[.tooQuiet] = time
        }
        if buffers.count(where: { $0.time > time - Self.clipWindow && $0.peak >= Self.clipDb }) >= Self.clipCount {
            lastSeen[.clipping] = time
        }
        return Set(lastSeen.filter { time - $0.value < Self.recovery }.keys)
    }
}

/// Spec 011 "States": length (005) and voice combined; red › yellow › green.
struct RecordingStatus: Equatable, Sendable {
    enum Color: Int, Comparable, Sendable {
        case green, yellow, red
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    enum Reason: Equatable, Sendable {
        case length(LengthLevel)
        case voice(VoiceProblem)

        var color: Color {
            switch self {
            case .length(.over), .voice(.noInput): .red
            case .length(.warn), .voice(.tooQuiet), .voice(.clipping): .yellow
            case .length(.ok): .green
            }
        }

        /// Menu and tooltip.
        var text: String {
            switch self {
            case .length(let level): level.warning ?? "Recording"
            case .voice(.noInput): "No sound from the microphone — check the input in System Settings"
            case .voice(.tooQuiet): "I can't hear you well — move closer to the mic"
            case .voice(.clipping): "Too loud — move back from the mic"
            }
        }

        /// The HUD's second line.
        var short: String {
            switch self {
            case .length(.ok): "Recording"
            case .length(.warn): "Over 5 min"
            case .length(.over): "Over 10 min"
            case .voice(.noInput): "No mic input"
            case .voice(.tooQuiet): "Can't hear you"
            case .voice(.clipping): "Too loud"
            }
        }

        var spoken: String {
            switch self {
            case .length(.ok): "recording"
            case .length(.warn): "over 5 minutes"
            case .length(.over): "over 10 minutes"
            case .voice(.noInput): "no sound from the microphone"
            case .voice(.tooQuiet): "can't hear you well"
            case .voice(.clipping): "too loud"
            }
        }
    }

    /// Every active problem, highest first; within a colour, voice first (it's the one the user can fix now).
    let reasons: [Reason]

    init(length: LengthLevel, voice: Set<VoiceProblem>) {
        let all = [VoiceProblem.noInput, .tooQuiet, .clipping].filter(voice.contains).map(Reason.voice)
            + (length == .ok ? [] : [.length(length)])
        reasons = [Color.red, .yellow].flatMap { c in all.filter { $0.color == c } }
    }

    var color: Color { reasons.first?.color ?? .green }
    var short: String { reasons.first?.short ?? "Recording" }
    /// Every reason's full text, for the tooltip.
    var help: String { reasons.isEmpty ? "Recording" : reasons.map(\.text).joined(separator: "\n") }
    /// The bot squints while any voice problem is active; length alone keeps its eyes open.
    var poorVoice: Bool { reasons.contains { if case .voice = $0 { true } else { false } } }
    var accessibilityLabel: String { (["Recording"] + reasons.map(\.spoken)).joined(separator: ", ") }
}
