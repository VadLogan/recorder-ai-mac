import Accelerate
@preconcurrency import AVFoundation
import Foundation
import VideoToolbox

/// A finished recording or meeting, as Make Secure needs it.
struct SecurePackage: Sendable {
    let dir: URL
    var recording: Manifest?
    var meeting: MeetingManifest?
    var transcript: [TranscriptSegment]
    var marks: [RecordingMark] = []
    var frames: [KeyFrame] = []

    init(_ dir: URL) throws {
        self.dir = dir
        func json<T: Decodable>(_ name: String) throws -> T {
            try JSONDecoder().decode(T.self, from: Data(contentsOf: dir.appendingPathComponent("\(name).json")))
        }
        transcript = try json("transcript")
        do { recording = try Manifest.load(from: dir) } catch RecordingPackage.LoadError.notA { meeting = try MeetingManifest.load(from: dir) }
        if recording != nil { marks = try RecordingMark.load(from: dir) }
        if hasPicture { frames = try json("frames") }
    }

    /// False for a meeting's Audio only.
    var hasPicture: Bool { meeting?.capture.mode != .audioOnly }
    var media: URL { dir.appendingPathComponent(hasPicture ? "video.mp4" : "audio.m4a") }
    var title: String { recording?.title ?? meeting?.title ?? "" }
    /// The captured area in points.
    var rect: Manifest.Capture.Rect? { recording?.capture.rect ?? meeting?.capture.rect }

    /// Every text the package holds, with the video time it belongs to (nil: the title).
    var texts: [(text: String, t: Double?)] {
        transcript.map { ($0.text, $0.start) }
            + marks.flatMap { m in [m.said, m.typed, m.fix, m.element?.label].compactMap { $0 }.map { ($0, m.t) } }
            + [(title, nil)]
    }
}

/// 047: finds what is sensitive in a finished package. Reads only; nothing found leaves memory.
enum SecureCheck {
    typealias Read = @Sendable (CGImage, SecureOptions) throws -> [ScreenReader.Finding]

    enum Event: Sendable {
        /// `n` of `total` pictures are checked, up to `t` in the video, with `found` items so far. `file` is a key frame or
        /// still whose result is known now: the items in it.
        case picture(n: Int, total: Int, t: Double, found: Int, file: (name: String, count: Int)?)
        case texts
    }

    struct Result: Sendable {
        var findings: SecureFindings
        /// The video has less than 0.8 px per point: small text may be missed.
        var isSmall = false
        /// Pictures counted in "n of m".
        var total = 0
    }

    static let step = 0.5

    /// `read` finds what is sensitive in one picture; the tests let it miss things.
    static func run(_ package: SecurePackage, _ options: SecureOptions, read: Read = ScreenReader.read,
                    progress: @MainActor (Event) -> Void) async throws -> Result {
        var result = package.hasPicture ? try await pictures(package, options, read, progress: progress)
            : Result(findings: SecureFindings(samples: [], pictures: [:], aspect: 1))
        await progress(.texts)
        try Task.checkCancellation()
        for (text, t) in package.texts {
            for match in try SensitiveText.find(in: text, options) {
                result.findings.add(match.type, Secret(value: String(text[match.range])), textAt: t)
            }
        }
        // A value shown or said once may also stand somewhere on its own, where no rule finds it.
        let texts = SecureTexts(result.findings.items(), options)
        for (text, t) in package.texts {
            for hit in texts.hits(in: text) where hit.isPlain { result.findings.add(hit.type, Secret(value: String(text[hit.range])), textAt: t) }
        }
        return result
    }

    /// The video twice a second, and each key frame and still from its own file and from the video at its time.
    private static func pictures(_ package: SecurePackage, _ options: SecureOptions, _ read: Read,
                                 progress: @MainActor (Event) -> Void) async throws -> Result {
        let asset = AVURLAsset(url: package.media)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw SecureError.unreadable("video.mp4") }
        let size = try await track.load(.naturalSize), duration = try await asset.load(.duration).seconds
        guard size.width > 0, size.height > 0, duration > 0 else { throw SecureError.unreadable("video.mp4") }

