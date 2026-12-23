@preconcurrency import AVFoundation
import AppKit
import CoreText
import XCTest
@testable import Recorder

/// 047: Make Secure from the button to the end, on generated recordings: drawn pages with made-up values, a video that has
/// frames only when something changes (as ScreenCaptureKit writes them), and a tone on every sound track.
@MainActor
final class SecureJobTests: XCTestCase {
    var root: URL!
    let fm = FileManager.default
    nonisolated(unsafe) let helper = ProcessingTests()

    override func setUp() async throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        helper.root = root.appendingPathComponent("work")
        try fm.createDirectory(at: helper.root, withIntermediateDirectories: true)
        try fm.createDirectory(at: recordings, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? fm.removeItem(at: root) }

    var recordings: URL { root.appendingPathComponent("recordings", isDirectory: true) }

    // MARK: Made-up values, put together here so that no scanner takes them for real ones

    static let key = "sk-" + "proj-Qx7RmT2vKp9LwZ4nYb8HcD3f"
    static let email = "anna.berg" + "@example.com"
    static let password = "tr4vel" + "Mug88"
    static let phone = "+44 20 " + "7946 0958"

    struct Page { var from: Double; var lines: [String] }

    static let plain = ["import { Header } from \"./components/Header\";", "  const maxTokens = 4096;", "  revision: \"9f2c1e7ab04d5566\","]
    /// Page 1 has the address; page 2, from 1.6 s, the key and the password too.
    static let pages = [Page(from: 0, lines: plain + ["  author: \"\(email)\","]),
                        Page(from: 1.6, lines: plain + ["  author: \"\(email)\",", "", "OPENAI=\(key)", "", "DB_PASSWORD=\(password)"])]
    static let small = CGSize(width: 800, height: 400)

    /// Where line `n` is, 0…1 from the top left. `length` in characters, from `from`.
    static func place(_ n: Int, _ from: Int, _ length: Int, _ size: CGSize = small) -> CGRect {
        let char = 13 * 0.6
        return CGRect(x: (40 + Double(from) * char) / size.width, y: (40 + Double(n) * 24 - 10) / size.height,
                      width: Double(length) * char / size.width, height: 11 / size.height)
    }

