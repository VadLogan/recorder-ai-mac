@preconcurrency import AVFoundation
import CoreImage
import Foundation

/// What to hide, once reviewed.
struct SecurePlan: Sendable {
    let covers: [SecureCover]
    let areas: [SecureArea]
    /// Boxes per key frame and still.
    let boxes: [String: [CGRect]]
    let texts: SecureTexts
    let options: SecureOptions
    /// Unticked items: they stay in the texts too.
    let visible: Set<Int>
    /// Different values hidden, by type, in the contract's order.
    let hidden: [Redaction]

    init(_ findings: SecureFindings, items: [SecureItem], areas: [SecureArea], options: SecureOptions) {
        let ticked = items.filter(\.isTicked)
        covers = ticked.flatMap(\.covers)
        self.areas = areas
        boxes = findings.boxes(ticked: Set(ticked.map(\.id)), areas: areas)
        texts = SecureTexts(items, options)
        self.options = options
        visible = Set(items.filter { !$0.isTicked }.map(\.id))
        let counts = Dictionary(grouping: ticked, by: \.type).mapValues(\.count).merging(areas.isEmpty ? [:] : [.area: areas.count]) { $1 }
        hidden = SensitiveType.allCases.compactMap { type in counts[type].map { Redaction(type: type.rawValue, count: $0) } }
    }

    var isEmpty: Bool { hidden.isEmpty }

    /// `old` with this run's counts added; Check Again adds to what is there. A type this app doesn't know stays, last.
    static func add(_ new: [Redaction], to old: [Redaction]?) -> [Redaction] {
        var counts: [String: Int] = [:]
        for r in (old ?? []) + new { counts[r.type, default: 0] += r.count }
        let known = SensitiveType.allCases.map(\.rawValue)
        return (known + counts.keys.filter { !known.contains($0) }.sorted()).compactMap { type in counts[type].map { Redaction(type: type, count: $0) } }
    }
}

/// 047: writes the version with everything hidden into a new folder. The original is only read.
enum SecureWriter {
    /// Before each part, so the tests can make every one fail.
    enum Step: CaseIterable, Sendable { case pictures, video, texts, check, swap, delete }

    /// `progress` gets how many of `total` pictures are done, and the video's time.
    static func build(_ package: SecurePackage, _ plan: SecurePlan, into out: URL, total: Int, before: @Sendable (Step) throws -> Void = { _ in },
                      progress: @escaping @MainActor (Int, Double) -> Void) async throws {
        let fm = FileManager.default
        try before(.pictures)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let written = ["manifest.json", "transcript.json", "marks.json", package.media.lastPathComponent]
        let pictures = Set(package.frames.map(\.file) + package.marks.map(\.still))
        var n = 0
        for path in try fm.subpathsOfDirectory(atPath: package.dir.path).sorted() where !written.contains(path) {
            try Task.checkCancellation()
            let from = package.dir.appendingPathComponent(path), to = out.appendingPathComponent(path)
            if try from.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                try fm.createDirectory(at: to, withIntermediateDirectories: true)
            } else if let boxes = plan.boxes[path] {
                try autoreleasepool {
                    let image = try SecureCheck.load(from, path)
                    try KeyFrames.writeJPEG(try SecureCovers.cover(boxes, in: image, plan.options.cover), to: to)
                }
            } else if !pictures.contains(path), path.hasPrefix("frames/") || path.hasPrefix("stills/") {
                continue // no list names it, so it wasn't checked and nothing shows it
            } else {
                try fm.copyItem(at: from, to: to)
            }
            if pictures.contains(path) { n += 1; await progress(n, 0) }
        }

        try before(.video)
        let done = n
        try await SecureMedia.write(package, plan, to: out.appendingPathComponent(package.media.lastPathComponent)) { t in
            await progress(min(total, max(done, done + Int(t / SecureCheck.step))), t)
        }
        await progress(total, package.recording?.durationSec ?? package.meeting?.durationSec ?? 0)

