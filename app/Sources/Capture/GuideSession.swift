import AppKit
import ApplicationServices
import os
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

private let log = Logger(subsystem: "io.github.vadlogan.recorder", category: "guide")

/// One guide (spec 015): marks on a target, one still each, no video. `save` writes a guide package (contract, 014).
/// The target can change between marks, so every mark keeps the target it was made on.
/// Spec 016: only the latest mark listens; its audio is transcribed into `said` once it is finished.
/// Spec 025: the latest mark has an input (typed words, mic); a finished mark with no words has no note and is left out.
@Observable @MainActor
final class GuideSession {
    typealias Snap = @MainActor (CaptureTarget) async throws -> CGImage
    typealias Probe = @MainActor (_ global: CGPoint) -> Guide.Mark.Element?
    /// One take's audio file → its words.
    typealias Transcribe = @Sendable (URL) async throws -> String

    struct Mark: Identifiable {
        let id = UUID()
        let kind: Guide.Mark.Kind
        /// Seconds from the guide's start.
        let at: Double
        /// The target when the mark was made; `point` and `strokes` are points from its top-left.
        let target: CaptureTarget
        let app: String?
        var point: CGPoint?
        var strokes: [[CGPoint]] = []
        var element: Guide.Mark.Element?
        /// Words typed into the mark's input; they win over `said`.
        var typed: String?
        /// The words said, once transcribed. Nil while the mark listens or waits for its transcript.
        var said: String?
        /// How many times the mark has listened (Add a note, Speak make it listen again).
        var takes = 0
        let still: Task<CGImage, Error>

        /// Contract `fix`: `typed`, else `said`, trimmed.
        var fix: String {
            [typed, said].lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
        }

        var hasNote: Bool { !fix.isEmpty }

        /// Box around the strokes, in target points.
        var bounds: CGRect? {
            let all = strokes.joined()
            guard let x0 = all.map(\.x).min(), let y0 = all.map(\.y).min(),
                  let x1 = all.map(\.x).max(), let y1 = all.map(\.y).max() else { return nil }
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }

        /// Where to draw the pin, display-local.
        var displayPoint: CGPoint {
            let p = point ?? bounds.map { CGPoint(x: $0.maxX, y: $0.minY) } ?? .zero
            return CGPoint(x: p.x + target.rect.minX, y: p.y + target.rect.minY)
        }

        /// The mark as drawn on its still (025).
        func stillMark(_ n: Int) -> StillMark {
            StillMark(n: n, kind: kind, point: point, strokes: strokes, size: target.rect.size)
        }

        /// "Mark 2, drawing" (spec 015 accessibility).
        func accessibilityLabel(_ n: Int) -> String {
            "Mark \(n), \(kind == .click ? "point" : kind.rawValue)"
        }

        var tokens: Double {
            TokenEstimator.frameTokens(target.rect.size) + Double([typed, said].compactMap { $0 }.joined().count) / 4
        }
    }

    let start = Date()
    private(set) var marks: [Mark] = []
    /// The mark the microphone listens to; nil = not listening (no mark yet, or after Stop).
    private(set) var listening: UUID?
    /// The mark whose input is open (025): the latest one until it is finished. Listening only while it is open.
    private(set) var input: UUID?
    /// The mark Stop just finished, for the next-still notification. Cleared by the next mark.
    private(set) var notice: UUID?
    /// 011's voice check on the listening mark's take.
    private(set) var voice: Set<VoiceProblem> = []
    @ObservationIgnored private let snap: Snap
    @ObservationIgnored private let probe: Probe
    @ObservationIgnored private let mic: GuideMic
    @ObservationIgnored private let transcribe: Transcribe
    /// The listening take's audio file; nil when the mic couldn't start.
    @ObservationIgnored private var take: URL?
    @ObservationIgnored private var ticker: Timer?
    /// The last transcription in line; they run one at a time, in order.
    @ObservationIgnored private var queue: Task<Void, Never>?

    init(snap: @escaping Snap = Stills.capture, probe: @escaping Probe = ElementProbe.element,
         mic: GuideMic = MicRecorder(), transcribe: @escaping Transcribe = { _ in "" }) {
        self.snap = snap
        self.probe = probe
        self.mic = mic
        self.transcribe = transcribe
    }