        var files: [String: SecureFindings.Picture] = [:]
        for f in package.frames { files[f.file] = .init(t: f.t, latest: f.t + 0.05) }
        for m in package.marks { files[m.still] = .init(t: PackageWriter.stillTime(m, duration: duration), latest: m.t + 0.05) }
        let samples = Array(stride(from: 0, to: duration, by: step))
        let units: [(t: Double, file: String?)] = (samples.map { ($0, nil) } + files.map { ($0.value.t, $0.key) })
            .sorted { ($0.0, $0.1 ?? "") < ($1.0, $1.1 ?? "") }
        var findings = SecureFindings(samples: samples, pictures: files, aspect: size.height / size.width)

        let video = try VideoPictures(track, in: asset)
        var screen: SteadyScreen?, places: [SecureFindings.Place] = []
        var n = 0
        for unit in units {
            try Task.checkCancellation()
            let name = "The video at \(formatDuration(unit.t))"
            guard let image = try? video.picture(at: unit.t) else { throw SecureError.unreadable(name) }
            let gray = try GrayPicture(image), changes = screen?.update(gray, t: unit.t)
            let steady = screen ?? SteadyScreen(gray, t: unit.t)
            screen = steady
            if let changes, changes.isEmpty {
                places = findings.repeated(places, t: unit.t)
            } else {
                let found = try reading(name) { try read(image, options) }
                places = findings.add(found, t: unit.t, previous: places, isSame: { changes?.touch($0) == false }, since: steady.since)
            }
            if let file = unit.file {
                let own = try load(package.dir.appendingPathComponent(file), file)
                // The same moment at the key frame's size.
                let same = try GrayPicture(own).changes(from: GrayPicture(KeyFrames.scaled(image, to: .init(width: own.width, height: own.height))), by: 8)
                let found = try reading(file) { try read(own, options) }
                places = findings.add(found, t: unit.t, file: file, previous: places, isSame: { !same.touch($0) }, since: steady.since)
            }
            n += 1
            let result = unit.file.map { (name: $0, count: findings.count(in: $0)) }
            await progress(.picture(n: n, total: units.count, t: unit.t, found: findings.count, file: result))
        }
        return Result(findings: findings, isSmall: isSmall(size, package.rect), total: units.count)
    }

    /// Fewer than 0.8 px per point, as before 047: small text may be missed.
    static func isSmall(_ video: CGSize, _ rect: Manifest.Capture.Rect?) -> Bool { rect.map { video.width < 0.8 * $0.width } ?? false }

    /// Vision's own error doesn't say which picture.
    private static func reading<T>(_ name: String, _ body: () throws -> T) throws -> T {
        do { return try body() } catch let error where error is CancellationError || error is SecureError { throw error } catch { throw SecureError.unreadable(name) }
    }

    /// A whole picture: one that breaks off decodes to grey without an error.
    static func load(_ url: URL, _ name: String) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetStatus(source) == .statusComplete,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete, image.width > 0 else { throw SecureError.unreadable(name) }
        return image
    }
}

/// A video's pictures, read once from its start to its end, as `SecureMedia` reads them too. `AVAssetImageGenerator` seeks for
/// each one, and asked for several it gives up after the video's last frame, where a still screen stays for long.
final class VideoPictures {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private var current: CMSampleBuffer?, next: CMSampleBuffer?
    private var image: CGImage?

    init(_ track: AVAssetTrack, in asset: AVAsset) throws {
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        next = try read()
    }

    private func read() throws -> CMSampleBuffer? {
        while let buffer = output.copyNextSampleBuffer() { if CMSampleBufferGetImageBuffer(buffer) != nil { return buffer } }
        // It ends the same way when the file breaks off.
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        return nil
    }