        try before(.texts)
        try writeTexts(package, plan, into: out)
        try before(.check)
        try await check(package, against: out)
    }

    /// Transcript, marks, title, and the counts that follow from them; the manifest last.
    private static func writeTexts(_ package: SecurePackage, _ plan: SecurePlan, into out: URL) throws {
        func hide(_ text: String) -> String { plan.texts.hide(text, visible: plan.visible).text }
        let transcript = package.transcript.map { var s = $0; s.text = hide(s.text); return s }
        try PackageWriter.writeJSON(transcript, out, "transcript")
        if FileManager.default.fileExists(atPath: package.dir.appendingPathComponent("marks.json").path) {
            try PackageWriter.writeJSON(package.marks.map { mark in
                var m = mark
                (m.said, m.typed, m.fix) = (hide(m.said), m.typed.map(hide), hide(m.fix))
                m.element?.label = mark.element?.label.map(hide)
                return m
            }, out, "marks")
        }
        // A title made from the first phrase may end in the middle of a value, where no rule finds it: make it again.
        let first = package.transcript.first?.text ?? ""
        let title = !first.isEmpty && package.title == PackageWriter.title(first, fallback: "") && transcript[0].text != first
            ? PackageWriter.title(transcript[0].text, fallback: package.title) : hide(package.title)
        let words = transcript.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        let chars = transcript.reduce(0) { $0 + $1.text.count }
        func tokens(_ size: Manifest.Capture.Size?, _ pictures: Int) -> Int {
            Int((Double(pictures * (size?.width ?? 0) * (size?.height ?? 0)) / 750 + Double(chars) / 4).rounded())
        }
        if var m = package.recording {
            (m.title, m.counts.words, m.status) = (title, words, .ready)
            m.tokenEstimate = tokens(m.capture.frameSize, package.frames.count + package.marks.count)
            m.redactions = SecurePlan.add(plan.hidden, to: m.redactions)
            try PackageWriter.writeJSON(m, out, "manifest")
        } else if var m = package.meeting {
            (m.title, m.counts.words, m.status) = (title, words, .ready)
            m.tokenEstimate = tokens(m.capture.frameSize, package.frames.count)
            m.redactions = SecurePlan.add(plan.hidden, to: m.redactions)
            try PackageWriter.writeJSON(m, out, "manifest")
        }
    }

    /// Nothing hidden: only `redactions` is written, into the original.
    static func markChecked(_ package: SecurePackage) throws {
        if var m = package.recording {
            (m.status, m.redactions) = (.ready, m.redactions ?? [])
            try PackageWriter.writeJSON(m, package.dir, "manifest")
        } else if var m = package.meeting {
            (m.status, m.redactions) = (.ready, m.redactions ?? [])
            try PackageWriter.writeJSON(m, package.dir, "manifest")
        }
    }

    // MARK: Before the swap

    /// The result is about to replace the original, so it must load and have everything the original has.
    static func check(_ original: SecurePackage, against out: URL) async throws {
        func fail(_ what: String) -> SecureError { .damagedResult(what) }
        guard let new = try? SecurePackage(out) else { throw fail("it can't be read") }
        guard new.recording?.status ?? new.meeting?.status == .ready, new.recording?.id == original.recording?.id, new.meeting?.id == original.meeting?.id,
              new.transcript.count == original.transcript.count, new.marks.count == original.marks.count, new.frames == original.frames
        else { throw fail("texts") }
        let fm = FileManager.default, listed = Set(original.frames.map(\.file) + original.marks.map(\.still))
        for path in try fm.subpathsOfDirectory(atPath: original.dir.path) {
            if (path.hasPrefix("frames/") || path.hasPrefix("stills/")) && !listed.contains(path) { continue }
            guard fm.fileExists(atPath: out.appendingPathComponent(path).path) else { throw fail("\(path) is missing") }
            if listed.contains(path) {
                let a = try SecureCheck.load(original.dir.appendingPathComponent(path), path)
                guard let b = try? SecureCheck.load(out.appendingPathComponent(path), path), (a.width, a.height) == (b.width, b.height) else { throw fail(path) }
            }
        }
        let a = try await media(original.media)
        guard let b = try? await media(new.media) else { throw fail("the \(original.hasPicture ? "video" : "sound") can't be opened") }
        guard a.size == b.size else { throw fail("the video's size") }
        guard a.sound == b.sound else { throw fail("the sound tracks") }
        guard hasLength(of: a.length, b.length) else { throw fail("the length") }
    }

    /// How long a file is, and from when to when each track runs in it.
    struct Length { var file: Double; var tracks: [ClosedRange<Double>] }

    /// Every track, not only the file: its length is the longest one's, so a video that stops early wouldn't show.
    /// A track may end later, up to the file's end: the writer can keep the last picture until the sound is over.
    static func hasLength(of old: Length, _ new: Length) -> Bool {
        let frame = 1 / 30 + 0.001
        return old.tracks.count == new.tracks.count && abs(old.file - new.file) <= frame && zip(old.tracks, new.tracks).allSatisfy { old, new in
            abs(old.lowerBound - new.lowerBound) <= frame && new.upperBound >= old.upperBound - frame
        }
    }

    /// `sound`: each track's channels and sample rate, in order.
    private static func media(_ url: URL) async throws -> (size: CGSize?, sound: [[Double]], length: Length) {
        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video).first, sound = try await asset.loadTracks(withMediaType: .audio)
        var formats: [[Double]] = [], length = Length(file: try await asset.load(.duration).seconds, tracks: [])
        for track in [video].compactMap({ $0 }) + sound {
            let range = try await track.load(.timeRange)
            length.tracks.append(range.start.seconds...max(range.start.seconds, range.end.seconds))
        }
        for track in sound {
            let format = try await track.load(.formatDescriptions).first?.audioStreamBasicDescription
            formats.append([Double(format?.mChannelsPerFrame ?? 0), format?.mSampleRate ?? 0])
        }
        return (try await video?.load(.naturalSize), formats, length)
    }
}