    /// Spec 015: each still's width × height ÷ 750 plus text ÷ 4 (as in 006). Goes down on undo.
    var tokens: Double { marks.reduce(0) { $0 + $1.tokens } }

    func number(of id: UUID) -> Int? { marks.firstIndex { $0.id == id }.map { $0 + 1 } }

    /// The marks to show while `target` is the current one: only those made on it (B-028).
    func marks(on target: CaptureTarget?) -> [Mark] {
        guard let target else { return [] }
        return marks.filter { $0.target.isSame(as: target) }
    }

    /// Not open, no words, and nothing left to transcribe (025): Claude would skip it. A mark that never listened, such as
    /// a Draw never opened (B-031), has nothing to wait for.
    func noNote(_ mark: Mark) -> Bool { input != mark.id && !mark.hasNote && (mark.said != nil || mark.takes == 0) }

    /// After Done's transcripts: marks without a note are left out of the guide.
    func dropNoNotes() { marks.removeAll { !$0.hasNote } }

    /// Display-local point → points from the target's top-left, kept inside the target.
    nonisolated static func targetPoint(_ p: CGPoint, in target: CaptureTarget) -> CGPoint {
        let r = target.rect
        return CGPoint(x: round1(min(max(p.x, r.minX), r.maxX) - r.minX), y: round1(min(max(p.y, r.minY), r.maxY) - r.minY))
    }

    nonisolated private static func round1(_ v: CGFloat) -> CGFloat { (v * 10).rounded() / 10 }

    @discardableResult
    func addPoint(_ p: CGPoint, target: CaptureTarget) -> Mark {
        var mark = make(.click, target)
        mark.point = Self.targetPoint(p, in: target)
        let origin = CGDisplayBounds(target.displayID).origin
        mark.element = probe(CGPoint(x: p.x + origin.x, y: p.y + origin.y))
        return append(mark)
    }

    /// `stroke` is display-local points in the order drawn. Nil for an empty stroke.
    @discardableResult
    func addDrawing(_ stroke: [CGPoint], target: CaptureTarget) -> Mark? {
        guard !stroke.isEmpty else { return nil }
        var mark = make(.drawing, target)
        mark.strokes = [stroke.map { Self.targetPoint($0, in: target) }]
        return append(mark)
    }

    /// Typing into the mark's input. Listening goes on; typed words win over speech.
    func type(_ text: String, of id: UUID) {
        guard let i = marks.firstIndex(where: { $0.id == id }) else { return }
        marks[i].typed = text
    }

    /// Delete (the card), ⌘Z. Listening stops and the input closes if it was this mark.
    func remove(_ id: UUID) {
        if listening == id { endTake(transcribe: false) }
        if input == id { input = nil }
        if notice == id { notice = nil }
        marks.first { $0.id == id }?.still.cancel()
        marks.removeAll { $0.id == id }
    }

    // MARK: Listening (spec 016)

    /// The mark's input opens with the mic off (B-031): a Point placed, a Draw pin clicked, Add a note or Edit. The mark
    /// open before is finished.
    func open(_ id: UUID) {
        guard marks.contains(where: { $0.id == id }) else { return }
        endTake(transcribe: true)
        notice = nil
        input = id
    }