    /// What the video shows at `t`; before its first picture, that one. Times must not go back.
    func picture(at t: Double) throws -> CGImage {
        while let buffer = next, current == nil || buffer.presentationTimeStamp.seconds <= t + 0.002 {
            (current, image) = (buffer, nil)
            next = try read()
        }
        if let image { return image }
        guard let pixels = current.flatMap(CMSampleBufferGetImageBuffer) else { throw CocoaError(.fileReadCorruptFile) }
        var made: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &made)
        guard let made else { throw CocoaError(.fileReadCorruptFile) }
        image = made
        return made
    }
}

/// A picture in grey, compared in tiles: the 64×40 thumbnail that finds scene changes misses one new line of text.
struct GrayPicture {
    static let tile = 16
    let width, height: Int
    fileprivate var pixels: [UInt8]

    init(_ image: CGImage) throws {
        (width, height) = (image.width, image.height)
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { throw CocoaError(.fileReadCorruptFile) }
        self.pixels = pixels
    }

    struct Changes {
        let columns, rows: Int
        fileprivate(set) var tiles: Set<Int>
        var isEmpty: Bool { tiles.isEmpty }

        /// Something changed in `rect`, 0…1 from the top left.
        func touch(_ rect: CGRect) -> Bool { GrayPicture.tiles(in: rect, columns, rows).contains(where: tiles.contains) }
    }

    fileprivate static func tiles(in rect: CGRect, _ columns: Int, _ rows: Int) -> [Int] {
        func range(_ from: CGFloat, _ to: CGFloat, _ count: Int) -> ClosedRange<Int> {
            let first = min(max(Int(from * CGFloat(count)), 0), count - 1)
            return first...min(max(Int(to * CGFloat(count)), first), count - 1)
        }
        let across = range(rect.minX, rect.maxX, columns)
        return range(rect.minY, rect.maxY, rows).flatMap { y in across.map { y * columns + $0 } }
    }

    /// Tiles whose mean difference is over `limit` of 255. One new letter changes a tile by 10 or more; H.264 noise by 1 or 2.
    func changes(from other: GrayPicture, by limit: Float = 3) -> Changes {
        let columns = (width + Self.tile - 1) / Self.tile, rows = (height + Self.tile - 1) / Self.tile
        guard width == other.width, height == other.height else { return Changes(columns: columns, rows: rows, tiles: Set(0..<columns * rows)) }
        var out = Changes(columns: columns, rows: rows, tiles: [])
        let n = vDSP_Length(width)
        var a = [Float](repeating: 0, count: width), b = a, sum = a
        pixels.withUnsafeBufferPointer { mine in
            other.pixels.withUnsafeBufferPointer { theirs in
                for row in 0..<rows {
                    vDSP_vclr(&sum, 1, n)
                    let lines = row * Self.tile..<min((row + 1) * Self.tile, height)
                    for y in lines {
                        vDSP_vfltu8(mine.baseAddress! + y * width, 1, &a, 1, n)
                        vDSP_vfltu8(theirs.baseAddress! + y * width, 1, &b, 1, n)
                        vDSP_vsub(a, 1, b, 1, &a, 1, n)
                        vDSP_vabs(a, 1, &a, 1, n)
                        vDSP_vadd(sum, 1, a, 1, &sum, 1, n)
                    }
                    sum.withUnsafeBufferPointer { sum in
                        for column in 0..<columns {
                            let from = column * Self.tile, wide = min(Self.tile, width - from)
                            var total: Float = 0
                            vDSP_sve(sum.baseAddress! + from, 1, &total, vDSP_Length(wide))
                            if total / Float(wide * lines.count) > limit { out.tiles.insert(row * columns + column) }
                        }
                    }
                }
            }
        }
        return out
    }
}

/// The screen as its tiles were when each last changed, so slow changes add up, and when that was.
struct SteadyScreen {
    private var picture: GrayPicture
    private let columns, rows: Int
    private var times: [Double]