/// Burns covers into pictures. A blur keeps only averages: the area is cut into cells as tall as itself (so at least as tall
/// as a line of text, with its margin), each becomes one colour, and only those colours are smoothed.
enum SecureCovers {
    /// No colour matching: what isn't covered must come out as it went in.
    static let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    /// Neither a dark nor a light window hides it.
    static let solid = CIColor(red: 0.35, green: 0.35, blue: 0.37)

    static func cover(_ boxes: [CGRect], in image: CGImage, _ style: SecureOptions.Cover) throws -> CGImage {
        let source = CIImage(cgImage: image, options: [.colorSpace: NSNull()])
        let covered = boxes.compactMap { pixels($0, in: source.extent) }.reduce(source) { patch($1, of: source, style).composited(over: $0) }
        guard let out = context.createCGImage(covered, from: source.extent, format: .RGBA8, colorSpace: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!)
        else { throw CocoaError(.fileWriteUnknown) }
        return out
    }

    /// `rect` (0…1 from the top left) in Core Image's pixels, whole ones. Nil only when all of it is outside the picture: the
    /// one reason to leave out a cover.
    static func pixels(_ rect: CGRect, in extent: CGRect) -> CGRect? {
        let whole = CGRect(x: rect.minX * extent.width, y: (1 - rect.maxY) * extent.height,
                           width: max(1, rect.width * extent.width), height: max(1, rect.height * extent.height)).integral.intersection(extent)
        return whole.isEmpty ? nil : whole
    }