    /// Speak: the mark's input opens if it isn't, and the mark listens. The mic (and its permission) starts only here.
    func listen(to id: UUID) {
        guard let i = marks.firstIndex(where: { $0.id == id }) else { return }
        if input != id || listening != nil { open(id) }
        let url = FileManager.default.temporaryDirectory.appending(path: "guide-\(UUID().uuidString).caf")
        do {
            try mic.start(url)
            take = url
        } catch {
            // The input stays open, not listening: its mic offers Speak to try again.
            log.error("Microphone didn't start: \(error.localizedDescription, privacy: .public)")
            return
        }
        marks[i].takes += 1
        listening = id
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let voice = self.mic.voice
                if voice != self.voice { self.voice = voice }
            }
        }
    }

    /// Stop listening on the mic: the mic goes off, the input stays open for typing.
    func stopListening() { endTake(transcribe: true) }

    /// ↵ or Esc in the input: the mark is finished, its input closes, nothing listens.
    func stop() {
        guard let id = input ?? listening else { return }
        endTake(transcribe: true)
        input = nil
        notice = id
    }

    func clearNotice(_ id: UUID) { if notice == id { notice = nil } }

    /// Back to Video, or the guide cancelled: the mic goes off and nothing more is transcribed.
    func discard() {
        endTake(transcribe: false)
        input = nil
        queue?.cancel()
    }

    private func endTake(transcribe: Bool) {
        guard let id = listening else { return }
        mic.stop()
        ticker?.invalidate()
        ticker = nil
        listening = nil
        voice = []
        guard let url = take else { return }
        take = nil
        guard transcribe, marks.contains(where: { $0.id == id }) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let previous = queue, run = self.transcribe
        queue = Task {
            await previous?.value
            var text = ""
            if !Task.isCancelled {
                do { text = Self.words(try await run(url)) } catch {
                    log.error("Transcription of a mark failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            try? FileManager.default.removeItem(at: url)
            self.setSaid(text, of: id)
        }
    }

    /// The transcript trimmed, or "" when Whisper heard only silence or noise (B-029): [BLANK_AUDIO], (music), *sighs*,
    /// punctuation, or a phrase it makes up in silence. Whisper's own no-speech skip (on by default) misses these.
    static func words(_ transcript: String) -> String {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let spoken = text.replacing(/\[[^\]]*\]|\([^)]*\)|\*[^*]*\*/, with: " ")
            .lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " }
        let said = String(spoken).split(separator: " ").joined(separator: " ")
        return said.isEmpty || silencePhrases.contains(said) ? "" : text
    }

    // ponytail: fixed list of Whisper's silence hallucinations (English), whole transcript only; extend as new ones show up.
    private static let silencePhrases: Set = ["you", "thank you", "thank you very much", "thanks", "thanks for watching",
                                              "thank you for watching", "bye", "uh", "um", "hmm", "mm"]

    /// Said again (Add a note, Speak) and heard: the new words replace the old ones. Silence keeps the old ones.
    private func setSaid(_ text: String, of id: UUID) {
        guard let i = marks.firstIndex(where: { $0.id == id }) else { return }
        if !text.isEmpty || marks[i].said == nil { marks[i].said = text }
    }

    /// Done waits for this: the open mark is finished, then every finished mark's words.
    func transcripts() async {
        if input != nil || listening != nil { stop() }
        notice = nil
        await queue?.value
    }

    /// ⌘Z: the last mark goes; later marks are numbered on from the ones left.
    func undo() {
        if let last = marks.last { remove(last.id) }
    }

    private func make(_ kind: Guide.Mark.Kind, _ target: CaptureTarget) -> Mark {
        // The still is taken now, while the screen shows what the mark points at. Overlays are excluded by the filter.
        let snap = snap
        return Mark(kind: kind, at: (Date().timeIntervalSince(start) * 10).rounded() / 10, target: target,
                    app: target.appName ?? target.windowIDs.first.flatMap(ElementProbe.appName), still: Task { try await snap(target) })
    }

    /// A Point opens its input; a Draw opens none until its pin is clicked (B-031). Either finishes the mark open before.
    private func append(_ mark: Mark) -> Mark {
        marks.append(mark)
        if mark.kind == .click {
            open(mark.id)
        } else {
            endTake(transcribe: true)
            input = nil
            notice = nil
        }
        return marks[marks.count - 1]
    }

    /// The Ready window's steps (spec 017), in the order `save` runs them.
    enum Step: Int { case stills, transcript, matching, package }

    /// Writes the guide into `<root>/.<id>.partial/` and renames it to `<id>` (001 rules). Marks without a note are left
    /// out (025); nil when none is left. `progress` gets each step as it starts.
    func save(root: URL, progress: (Step) -> Void = { _ in }) async throws -> URL? {
        guard !marks.isEmpty else { await transcripts(); return nil }
        let id = ULID.make(date: start)
        let fm = FileManager.default
        let dir = root.appendingPathComponent(".\(id).partial", isDirectory: true)
        let final = root.appendingPathComponent(id, isDirectory: true)
        do {
            progress(.stills)
            var stills: [UUID: CGImage] = [:]
            for m in marks { stills[m.id] = try await m.still.value }
            progress(.transcript)
            await transcripts()
            progress(.matching)
            let kept = marks.filter(\.hasNote)
            guard let last = kept.last else { return nil }
            try fm.createDirectory(at: dir.appendingPathComponent("stills"), withIntermediateDirectories: true)
            var out: [Guide.Mark] = []
            for (i, m) in kept.enumerated() {
                let n = i + 1
                if let still = stills[m.id] { try Self.writeJPEG(still, to: dir.appendingPathComponent("stills/\(n).jpg")) }
                let typed = m.typed?.trimmingCharacters(in: .whitespacesAndNewlines)
                var mark = Guide.Mark(n: n, type: m.kind, at: m.at, element: m.element, still: "stills/\(n).jpg", said: m.said ?? "",
                                      typed: typed?.isEmpty == false ? typed : nil, fix: m.fix)
                mark.point = m.point.map { Guide.Point(x: $0.x, y: $0.y) }
                if let b = m.bounds {
                    mark.bounds = .init(x: b.minX, y: b.minY, width: b.width, height: b.height)
                    mark.path = "strokes/\(n).json"
                    try fm.createDirectory(at: dir.appendingPathComponent("strokes"), withIntermediateDirectories: true)
                    try PackageWriter.writeJSON(m.strokes.map { $0.map { Guide.Point(x: $0.x, y: $0.y) } }, dir, "strokes/\(n)")
                }
                out.append(mark)
            }
            // ponytail: one target per guide in the contract; the last mark's. Earlier marks on another target keep their own stills.
            let t = last.target
            let still = TokenEstimator.frameSize(for: t.rect.size)
            let guide = Guide(target: .init(mode: t.mode, app: t.mode == .window ? (last.app ?? "Window") : nil,
                                            size: .init(width: t.rect.width, height: t.rect.height),
                                            stillSize: .init(width: Int(still.width), height: Int(still.height))),
                              marks: out)
            progress(.package)
            try PackageWriter.writeJSON(guide, dir, "guide")
            // First mark with words.
            let words = out.lazy.map(\.desiredFix).first { !$0.isEmpty } ?? ""
            let title = PackageWriter.title(words, fallback: "Guide, \(start.formatted(date: .abbreviated, time: .shortened))")
            let manifest = GuideManifest(schemaVersion: Manifest.currentSchemaVersion, kind: .guide, id: id, title: title,
                                         createdAt: start, status: .ready)
            try PackageWriter.writeJSON(manifest, dir, "manifest")  // last, then the rename
            try fm.moveItem(at: dir, to: final)
            log.info("Saved guide \(id, privacy: .public) with \(out.count) marks")
            return final
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
    }

    nonisolated static func writeJPEG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CaptureError.notFound("still file")
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CaptureError.notFound("still file") }
    }
}

