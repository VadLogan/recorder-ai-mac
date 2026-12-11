import AppKit
import ApplicationServices
import os
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

private let log = Logger(subsystem: "io.github.vadlogan.recorder", category: "guide")

/// One guide (spec 015): marks on a target, one still each, no video. `save` writes a guide package (contract, 014).
/// The target can change between marks, so every mark keeps the target it was made on.
@Observable @MainActor
final class GuideSession {
    typealias Snap = @MainActor (CaptureTarget) async throws -> CGImage
    typealias Probe = @MainActor (_ global: CGPoint) -> Guide.Mark.Element?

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
        var typed: String?
        let still: Task<CGImage, Error>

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

        /// "Mark 2, drawing" (spec 015 accessibility).
        func accessibilityLabel(_ n: Int) -> String {
            "Mark \(n), \(kind == .click ? "point" : kind.rawValue)"
        }

        var tokens: Double { TokenEstimator.frameTokens(target.rect.size) + Double(typed?.count ?? 0) / 4 }
    }

    let start = Date()
    private(set) var marks: [Mark] = []
    @ObservationIgnored private let snap: Snap
    @ObservationIgnored private let probe: Probe

    init(snap: @escaping Snap = Stills.capture, probe: @escaping Probe = ElementProbe.element) {
        self.snap = snap
        self.probe = probe
    }

    /// Spec 015: each still's width × height ÷ 750 plus text ÷ 4 (as in 006). Goes down on undo.
    var tokens: Double { marks.reduce(0) { $0 + $1.tokens } }

    func number(of id: UUID) -> Int? { marks.firstIndex { $0.id == id }.map { $0 + 1 } }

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

    /// A label starts with empty text; `setText` fills it when ↵ places it, `remove` drops it on Esc.
    @discardableResult
    func addLabel(_ p: CGPoint, target: CaptureTarget) -> Mark {
        var mark = make(.label, target)
        mark.point = Self.targetPoint(p, in: target)
        mark.typed = ""
        return append(mark)
    }

    func setText(_ text: String, of id: UUID) {
        guard let i = marks.firstIndex(where: { $0.id == id }) else { return }
        marks[i].typed = text
    }

    func remove(_ id: UUID) {
        marks.first { $0.id == id }?.still.cancel()
        marks.removeAll { $0.id == id }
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

    private func append(_ mark: Mark) -> Mark {
        marks.append(mark)
        return mark
    }

    /// Writes the guide into `<root>/.<id>.partial/` and renames it to `<id>` (001 rules). Nil when there are no marks.
    func save(root: URL) async throws -> URL? {
        guard let last = marks.last else { return nil }
        let id = ULID.make(date: start)
        let fm = FileManager.default
        let dir = root.appendingPathComponent(".\(id).partial", isDirectory: true)
        let final = root.appendingPathComponent(id, isDirectory: true)
        do {
            try fm.createDirectory(at: dir.appendingPathComponent("stills"), withIntermediateDirectories: true)
            var out: [Guide.Mark] = []
            for (i, m) in marks.enumerated() {
                let n = i + 1
                try Self.writeJPEG(try await m.still.value, to: dir.appendingPathComponent("stills/\(n).jpg"))
                var mark = Guide.Mark(n: n, type: m.kind, at: m.at, element: m.element, still: "stills/\(n).jpg", said: "", typed: m.typed)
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
            try PackageWriter.writeJSON(guide, dir, "guide")
            // First mark with words (in 015 only labels have any; 016 adds speech).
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