    /// `rect` from `pixels`. The pixels are made here, each one opaque: Core Image's blur came out empty for some sizes, without
    /// an error (B-053). The solid colour lies under them, so if they fail to draw, the source still doesn't show.
    static func patch(_ rect: CGRect, of source: CIImage, _ style: SecureOptions.Cover) -> CIImage {
        let base = CIImage(color: solid).cropped(to: rect)
        if style == .solid { return base }
        let width = Int(rect.width), height = Int(rect.height), columns = max(1, width / height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        context.render(source, toBitmap: &pixels, rowBytes: width * 4, bounds: rect, format: .RGBA8, colorSpace: nil)
        var cells = [SIMD3<Double>](repeating: .zero, count: columns)
        for column in 0..<columns {
            let from = column * width / columns, to = (column + 1) * width / columns
            var sum = SIMD3<Int>.zero
            for y in 0..<height { for x in from..<to {
                let i = (y * width + x) * 4
                sum = sum &+ SIMD3(Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
            } }
            cells[column] = SIMD3<Double>(sum) / Double((to - from) * height)
        }
        // From the middle of one cell to the middle of the next.
        var row: [UInt8] = []
        for x in 0..<width {
            let at = min(max((Double(x) + 0.5) * Double(columns) / Double(width) - 0.5, 0), Double(columns - 1))
            let left = Int(at), part = at - Double(left)
            let colour = cells[left] + (cells[min(left + 1, columns - 1)] - cells[left]) * (part * part * (3 - 2 * part))
            row += [UInt8(colour.x), UInt8(colour.y), UInt8(colour.z), 255]
        }
        return CIImage(bitmapData: Data((0..<height).flatMap { _ in row }), bytesPerRow: width * 4, size: rect.size, format: .RGBA8, colorSpace: nil)
            .transformed(by: .init(translationX: rect.minX, y: rect.minY)).composited(over: base)
    }
}

/// The video with its covers, and the sound with its silences. A track with nothing to hide is copied, not encoded again.
enum SecureMedia {
    /// `progress` gets the video's time.
    static func write(_ package: SecurePackage, _ plan: SecurePlan, to url: URL, progress: @escaping @Sendable (Double) async -> Void) async throws {
        let asset = AVURLAsset(url: package.media), duration = try await asset.load(.duration)
        let writer = try AVAssetWriter(outputURL: url, fileType: package.hasPicture ? .mp4 : .m4a)
        var copies: [Copy] = []

        if package.hasPicture {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw SecureError.unreadable("video.mp4") }
            let encode = !plan.covers.isEmpty || !plan.areas.isEmpty
            copies.append(try await video(track, in: asset, encode: encode ? plan : nil))
        }
        let mutes = silences(package, plan)
        for (n, track) in try await asset.loadTracks(withMediaType: .audio).enumerated() {
            // A recording's microphone and system sound are one track; a meeting's Me and Others are two.
            copies.append(try await sound(track, in: asset, silent: mutes.filter { $0.track == nil || $0.track == n }.map(\.range)))
        }
        for copy in copies {
            guard writer.canAdd(copy.input) else { throw SecureError.damagedResult("a track doesn't fit") }
            writer.add(copy.input)
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let shared = Unchecked(value: writer)
        do {
            // All tracks at once: the writer interleaves them, and waits for the one that is behind.
            try await withThrowingTaskGroup(of: Void.self) { group in
                for copy in copies.map(Unchecked.init) { group.addTask { try await copy.value.run(shared.value, progress) } }
                try await group.waitForAll()
            }
        } catch {
            writer.cancelWriting()
            throw error
        }
        writer.endSession(atSourceTime: duration)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private struct Unchecked<T>: @unchecked Sendable { let value: T }

    /// The phrases with a hidden value, whole: a transcript has no word times. `track` nil: every track.
    static func silences(_ package: SecurePackage, _ plan: SecurePlan) -> [(track: Int?, range: ClosedRange<Double>)] {
        package.transcript.filter { plan.texts.hide($0.text, visible: plan.visible).changed }.map { s in
            // Whisper's times are a little off.
            (package.meeting == nil || s.speaker == nil ? nil : s.speaker == "me" ? 0 : 1, max(0, s.start - 0.1)...max(s.start, s.end) + 0.1)
        }
    }

    /// One track from its reader to the writer. Each has a reader of its own, so none waits for another's buffers.
    private struct Copy {
        let input: AVAssetWriterInput
        let reader: AVAssetReader
        let output: AVAssetReaderOutput
        /// With neither, buffers go through as they are.
        var painter: Painter?
        var silent: [ClosedRange<Double>] = []

        func run(_ writer: AVAssetWriter, _ progress: (Double) async -> Void) async throws {
            guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
            func ready() async throws {
                while !input.isReadyForMoreMediaData {
                    try Task.checkCancellation()
                    guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                    try await Task.sleep(for: .milliseconds(2))
                }
            }
            var next = output.copyNextSampleBuffer(), shown = -1.0
            while let buffer = next {
                try Task.checkCancellation()
                next = output.copyNextSampleBuffer()
                if let painter {
                    let until = next.map(\.presentationTimeStamp)
                    for (picture, t) in try painter.paint(buffer, until: until) {
                        try await ready()
                        guard painter.adaptor.append(picture, withPresentationTime: t) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                    }
                } else {
                    if !silent.isEmpty { try SecureMedia.silence(buffer, silent) }
                    try await ready()
                    guard input.append(buffer) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                }
                let t = buffer.presentationTimeStamp.seconds
                if input.mediaType == .video, t - shown >= SecureCheck.step { shown = t; await progress(t) }
            }
            // The reader ends the same way when it breaks: a shorter video must not pass as done.
            guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
            input.markAsFinished()
        }
    }

    /// `encode` nil: the video as it is.
    private static func video(_ track: AVAssetTrack, in asset: AVAsset, encode plan: SecurePlan?) async throws -> Copy {
        let (size, transform, scale, formats, range) = try await track.load(.naturalSize, .preferredTransform, .naturalTimeScale, .formatDescriptions, .timeRange)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: plan == nil ? nil : [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ])
        // As MeetingWriter encodes.
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: plan == nil ? nil : [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
        ], sourceFormatHint: plan == nil ? formats.first : nil)
        input.expectsMediaDataInRealTime = false
        input.transform = transform
        input.mediaTimeScale = scale
        var copy = Copy(input: input, reader: try reader(asset, output), output: output)
        if let plan {
            copy.painter = Painter(plan: plan, end: range.end, adaptor: AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            ]))
        }
        return copy
    }

    private static func sound(_ track: AVAssetTrack, in asset: AVAsset, silent: [ClosedRange<Double>]) async throws -> Copy {
        let format = try await track.load(.formatDescriptions).first
        guard !silent.isEmpty, let sound = format?.audioStreamBasicDescription else {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = false
            return Copy(input: input, reader: try reader(asset, output), output: output)
        }
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sound.mSampleRate, AVNumberOfChannelsKey: sound.mChannelsPerFrame,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sound.mSampleRate, AVNumberOfChannelsKey: sound.mChannelsPerFrame,
        ])
        input.expectsMediaDataInRealTime = false
        let reader = try reader(asset, output, writable: true)
        // A track can hold more samples than it plays.
        reader.timeRange = try await track.load(.timeRange)
        return Copy(input: input, reader: reader, output: output, silent: silent)
    }

    /// Zeros in place of the sound in `ranges`. Not `AVAudioMix`: its volumes slide from one to the next, which leaves most of
    /// a phrase audible.
    private static func silence(_ buffer: CMSampleBuffer, _ ranges: [ClosedRange<Double>]) throws {
        guard let data = buffer.dataBuffer, let format = buffer.formatDescription?.audioStreamBasicDescription, format.mBytesPerFrame > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let start = buffer.presentationTimeStamp.seconds, count = buffer.numSamples, size = Int(format.mBytesPerFrame)
        for range in ranges {
            let from = max(0, Int(((range.lowerBound - start) * format.mSampleRate).rounded(.down)))
            let to = min(count, Int(((range.upperBound - start) * format.mSampleRate).rounded(.up)))
            guard from < to else { continue }
            guard CMBlockBufferFillDataBytes(with: 0, blockBuffer: data, offsetIntoDestination: from * size, dataLength: (to - from) * size) == noErr
            else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private static func reader(_ asset: AVAsset, _ output: AVAssetReaderOutput, writable: Bool = false) throws -> AVAssetReader {
        let reader = try AVAssetReader(asset: asset)
        output.alwaysCopiesSampleData = writable
        guard reader.canAdd(output) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(output)
        return reader
    }

    /// Paints covers onto video frames, in order.
    private final class Painter {
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        private let plan: SecurePlan
        /// Where the track ends.
        private let end: CMTime
        /// Each cover's blur, made once: text moving under averages made anew in every frame would leak more than one average.
        private var patches: [Int: (seen: Bool, patch: CIImage)] = [:]

        init(plan: SecurePlan, end: CMTime, adaptor: AVAssetWriterInputPixelBufferAdaptor) {
            (self.plan, self.end, self.adaptor) = (plan, end, adaptor)
        }

        /// The frame, shown until the next one at `until`. The screen's video has no frames while nothing changes, so a drawn
        /// area may begin or end in the middle of one: then the frame comes again at that time.
        func paint(_ buffer: CMSampleBuffer, until: CMTime?) throws -> [(CVPixelBuffer, CMTime)] {
            guard let source = CMSampleBufferGetImageBuffer(buffer) else { return [] }
            let start = buffer.presentationTimeStamp, next = until ?? max(end, start)
            var times = Set(plan.areas.flatMap { [$0.start, $0.end] })
            // The writer shows the last frame only as long as the one before it: once more at the end, or the track stops early.
            if until == nil { times.insert(end.seconds - 1 / 30) }
            times = times.filter { $0 > start.seconds + 0.001 && $0 < next.seconds - 0.001 }
            return try ([start] + times.sorted().map { CMTime(seconds: $0, preferredTimescale: 90_000) }).map { t in
                (try paint(source, frame: start.seconds, at: t.seconds), t)
            }
        }

        private func paint(_ source: CVPixelBuffer, frame: Double, at t: Double) throws -> CVPixelBuffer {
            // Times are rounded on their way through the file.
            let slack = 0.002
            var active: [(id: Int, rect: CGRect, seen: Bool)] = []
            for (n, c) in plan.covers.enumerated() {
                if c.start <= frame + slack, frame <= c.end + slack { active.append((n, c.rect, frame + slack >= c.seen)) } else { patches[n] = nil }
            }
            for (n, a) in plan.areas.enumerated() where a.start <= t + slack && t + slack < a.end { active.append((plan.covers.count + n, a.rect, true)) }
            guard !active.isEmpty else { return source }

            let image = CIImage(cvPixelBuffer: source, options: [.colorSpace: NSNull()])
            var covered = image
            for a in active {
                guard let rect = SecureCovers.pixels(a.rect, in: image.extent) else { continue }
                let old = patches[a.id].flatMap { $0.seen == a.seen ? $0.patch : nil }
                let patch = old ?? SecureCovers.patch(rect, of: image, plan.options.cover)
                patches[a.id] = (a.seen, patch)
                covered = patch.composited(over: covered)
            }
            var out: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let out else {
                throw CocoaError(.fileWriteUnknown)
            }
            CVBufferPropagateAttachments(source, out)
            SecureCovers.context.render(covered, to: out, bounds: image.extent, colorSpace: nil)
            return out
        }
    }
}