/// One still of the whole target, `TokenEstimator.frameSize` px, without the app's own windows.
enum Stills {
    @MainActor static func capture(_ target: CaptureTarget) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let config = RecordingSession.configuration(for: target)
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: RecordingSession.filter(for: target, content: content),
                                                          configuration: config)
    }
}

/// The accessibility element under a point, asked of the app whose window is there (not the overlay on top).
@MainActor
enum ElementProbe {
    static func element(at global: CGPoint) -> Guide.Mark.Element? {
        guard AXIsProcessTrusted(), let pid = windowOwner(at: global) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        // ponytail: 0.25 s cap so a hung app can't freeze the overlay; move off the main actor if it shows up.
        AXUIElementSetMessagingTimeout(app, 0.25)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(global.x), Float(global.y), &hit) == .success, let hit else { return nil }
        func string(_ attribute: String) -> String? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(hit, attribute as CFString, &value) == .success,
                  let s = value as? String, !s.isEmpty else { return nil }
            return s
        }
        guard let role = string(kAXRoleDescriptionAttribute) ?? string(kAXRoleAttribute) else { return nil }
        let label = string(kAXTitleAttribute) ?? string(kAXDescriptionAttribute) ?? string(kAXValueAttribute).map { String($0.prefix(80)) }
        return .init(role: role, label: label)
    }

    /// Owner of the frontmost normal window (not ours) under a Quartz global point.
    private static func windowOwner(at global: CGPoint) -> pid_t? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict), frame.contains(global) else { continue }
            return pid
        }
        return nil
    }

    static func appName(_ windowID: CGWindowID) -> String? {
        (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]])?.first?[kCGWindowOwnerName as String] as? String
    }
}