    init(_ first: GrayPicture, t: Double) {
        picture = first
        columns = (first.width + GrayPicture.tile - 1) / GrayPicture.tile
        rows = (first.height + GrayPicture.tile - 1) / GrayPicture.tile
        times = Array(repeating: t, count: columns * rows)
    }

    /// The tiles that are different now. Only those are taken over.
    mutating func update(_ new: GrayPicture, t: Double) -> GrayPicture.Changes {
        let changes = new.changes(from: picture), side = GrayPicture.tile, width = new.width
        for tile in changes.tiles {
            times[tile] = t
            let x = tile % columns * side, y = tile / columns * side
            for line in y..<min(y + side, new.height) {
                let row = line * width + x..<line * width + min(x + side, width)
                picture.pixels.replaceSubrange(row, with: new.pixels[row])
            }
        }
        return changes
    }

    /// Since when the picture in `rect` has been as it is.
    func since(_ rect: CGRect) -> Double { GrayPicture.tiles(in: rect, columns, rows).map { times[$0] }.max()! }
}

/// 047: the items as they appear in texts: what a rule finds, and the items' own values where they stand alone.
struct SecureTexts {
    struct Hit { var range: Range<String.Index>; var type: SensitiveType; var item: Int?; /** No rule finds it here. */ var isPlain = false }

    private struct Key: Hashable { var type: SensitiveType; var value: String }
    private let options: SecureOptions
    private var ids: [Key: Int] = [:]
    private var types: [Int: SensitiveType] = [:]
    private var plain: [(value: String, type: SensitiveType, item: Int)] = []

    init(_ items: [SecureItem], _ options: SecureOptions) {
        self.options = options
        for item in items {
            types[item.id] = item.type
            for secret in item.values {
                ids[Key(type: item.type, value: SecureFindings.canonical(secret.value, item.type))] = item.id
                // Only what can't be an ordinary word: `SECRET=development` must not blank "development" everywhere.
                if secret.value.count >= 8, secret.value.contains(where: { !$0.isLetter }) { plain.append((secret.value, item.type, item.id)) }
            }
        }
        plain.sort { $0.value.count > $1.value.count }
    }

    /// In text order, never overlapping. `item` nil: found by a rule but not in the list, so nobody chose to leave it visible.
    func hits(in text: String) -> [Hit] {
        // The check has read this text already. Should a pattern be too slow only now, all of the text is hidden.
        let matches = (try? SensitiveText.find(in: text, options)) ?? [SensitiveMatch(type: .custom, range: text.startIndex..<text.endIndex)]
        var hits = matches.map { match in
            // The type may have changed when readings were joined.
            let value = String(text[match.range])
            let item = ([match.type] + SensitiveType.allCases).lazy.compactMap { ids[Key(type: $0, value: SecureFindings.canonical(value, $0))] }.first
            return Hit(range: match.range, type: item.flatMap { types[$0] } ?? match.type, item: item)
        }
        for (value, type, item) in plain {
            var from = text.startIndex
            while let range = text.range(of: value, range: from..<text.endIndex) {
                if !hits.contains(where: { $0.range.overlaps(range) }) { hits.append(Hit(range: range, type: type, item: item, isPlain: true)) }
                from = range.upperBound
            }
        }
        return hits.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// `text` with a placeholder for each hit whose item isn't in `visible`; `changed` says whether there was one.
    func hide(_ text: String, visible: Set<Int>) -> (text: String, changed: Bool) {
        let hits = hits(in: text).filter { hit in !(hit.item.map(visible.contains) ?? false) }
        var out = "", from = text.startIndex
        for hit in hits {
            out += text[from..<hit.range.lowerBound] + (hit.type.placeholder ?? "")
            from = hit.range.upperBound
        }
        return (out + text[from...], !hits.isEmpty)
    }
}