    nonisolated static func draw(_ page: Page, _ size: CGSize) -> CGImage {
        let ctx = SmallTextMeasurement.context(size), font = CTFontCreateWithName("Menlo" as CFString, 13, nil)
        ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.12, blue: 0.12, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        for (n, line) in page.lines.enumerated() {
            ctx.textPosition = CGPoint(x: 40, y: size.height - 40 - Double(n) * 24)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [
                .init(kCTFontAttributeName as String): font,
                .init(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0.85, green: 0.85, blue: 0.85, alpha: 1)])), ctx)
        }
        return ctx.makeImage()!
    }

    nonisolated static func film(_ pages: [Page], _ size: CGSize, seconds: Double, to url: URL) async throws {
        let buffers = try pages.map { try SmallTextMeasurement.pixels(draw($0, size)) }
        try await SmallTextMeasurement.encode(to: url, size: size, frames: Int(seconds * 30)) { frame in
            pages.firstIndex { Int(($0.from * 30).rounded()) == frame }.map { buffers[$0] }
        }
    }

    /// `tracks` sound tracks with a tone each, lower for the first.
    func media(_ pages: [Page]?, _ size: CGSize, seconds: Double, tracks: Int) async throws -> URL {
        let composition = AVMutableComposition(), range = CMTimeRange(start: .zero, duration: CMTime(seconds: seconds, preferredTimescale: 600))
        if let pages {
            let url = helper.root.appendingPathComponent("\(UUID().uuidString).mp4")
            try await Self.film(pages, size, seconds: seconds, to: url)
            let video = AVURLAsset(url: url)
            try composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
                .insertTimeRange(range, of: try await video.loadTracks(withMediaType: .video)[0], at: .zero)
        }
        for n in 0..<tracks {
            let hertz = Float(n == 0 ? 440 : 880)
            let audio = AVURLAsset(url: try helper.makeAudio(UUID().uuidString, (0..<Int(seconds * 48_000)).map { 0.3 * sin(Float($0) * 2 * .pi * hertz / 48_000) }))
            try composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
                .insertTimeRange(range, of: try await audio.loadTracks(withMediaType: .audio)[0], at: .zero)
        }
        let out = helper.root.appendingPathComponent("\(UUID().uuidString).\(pages == nil ? "m4a" : "mp4")")
        try await AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)!.export(to: out, as: pages == nil ? .m4a : .mp4)
        return out
    }

    static let speech = [TranscriptSegment(start: 0, end: 1.2, text: "My address is \(email), write to me."),
                         TranscriptSegment(start: 1.5, end: 2.4, text: "Here is the header."),
                         TranscriptSegment(start: 2.6, end: 3.4, text: "The password is \(password) and the phone is \(phone).")]

    /// A finished recording, made by the app's own processing, with a click mark and a drawing.
    func recording(_ pages: [Page] = pages, size: CGSize = small, video: CGSize? = nil, seconds: Double = 4,
                   speech: [TranscriptSegment] = speech) async throws -> URL {
        let (partial, id) = try helper.makePartial(video: try await media(pages, video ?? size, seconds: seconds, tracks: 1))
        var m = try Manifest.load(from: partial)
        let frame = TokenEstimator.frameSize(for: size), click = Click(t: 2.5, x: 500, y: 300, button: .left)
        m.capture.rect = .init(x: 0, y: 0, width: size.width, height: size.height)
        m.capture.frameSize = .init(width: Int(frame.width), height: Int(frame.height))
        try PackageWriter.writeJSON(m, partial, "manifest")
        try PackageWriter.writeJSON([click], partial, "clicks")
        let marks = RecordingMarks()
        marks.click(click, onOwnWindow: false, element: { .init(role: "field", label: "To: \(Self.email)") })
        marks.addDrawing([CGPoint(x: 600, y: 300), CGPoint(x: 700, y: 320)], t: 3.2)
        let final = try await PackageWriter.process(partial: partial, marks: marks.marks, transcribe: { _, _ in speech })
        let dir = recordings.appendingPathComponent(id, isDirectory: true)
        try fm.moveItem(at: final, to: dir)
        return dir
    }

    func meeting(shared: Bool, me: [TranscriptSegment], others: [TranscriptSegment]) async throws -> URL {
        let (partial, id) = try await helper.makeMeetingPartial(shared: shared)
        let old = partial.appendingPathComponent(shared ? "video.mp4" : "audio.m4a")
        try fm.removeItem(at: old)
        try fm.moveItem(at: try await media(shared ? Self.pages : nil, Self.small, seconds: 4, tracks: 2), to: old)
        if shared {
            var m = try MeetingManifest.load(from: partial)
            m.capture.rect = .init(x: 0, y: 0, width: Self.small.width, height: Self.small.height)
            m.capture.frameSize = .init(width: Int(Self.small.width), height: Int(Self.small.height))
            try PackageWriter.writeJSON(m, partial, "manifest")
        }
        let final = try await MeetingProcessor.process(partial: partial, transcribe: { _, _ in [me, others] })
        let dir = recordings.appendingPathComponent(id, isDirectory: true)
        try fm.moveItem(at: final, to: dir)
        return dir
    }

    // MARK: Looking at the results

    /// The library is fresh for each queue; its folder is this test's own.
    func queue() -> SecureQueue { SecureQueue(library: Library(root: recordings)) }

    func wait(_ job: SecureJob, _ file: StaticString = #filePath, _ line: UInt = #line, until state: SecureJob.State) async {
        for _ in 0..<6000 where job.state != state {
            if case .failed(let why) = job.state { return XCTFail("failed: \(why)", file: file, line: line) }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(job.state, state, file: file, line: line)
    }

    /// The items by type; asserts that each type is there once.
    func items(_ job: SecureJob, _ types: [SensitiveType], _ file: StaticString = #filePath, _ line: UInt = #line) throws -> [SensitiveType: SecureItem] {
        XCTAssertEqual(job.items.map(\.type).sorted(), types.sorted(), file: file, line: line)
        return Dictionary(job.items.map { ($0.type, $0) }) { a, _ in a }
    }

    /// The canonical values a new check of `dir` finds.
    func foundAgain(_ dir: URL) async throws -> Set<String> {
        let result = try await SecureCheck.run(SecurePackage(dir), SecureOptions()) { _ in }
        return Set(result.findings.items().flatMap { item in item.values.map { SecureFindings.canonical($0.value, item.type) } })
    }

    func canonical(_ value: String, _ type: SensitiveType) -> String { SecureFindings.canonical(value, type) }

    func frame(_ url: URL, at t: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
    }

    /// How much the grey values in `rect` spread: high with text, low when it is hidden or empty.
    func spread(_ image: CGImage, _ rect: CGRect) -> Double {
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h)
        let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var values: [Double] = []
        for y in Int(rect.minY * Double(h))..<Int(rect.maxY * Double(h)) { for x in Int(rect.minX * Double(w))..<Int(rect.maxX * Double(w)) { values.append(Double(pixels[y * w + x])) } }
        let mean = values.reduce(0, +) / Double(values.count)
        return (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
    }

    /// Each sound track's samples at the file's own 48 kHz, first channel.
    func sound(_ url: URL) async throws -> [[Float]] {
        let asset = AVURLAsset(url: url)
        return try await asset.loadTracks(withMediaType: .audio).map { track in
            let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
            reader.add(output)
            reader.startReading()
            var samples: [Float] = []
            while let data = output.copyNextSampleBuffer()?.dataBuffer {
                samples += try data.dataBytes().withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            }
            return samples
        }
    }

    func loudness(_ samples: [Float], _ from: Double, _ to: Double) -> Float {
        samples[Int(from * 48_000)..<min(Int(to * 48_000), samples.count)].reduce(0) { max($0, abs($1)) }
    }

    func contents(_ dir: URL) throws -> [String: Data] { try SecureFolderTests.contents(dir) }
    var hiddenFolders: [String] { get throws { try fm.contentsOfDirectory(atPath: recordings.path).filter { $0.hasPrefix(".") } } }

    // Lines of page 2, as `place` counts them.
    static let emailPlace = place(3, 11, email.count), keyPlace = place(5, 7, key.count), passwordPlace = place(7, 12, password.count)

    // MARK: The whole way

    func testWhatIsTickedIsHiddenEverywhereAndTheRestStays() async throws {
        let dir = try await recording(), queue = queue(), before = try SecurePackage(dir), original = try contents(dir)
        XCTAssertTrue(queue.library.transcriptText(dir).contains(Self.password), "search has read it")
        let job = queue.secure(dir)
        XCTAssertEqual(try Manifest.load(from: dir).status, .processing, "at once")
        XCTAssertTrue(queue.library.recordings.isEmpty)

        var seen: [(done: Int, total: Int)] = []
        while job.state != .review, seen.count < 100_000 {
            if case .failed(let why) = job.state { return XCTFail(why) }
            if seen.last?.done != job.done { seen.append((job.done, job.total)) }
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertEqual(seen.map(\.done), seen.map(\.done).sorted(), "n only goes up")
        XCTAssertEqual(Set(seen.dropFirst().map(\.total)), [8 + before.frames.count + before.marks.count], "m is known at the start")
        XCTAssertEqual(job.done, job.total)
        XCTAssertEqual(job.found, job.items.count)
        XCTAssertEqual(Set(job.results.keys), Set(before.frames.map(\.file) + before.marks.map(\.still)), "a result for each key frame and still")
        XCTAssertEqual(job.results["frames/0001.jpg"], 1, "the address")
        XCTAssertEqual(job.results["stills/2.jpg"], 3)
        XCTAssertFalse(job.isSmall)

        let items = try items(job, [.key, .env, .email, .phone])
        XCTAssertEqual(items[.key]?.masked, SensitiveText.mask(Self.key))
        XCTAssertEqual(items[.phone]?.covers, [], "only said")
        XCTAssertEqual(items[.phone]?.times, [2.5, 2.6], "its phrase, and the mark that has the phrase")
        let cover = try XCTUnwrap(items[.env]?.covers.first)
        XCTAssertEqual([cover.start, cover.seen], [1.5, 2], "from the sample before it appears")
        XCTAssertEqual(cover.end, .infinity)
        XCTAssertTrue(cover.rect.contains(Self.passwordPlace), "\(cover.rect) \(Self.passwordPlace)")
        XCTAssertEqual(job.selected, 4)
        job.tick(try XCTUnwrap(items[.email]).id, false)
        XCTAssertEqual(job.selected, 3)

        job.finish()
        XCTAssertEqual(job.state, .blurring)
        await wait(job, until: .secured(hidden: 3))
        XCTAssertEqual(job.done, job.total)
        XCTAssertTrue(job.items.isEmpty, "nothing found stays in memory")
        try helper.validate(dir)
        XCTAssertEqual(try hiddenFolders, [], "no copy of the original")

        // The files.
        let after = try SecurePackage(dir), new = try contents(dir), m = try XCTUnwrap(after.recording)
        XCTAssertEqual(Set(new.keys), Set(original.keys))
        XCTAssertEqual(m.redactions, [.init(type: "key", count: 1), .init(type: "env", count: 1), .init(type: "phone", count: 1)])
        XCTAssertEqual(m.status, .ready)
        for file in ["clicks.json", "cursor.json", "frames.json", "strokes/2.json"] { XCTAssertEqual(new[file], original[file], file) }

        // Texts. The address stays, in all of them.
        XCTAssertEqual(after.transcript.map(\.text), [Self.speech[0].text, Self.speech[1].text, "The password is [secret] and the phone is [phone]."])
        XCTAssertEqual(after.marks[0].element?.label, "To: \(Self.email)")
        XCTAssertEqual(after.title, before.title)
        XCTAssertEqual(after.marks.map(\.said), ["The password is [secret] and the phone is [phone].", ""])
        XCTAssertEqual(m.counts.words, after.transcript.reduce(0) { $0 + $1.text.split(separator: " ").count })
        let chars = after.transcript.reduce(0) { $0 + $1.text.count }
        XCTAssertEqual(m.tokenEstimate, Int((Double((after.frames.count + 2) * 800 * 400) / 750 + Double(chars) / 4).rounded()))
        XCTAssertFalse(queue.library.transcriptText(dir).contains(Self.password), "search doesn't find it any more")
        for (name, data) in new where name.hasSuffix(".json") {
            let text = String(decoding: data, as: UTF8.self)
            for value in [Self.key, Self.password, Self.phone] { XCTAssertFalse(text.contains(value), name) }
        }

        // A second check finds none of them, and still finds the address.
        let again = try await foundAgain(dir)
        XCTAssertTrue(again.contains(canonical(Self.email, .email)))
        XCTAssertEqual(again.count, 1, "nothing else, the blur isn't read as anything either")

        // Pictures.
        for (file, places) in [("frames/0001.jpg", [Self.emailPlace]), ("stills/2.jpg", [Self.emailPlace, Self.keyPlace, Self.passwordPlace])] {
            let old = try SmallTextMeasurement.load(helper.root.appendingPathComponent("none"), or: original[file]!), image = try SmallTextMeasurement.load(dir.appendingPathComponent(file))
            XCTAssertGreaterThan(spread(image, places[0]), 0.9 * spread(old, places[0]), "\(file): the address is as it was")
            for place in places.dropFirst() {
                XCTAssertGreaterThan(spread(old, place), 30)
                XCTAssertLessThan(spread(image, place), 10, file)
            }
        }

        // The video: hidden from its first frame to its last; size, length and sound as before.
        for t in [1.6, 1.7, 2.4, 3.9] {
            let image = try await frame(after.media, at: t)
            XCTAssertLessThan(spread(image, Self.keyPlace), 10, "\(t)")
            XCTAssertLessThan(spread(image, Self.passwordPlace), 10, "\(t)")
            XCTAssertGreaterThan(spread(image, Self.emailPlace), 30, "\(t)")
        }
        let asset = AVURLAsset(url: after.media)
        let picture = try await asset.loadTracks(withMediaType: .video)[0], size = try await picture.load(.naturalSize)
        let end = try await picture.load(.timeRange).end.seconds, duration = try await asset.load(.duration).seconds
        XCTAssertEqual(size, Self.small)
        XCTAssertEqual(duration, 4, accuracy: 1 / 30)
        XCTAssertEqual(end, 4, accuracy: 1 / 30, "the still end of the video is there too")
        let track = try await sound(after.media)
        XCTAssertEqual(track.count, 1)
        XCTAssertLessThan(loudness(track[0], 2.55, 3.45), 0.001, "the phrase is silent")
        XCTAssertGreaterThan(loudness(track[0], 0.1, 1.1), 0.2, "the unticked address can be heard")
        XCTAssertGreaterThan(loudness(track[0], 1.6, 2.4), 0.2)
        XCTAssertGreaterThan(loudness(track[0], 3.6, 3.9), 0.2)
    }

    /// Only something said: the pictures aren't touched and the video track is copied, to its very end.
    func testAHiddenPhraseDoesNotEncodeTheVideoAgain() async throws {
        let dir = try await recording(speech: [TranscriptSegment(start: 1, end: 2, text: "Call \(Self.phone) now.")]), queue = queue()
        let original = try contents(dir), video = dir.appendingPathComponent("video.mp4"), before = try await packets(video)
        let job = queue.secure(dir)
        await wait(job, until: .review)
        for item in job.items where item.type != .phone { job.tick(item.id, false) }
        job.finish()
        await wait(job, until: .secured(hidden: 1))
        let new = try contents(dir), after = try await packets(video)
        XCTAssertEqual(Set(new.keys.filter { new[$0] != original[$0] }), ["manifest.json", "transcript.json", "video.mp4"], "no mark has the phrase")
        XCTAssertEqual(after.data, before.data)
        XCTAssertEqual(after.end, 4, accuracy: 1 / 30)
        let track = try await sound(video)
        XCTAssertLessThan(loudness(track[0], 0.95, 2.05), 0.001)
        XCTAssertEqual(try Manifest.load(from: dir).title, "Call [phone] now")
    }

    /// The video track as it is stored, and where it ends.
    func packets(_ url: URL) async throws -> (data: [Data], end: Double) {
        let asset = AVURLAsset(url: url), track = try await asset.loadTracks(withMediaType: .video)[0]
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var data: [Data] = []
        while let buffer = output.copyNextSampleBuffer() { if let block = buffer.dataBuffer { data.append(try block.dataBytes()) } }
        return (data, try await track.load(.timeRange).end.seconds)
    }

    func testNothingTickedChangesOnlyTheManifest() async throws {
        let dir = try await recording(), queue = queue(), original = try contents(dir)
        let job = queue.secure(dir)
        await wait(job, until: .review)
        for item in job.items { job.tick(item.id, false) }
        job.finish()
        await wait(job, until: .secured(hidden: 0))
        var new = try contents(dir), old = original
        new["manifest.json"] = nil; old["manifest.json"] = nil
        XCTAssertEqual(new, old)
        var m = try Manifest.load(from: dir)
        XCTAssertEqual(m.redactions, [])
        m.redactions = nil
        XCTAssertEqual(m, try decode(original["manifest.json"]!))
        XCTAssertEqual(queue.library.recordings.count, 1, "back in the list")
        try helper.validate(dir)
    }

    private func decode(_ data: Data) throws -> Manifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Manifest.self, from: data)
    }

    // MARK: What the reader misses

    /// Eight samples: the same lines, a step that counts up below them, and `secret(step)` in the first line. The reader finds
    /// nothing in any picture that shows one of `missed`, key frames and stills too. The items, and each picture's boxes.
    func check(missing missed: ClosedRange<Int>, _ secret: (Int) -> String) async throws -> (items: [SecureItem], boxes: [String: [CGRect]], package: SecurePackage) {
        let pages = (0..<8).map { Page(from: Double($0) / 2, lines: [secret($0)] + Self.plain + ["", "", "", "", "step \($0)"]) }
        let package = try SecurePackage(try await recording(pages, speech: []))
        let step = try NSRegularExpression(pattern: "step [\(missed.lowerBound)-\(missed.upperBound)]")
        let result = try await SecureCheck.run(package, SecureOptions(types: [.key]), read: { image, options in
            var both = options
            both.types.insert(.custom)
            both.custom = [step]
            let found = try ScreenReader.read(image, both)
            return found.contains { $0.type == .custom } ? [] : found
        }) { _ in }
        let items = result.findings.items()
        return (items, result.findings.boxes(ticked: Set(items.map(\.id)), areas: []), package)
    }

    /// The times, every tenth of a second, at which `place` is not covered.
    func open(_ place: CGRect, _ items: [SecureItem]) -> [Double] {
        stride(from: 0, to: 40, by: 1).map { Double($0) / 10 }.filter { t in
            !items.flatMap(\.covers).contains { $0.start <= t && t <= $0.end && $0.rect.contains(place) }
        }
    }

    static let first = place(0, 7, key.count)

    /// Its pixels stay as they are while another part of the screen changes: it is hidden all the time, in the pictures too.
    func testASecretMissedInSomeReadingsIsCoveredWithoutAGap() async throws {
        let (items, boxes, package) = try await check(missing: 2...4) { _ in "OPENAI=\(Self.key)" }
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(open(Self.first, items), [])
        XCTAssertEqual(Set(boxes.keys), Set(package.frames.map(\.file) + package.marks.map(\.still)))
    }

    func testASecretFirstReadLateIsCoveredFromWhenItAppeared() async throws {
        var (items, boxes, package) = try await check(missing: 0...4) { _ in "OPENAI=\(Self.key)" }
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.times, [0], "seen since the start")
        XCTAssertEqual(open(Self.first, items), [])
        XCTAssertEqual(Set(boxes.keys), Set(package.frames.map(\.file) + package.marks.map(\.still)))
        // On the screen from 1 s: from the sample before that, not from the start.
        (items, boxes, package) = try await check(missing: 0...5) { $0 < 2 ? "" : "OPENAI=\(Self.key)" }
        XCTAssertEqual(items.first?.covers.map(\.start).min(), 0.5)
        XCTAssertEqual(open(Self.first, items), [0, 0.1, 0.2, 0.3, 0.4])
    }

    /// Other pixels: what was there is gone, whether or not the reader finds the new text.
    func testAReplacedSecretIsNotCarriedOn() async throws {
        let (items, _, _) = try await check(missing: 3...7) { $0 < 3 ? "OPENAI=\(Self.key)" : "export function renderRow(row, index) {" }
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.covers.map(\.end), [1.5], "the sample after the last with it")
    }

    // MARK: Meetings

    /// Only the track the phrase was said on is silent; the other is copied, sample for sample.
    func testAMeetingKeepsMeAndOthersApart() async throws {
        let me = [TranscriptSegment(start: 0.2, end: 1, text: "Sharing my screen now.")]
        let others = [TranscriptSegment(start: 2, end: 3, text: "Call me at \(Self.phone), please.")]
        let dir = try await meeting(shared: true, me: me, others: others), before = try await sound(dir.appendingPathComponent("video.mp4"))
        let queue = queue(), job = queue.secure(dir)
        await wait(job, until: .review)
        _ = try items(job, [.key, .env, .email, .phone])
        job.finish()
        await wait(job, until: .secured(hidden: 4))
        try helper.validate(dir)
        let after = try await sound(dir.appendingPathComponent("video.mp4"))
        XCTAssertEqual(after.count, 2)
        XCTAssertEqual(after[0], before[0], "Me isn't touched")
        XCTAssertLessThan(loudness(after[1], 1.95, 3.05), 0.001)
        XCTAssertGreaterThan(loudness(after[1], 0.5, 1.8), 0.2)
        XCTAssertGreaterThan(loudness(after[1], 3.2, 3.8), 0.2)
        // Encoded again, but not moved: a shift would mute the wrong moment.
        for range in [Int(0.5 * 48_000)..<Int(1.8 * 48_000), Int(3.2 * 48_000)..<Int(3.9 * 48_000)] {
            XCTAssertLessThan(range.reduce(Float(0)) { max($0, abs(after[1][$1] - before[1][$1])) }, 0.02)
        }
        let package = try SecurePackage(dir), again = try await foundAgain(dir)
        XCTAssertEqual(package.transcript.map(\.speaker), ["me", "others"])
        XCTAssertEqual(package.transcript[1].text, "Call me at [phone], please.")
        XCTAssertEqual(again, [])
        XCTAssertEqual(queue.library.meetings.count, 1)
    }

    func testAudioOnlyChecksTheTranscriptAndMutes() async throws {
        let said = [TranscriptSegment(start: 1, end: 2, text: "Write to \(Self.email) today.")]
        let dir = try await meeting(shared: false, me: said, others: []), before = try await sound(dir.appendingPathComponent("audio.m4a"))
        let queue = queue(), job = queue.secure(dir)
        await wait(job, until: .review)
        XCTAssertEqual([job.total, job.done], [0, 0], "no frame count")
        _ = try items(job, [.email])
        job.finish()
        await wait(job, until: .secured(hidden: 1))
        let after = try await sound(dir.appendingPathComponent("audio.m4a")), package = try SecurePackage(dir)
        XCTAssertLessThan(loudness(after[0], 0.95, 2.05), 0.001)
        XCTAssertGreaterThan(loudness(after[0], 2.3, 3.8), 0.2)
        XCTAssertEqual(after[1], before[1])
        XCTAssertEqual(package.transcript[0].text, "Write to [email] today.")
        XCTAssertEqual(package.title, "Write to [email] today")
        try helper.validate(dir)
    }

    /// Nobody knows who said it, so it is silent on both tracks.
    func testAPhraseWithoutASpeakerIsMutedOnBothTracks() async throws {
        let dir = try await meeting(shared: false, me: [TranscriptSegment(start: 1, end: 2, text: "Write to \(Self.email) today.")], others: [])
        var transcript = try SecurePackage(dir).transcript
        transcript[0].speaker = nil
        try PackageWriter.writeJSON(transcript, dir, "transcript")
        let queue = queue(), job = queue.secure(dir)
        await wait(job, until: .review)
        job.finish()
        await wait(job, until: .secured(hidden: 1))
        let after = try await sound(dir.appendingPathComponent("audio.m4a"))
        for track in after {
            XCTAssertLessThan(loudness(track, 0.95, 2.05), 0.001)
            XCTAssertGreaterThan(loudness(track, 2.3, 3.8), 0.2)
        }
    }

    // MARK: Cancel and errors

    func testCancelLeavesEveryByte() async throws {
        let dir = try await recording(), queue = queue(), original = try contents(dir)
        // While checking.
        var job = queue.secure(dir)
        while job.done < 2 { try await Task.sleep(for: .milliseconds(5)) }
        job.cancel()
        XCTAssertEqual(job.state, .cancelled)
        XCTAssertEqual(try contents(dir), original)
        await job.task?.value
        XCTAssertEqual(job.state, .cancelled)
        // In the review, with a mark ticked off meanwhile.
        job = queue.secure(dir)
        await wait(job, until: .review)
        let progress = Data(#"{"marks":{"1":{"at":"2026-12-22T10:00:00Z","by":"claude","done":true}}}"#.utf8)
        try progress.write(to: dir.appendingPathComponent("progress.json"))
        job.cancel()
        var now = try contents(dir)
        XCTAssertEqual(now.removeValue(forKey: "progress.json"), progress)
        XCTAssertEqual(now, original)
        // While blurring, before the swap.
        job = queue.secure(dir)
        await wait(job, until: .review)
        job.finish()
        job.cancel()
        await wait(job, until: .cancelled)
        now = try contents(dir)
        now["progress.json"] = nil
        XCTAssertEqual(now, original)
        XCTAssertEqual(try hiddenFolders, [])
        XCTAssertEqual(queue.library.recordings.count, 1)
    }

    struct DiskFull: LocalizedError { var errorDescription: String? { "The disk is full." } }

    func testAFailureAtEachStepBeforeTheSwapLeavesTheOriginal() async throws {
        let dir = try await recording([Self.pages[0]]), queue = queue(), original = try contents(dir)
        var job = queue.secure(dir)
        for step in SecureWriter.Step.allCases where step != .delete {
            queue.before = { if $0 == step { throw DiskFull() } }
            await wait(job, until: .review)
            let email = try XCTUnwrap(job.items.first { $0.type == .email })
            if step == .pictures { job.tick(email.id, false) } else { XCTAssertFalse(email.isTicked, "Try Again keeps the choices") }
            job.finish()
            await job.task?.value
            XCTAssertEqual(job.state, .failed("The disk is full."), "\(step)")
            XCTAssertEqual(try contents(dir), original, "\(step)")
            XCTAssertEqual(try hiddenFolders, [], "\(step)")
            XCTAssertEqual(queue.library.recordings.count, 1)
            job.retry()
        }
        job.cancel()
        XCTAssertEqual(try contents(dir), original)

        // After the swap: not secured until the original is gone, and Try Again deletes just that.
        queue.before = { if $0 == .delete { throw DiskFull() } }
        job = queue.secure(dir)
        await wait(job, until: .review)
        job.finish()
        await job.task?.value
        guard case .failed(let why) = job.state else { return XCTFail("\(job.state)") }
        XCTAssertTrue(why.contains("still on this Mac"), why)
        XCTAssertEqual(try hiddenFolders.count, 1)
        job.retry()
        guard case .secured = job.state else { return XCTFail("\(job.state)") }
        XCTAssertEqual(try hiddenFolders, [])
        try helper.validate(dir)
    }

    /// The original goes only when the result is whole. Here it is damaged after it was written.
    func testADamagedResultNeverReplacesTheOriginal() async throws {
        let dir = try await recording([Page(from: 0, lines: [])]), queue = queue(), original = try contents(dir)
        let building = recordings.appendingPathComponent(".\(dir.lastPathComponent).securing", isDirectory: true)
        let short = try await media(Self.pages, Self.small, seconds: 3, tracks: 1), silent = try await media(Self.pages, Self.small, seconds: 4, tracks: 0)
        let small = try await media(Self.pages, CGSize(width: 640, height: 320), seconds: 4, tracks: 1)
        func replace(_ file: String, _ with: URL) -> @Sendable () throws -> Void {
            { try Data(contentsOf: with).write(to: building.appendingPathComponent(file)) }
        }
        func cut(_ file: String) -> @Sendable () throws -> Void {
            { let url = building.appendingPathComponent(file), data = try Data(contentsOf: url); try data.prefix(data.count / 2).write(to: url) }
        }
        func delete(_ file: String) -> @Sendable () throws -> Void { { try FileManager.default.removeItem(at: building.appendingPathComponent(file)) } }
        let damages: [(String, @Sendable () throws -> Void)] = [
            ("a key frame is missing", delete("frames/0001.jpg")), ("a still is cut off", cut("stills/2.jpg")), ("clicks are missing", delete("clicks.json")),
            ("no manifest", delete("manifest.json")), ("the transcript is cut off", cut("transcript.json")),
            ("the video is cut off", cut("video.mp4")), ("the video is shorter", replace("video.mp4", short)),
            ("no sound track", replace("video.mp4", silent)), ("the video is smaller", replace("video.mp4", small)),
        ]
        for (name, damage) in damages {
            queue.before = { if $0 == .check { try damage() } }
            let job = queue.secure(dir)
            await wait(job, until: .review)
            job.finish()
            await job.task?.value
            guard case .failed(let why) = job.state else { XCTFail("\(name): \(job.state)"); return }
            XCTAssertTrue(why.contains("The original is unchanged"), "\(name): \(why)")
            XCTAssertEqual(try contents(dir), original, name)
            XCTAssertEqual(try hiddenFolders, [], name)
        }
    }

    /// A real recording's video ended 47 ms before its sound. The writer shows the last picture up to there or not, as it happens.
    func testTheLastPictureMayStayUntilTheSoundEnds() {
        let old = SecureWriter.Length(file: 85.1675, tracks: [0...85.12, 0...85.1675])
        func isGood(_ file: Double, _ tracks: ClosedRange<Double>...) -> Bool { SecureWriter.hasLength(of: old, .init(file: file, tracks: tracks)) }
        XCTAssertTrue(isGood(85.1667, 0...85.12, 0...85.1667))
        XCTAssertTrue(isGood(85.1667, 0...85.1667, 0...85.1667))
        XCTAssertFalse(isGood(85.1667, 0...85.05, 0...85.1667), "the video stops early")
        XCTAssertFalse(isGood(85.1667, 0...85.1667, 0...85.1), "the sound stops early")
        XCTAssertFalse(isGood(85.1667, 0.1...85.12, 0...85.1667), "it starts late")
        XCTAssertFalse(isGood(85.3, 0...85.3, 0...85.1667), "it goes on after the end")
        XCTAssertFalse(isGood(85.1667, 0...85.12), "a track is missing")
    }

    /// A picture that can't be checked is an error, never a pass.
    func testAnUnreadablePictureIsAnError() async throws {
        let queue = queue(), dir = try await recording()
        let still = dir.appendingPathComponent("stills/1.jpg"), video = dir.appendingPathComponent("video.mp4")
        let whole = try Data(contentsOf: still), movie = try Data(contentsOf: video)
        for (url, broken) in [(still, Data()), (still, Data("no picture".utf8)), (still, whole.prefix(whole.count / 2)), (video, movie.prefix(movie.count / 3))] {
            let good = try Data(contentsOf: url)
            try broken.write(to: url)
            let original = try contents(dir), job = queue.secure(dir)
            await job.task?.value
            guard case .failed = job.state else { XCTFail("\(url.lastPathComponent), \(broken.count) bytes: \(job.state)"); continue }
            XCTAssertEqual(try contents(dir), original)
            try good.write(to: url)
        }
        try fm.removeItem(at: still)
        let job = queue.secure(dir)
        await job.task?.value
        XCTAssertEqual(job.state, .failed("stills/1.jpg can't be read, so it can't be checked."))
    }

    // MARK: Older recordings, own patterns, drawn areas

    /// Recordings made before 1 px per point: the video is smaller than the screen was, and stays so.
    func testAnOlder1280RecordingIsCheckedAndMarkedAsSmall() async throws {
        let size = CGSize(width: 1280, height: 720), dir = try await recording(size: CGSize(width: 1920, height: 1080), video: size, speech: [])
        let queue = queue(), job = queue.secure(dir)
        await wait(job, until: .review)
        XCTAssertTrue(job.isSmall)
        _ = try items(job, [.key, .env, .email])
        job.finish()
        await wait(job, until: .secured(hidden: 3))
        let after = try SecurePackage(dir), image = try await frame(after.media, at: 3), again = try await foundAgain(dir)
        XCTAssertEqual([image.width, image.height], [1280, 720])
        XCTAssertLessThan(spread(image, Self.place(5, 7, Self.key.count, size)), 10)
        XCTAssertGreaterThan(spread(image, Self.place(0, 0, 40, size)), 30, "the code beside it is there")
        XCTAssertEqual(again, [])
        try helper.validate(dir)
    }

    /// Only the types asked for are looked for. A drawn area hides from its start to its end, though the video has no frame at
    /// either time, and in the stills of that time.
    func testOwnPatternsDrawnAreasAndSolidBoxes() async throws {
        let options = SecureOptions(types: [.custom], custom: [try NSRegularExpression(pattern: "9f2c1e7ab04d5566")], cover: .solid)
        let dir = try await recording(speech: []), queue = queue(), job = queue.secure(dir, options: options)
        await wait(job, until: .review)
        _ = try items(job, [.custom])
        var area = SecureArea(rect: Self.place(1, 2, 24), start: 0, end: 4)
        job.add(area)
        let second = SecureArea(rect: Self.emailPlace, start: 0, end: 4)
        job.add(second)
        (area.start, area.end) = (2.2, 3)
        job.update(area)
        job.removeArea(second.id)
        XCTAssertEqual(job.selected, 2)
        job.finish()
        await wait(job, until: .secured(hidden: 2))
        let after = try SecurePackage(dir), own = Self.place(2, 13, 16)
        XCTAssertEqual(after.recording?.redactions, [.init(type: "custom", count: 1), .init(type: "area", count: 1)])
        for (t, isHidden) in [(0.5, false), (2, false), (2.3, true), (2.9, true), (3.1, false), (3.9, false)] {
            let image = try await frame(after.media, at: t)
            XCTAssertEqual(spread(image, area.rect) < 3, isHidden, "\(t)")
            XCTAssertLessThan(spread(image, own), 3, "\(t)")
            XCTAssertGreaterThan(spread(image, Self.emailPlace), 30, "\(t)")
        }
        let during = try SecureCheck.load(dir.appendingPathComponent("stills/1.jpg"), "1"), later = try SecureCheck.load(dir.appendingPathComponent("stills/2.jpg"), "2")
        XCTAssertLessThan(spread(during, area.rect), 5, "the mark at 2.5 s")
        XCTAssertGreaterThan(spread(later, area.rect), 30, "the mark at 3.2 s")
    }

    /// From Settings › Privacy to the hidden files: an own pattern, on screen and spoken, under a box of one colour everywhere.
    func testASavedPatternAndSolidBoxAreUsedToTheEnd() async throws {
        let suite = root.appendingPathComponent("preferences").path, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PrivacySettings(off: [.email], patterns: [.init(pattern: "ACME-[0-9]{6}", name: "Customer ID")], cover: .solid)
        defaults.set(settings.rawValue, forKey: Prefs.privacy)
        let customer = "ACME-" + "204951", line = Self.plain + ["  customer: \"\(customer)\",", "", "  author: \"\(Self.email)\","]
        let dir = try await recording([Page(from: 0, lines: line)], speech: [.init(start: 0, end: 1.2, text: "The customer is \(customer) again."),
                                                                            .init(start: 1.5, end: 2.4, text: "Write to \(Self.email).")])
        let queue = queue(), job = queue.secure(dir, options: .saved(defaults))
        await wait(job, until: .review)
        let item = try XCTUnwrap(items(job, [.custom])[.custom])
        XCTAssertEqual(item.masked, SensitiveText.mask(customer))
        XCTAssertFalse(item.masked.contains(customer.suffix(6)))
        XCTAssertFalse(item.covers.isEmpty)
        job.finish()
        await wait(job, until: .secured(hidden: 1))

        let after = try SecurePackage(dir)
        XCTAssertEqual(after.recording?.redactions, [.init(type: "custom", count: 1)])
        XCTAssertEqual(after.transcript.map(\.text), ["The customer is [hidden] again.", "Write to \(Self.email)."])
        for (file, data) in try contents(dir) { XCTAssertNil(data.range(of: Data(customer.utf8)), file) }
        // One colour: no text and no blurred trace of it. The address below it, switched off, is still there.
        let place = Self.place(3, 13, customer.count), address = Self.place(5, 11, Self.email.count)
        var pictures = [("video", try await frame(after.media, at: 0.5)), ("video", try await frame(after.media, at: 3.5))]
        XCTAssertFalse(after.frames.isEmpty)
        XCTAssertEqual(after.marks.count, 2)
        for file in after.frames.map(\.file) + after.marks.map(\.still) { pictures.append((file, try SecureCheck.load(dir.appendingPathComponent(file), file))) }
        for (name, image) in pictures {
            XCTAssertLessThan(spread(image, place), 1.5, name)
            XCTAssertGreaterThan(spread(image, address), 30, name)
        }

        let again = queue.secure(dir, options: .saved(defaults))
        await wait(again, until: .review)
        XCTAssertTrue(again.items.isEmpty, "Check Again finds nothing")
        again.cancel()
        // The settings are as they were, and nothing found is among anybody's preferences.
        XCTAssertEqual(defaults.persistentDomain(forName: suite)?.keys.sorted(), [Prefs.privacy])
        XCTAssertEqual(defaults.string(forKey: Prefs.privacy), settings.rawValue)
        let saved = "\(UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:])"
        for value in [customer, item.masked] { XCTAssertFalse(saved.contains(value), "a found value in the preferences") }
        try helper.validate(dir)
    }

    /// A pattern that never ends stops the check with its name; the recording is back as it was, and Claude can open it again.
    func testASlowPatternFailsTheCheckAndLeavesTheOriginal() async throws {
        let dir = try await recording(speech: [.init(start: 0, end: 1, text: String(repeating: "a", count: 60) + "!")])
        let before = try contents(dir), queue = queue()
        let job = queue.secure(dir, options: SecureOptions(custom: [try NSRegularExpression(pattern: "(a+)+$")]))
        while job.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(job.state, .failed(SecureError.slowPattern("(a+)+$").localizedDescription))
        XCTAssertFalse(job.isLocked)
        XCTAssertEqual(try contents(dir), before)
        // On screen it is the pattern's fault too, not the picture's.
        do {
            _ = try await SecureCheck.run(SecurePackage(dir), SecureOptions(), read: { _, _ in throw SecureError.slowPattern("(a+)+$") }) { _ in }
            XCTFail("no error")
        } catch { XCTAssertEqual(error as? SecureError, .slowPattern("(a+)+$")) }
    }

    /// B-053: a size Core Image's blur came out empty for, in the video and the stills.
    func testACoverOfAnySizeHidesInTheVideoAndTheStills() async throws {
        let size = CGSize(width: 1728, height: 1084), rect = CGRect(x: 84.2 / 1728, y: 1 - 42.8 / 1084, width: 251.6 / 1728, height: 27.6 / 1084)
        let lines = Array(repeating: "const maxTokens = 4096; const maxTokens = 4096;", count: 44)
        let dir = try await recording([Page(from: 0, lines: lines)], size: size, speech: []), queue = queue(), job = queue.secure(dir)
        let old = try await frame(dir.appendingPathComponent("video.mp4"), at: 1)
        await wait(job, until: .review)
        for item in job.items { job.tick(item.id, false) }
        job.add(SecureArea(rect: rect, start: 0, end: .infinity))
        job.finish()
        await wait(job, until: .secured(hidden: 1))
        let new = try await frame(dir.appendingPathComponent("video.mp4"), at: 1), still = try SecureCheck.load(dir.appendingPathComponent("stills/1.jpg"), "1")
        XCTAssertGreaterThan(spread(old, rect), 30)
        XCTAssertLessThan(spread(new, rect), 10)
        XCTAssertLessThan(spread(still, rect), 10)
    }

    // MARK: Crashes and a full disk

    /// The library as it is on the disk just before each step is what a crash there leaves. The next launch makes it whole.
    func testACrashAtAnyStepLeavesOneWholeRecording() async throws {
        let dir = try await recording(), queue = queue(), original = try contents(dir), id = dir.lastPathComponent
        let library = recordings, crashes = root.appendingPathComponent("crashes", isDirectory: true)
        try fm.createDirectory(at: crashes, withIntermediateDirectories: true)
        queue.before = { try FileManager.default.copyItem(at: library, to: crashes.appendingPathComponent("\($0)")) }
        let job = queue.secure(dir)
        await wait(job, until: .review)
        job.finish()
        await wait(job, until: .secured(hidden: 4))
        let secured = try contents(dir)
        for step in SecureWriter.Step.allCases {
            let crashed = crashes.appendingPathComponent("\(step)", isDirectory: true)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: crashed.path).count, step == .pictures ? 1 : 2, "\(step): what the crash leaves")
            SecureFolder.recover(in: crashed)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: crashed.path), [id], "\(step)")
            XCTAssertEqual(try contents(crashed.appendingPathComponent(id)), step == .delete ? secured : original, "\(step)")
        }
    }

    /// A real full disk, on a small disk image. Opt-in: it mounts a volume.
    func testAFullDiskLeavesTheOriginal() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RECORDER_FULL_DISK"] == "1", "set RECORDER_FULL_DISK=1")
        let made = try await recording(), image = root.appendingPathComponent("small.dmg").path, volume = root.appendingPathComponent("volume", isDirectory: true)
        func hdiutil(_ arguments: String...) throws {
            let p = try Process.run(URL(fileURLWithPath: "/usr/bin/hdiutil"), arguments: arguments)
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0, arguments[0])
        }
        try hdiutil("create", "-quiet", "-size", "20m", "-fs", "APFS", "-volname", "RecorderFullDisk", image)
        try hdiutil("attach", "-quiet", "-nobrowse", "-mountpoint", volume.path, image)
        defer { try? hdiutil("detach", "-quiet", "-force", volume.path) }
        let library = volume.appendingPathComponent("recordings", isDirectory: true), dir = library.appendingPathComponent(made.lastPathComponent)
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        try fm.copyItem(at: made, to: dir)
        let original = try contents(dir), queue = SecureQueue(library: Library(root: library)), job = queue.secure(dir)
        await wait(job, until: .review)
        // Fill it to the last block.
        let filler = volume.appendingPathComponent("filler")
        fm.createFile(atPath: filler.path, contents: nil)
        let handle = try FileHandle(forWritingTo: filler)
        for size in [1 << 20, 1 << 14, 1 << 12] { while (try? handle.write(contentsOf: Data(repeating: 1, count: size))) != nil {} }
        try handle.close()
        job.finish()
        await job.task?.value
        guard case .failed(let why) = job.state else { return XCTFail("\(job.state)") }
        XCTAssertFalse(why.isEmpty)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: library.path), [dir.lastPathComponent], why)
        let left = try contents(dir)
        if left != original {
            // No room even for the manifest: the card says so, and the next launch puts it back.
            XCTAssertTrue(why.contains("put back"), why)
            try fm.removeItem(at: filler)
            SecureFolder.recover(in: library)
        }
        XCTAssertEqual(try contents(dir), original)
    }

    // MARK: Queue

    func testASecondOneWaitsForTheCheckNotForTheReview() async throws {
        let first = try await recording(), second = try await recording([Page(from: 0, lines: Self.plain)], speech: []), third = try await recording()
        let queue = queue(), a = queue.secure(first), b = queue.secure(second), c = queue.secure(third), untouched = try contents(third)
        XCTAssertTrue(queue.secure(first) === a, "pressed twice")
        XCTAssertEqual(try Manifest.load(from: second).status, .processing, "Claude can't open the waiting one")
        while a.done < 1 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual([b.state, c.state], [.waiting, .waiting])
        c.cancel()
        XCTAssertEqual(try Manifest.load(from: third).status, .ready)
        XCTAssertNotEqual(try contents(third), untouched)
        await wait(b, until: .review)
        XCTAssertEqual(a.state, .review, "still in its review")
        XCTAssertEqual(b.items.map(\.type), [.email], "in the mark's label")
        XCTAssertEqual(c.state, .cancelled)
        XCTAssertTrue(queue.job(first.lastPathComponent) === a)
    }
}

extension SmallTextMeasurement {
    static func load(_ url: URL, or data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }
}
