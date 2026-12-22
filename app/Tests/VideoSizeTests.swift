@preconcurrency import AVFoundation
import XCTest
@testable import Recorder

/// 047: the video is saved at 1 px per point (long side ≤ 2560); what Claude gets, key frames and stills, stays `frameSize`.
extension ProcessingTests {
    @MainActor
    private func video(_ width: Double, _ height: Double, meeting: CaptureTarget.Meeting? = nil) -> [Int] {
        let config = RecordingSession.configuration(for: CaptureTarget(mode: .screen, displayID: 1, rect: CGRect(x: 0, y: 0, width: width, height: height),
                                                                       meeting: meeting))
        return [config.width, config.height]
    }

    @MainActor
    func testVideoIsOnePixelPerPointUpTo2560() {
        XCTAssertEqual(video(760, 560), [760, 560], "never enlarged")
        XCTAssertEqual(video(1440, 900), [1440, 900])
        XCTAssertEqual(video(1728, 1117), [1728, 1118], "even")
        XCTAssertEqual(video(2560, 1440), [2560, 1440])
        XCTAssertEqual(video(3440, 1440), [2560, 1072])
        XCTAssertEqual(video(1440, 3440), [1072, 2560], "a tall one")
        XCTAssertEqual(video(2560, 1440, meeting: .init()), [2560, 1440], "a meeting's too")
    }

    @MainActor
    func testManifestKeepsTheKeyFrameSize() {
        let target = CaptureTarget(mode: .screen, displayID: 1, rect: CGRect(x: 0, y: 0, width: 2560, height: 1440), meeting: .init())
        let m = RecordingSession.meetingManifest(id: "01TEST", start: .now, elapsed: 1, target: target, globalRect: target.rect, displayScale: 1,
                                                 transcription: .init(model: "m", language: "en"))
        XCTAssertEqual(m.capture.frameSize, .init(width: 1280, height: 720))
    }

    /// A drawn screen of `points`, `size` px: light, then dark after 1.5 s, with fine lines that a picture's scaling changes.
    private func makeVideo(_ points: CGSize, _ size: CGSize) async throws -> URL {
        func screen(dark: Bool) throws -> CVPixelBuffer {
            let ctx = SmallTextMeasurement.context(size)
            ctx.scaleBy(x: size.width / points.width, y: size.height / points.height)
            ctx.setFillColor(gray: dark ? 0.1 : 1, alpha: 1)
            ctx.fill(CGRect(origin: .zero, size: points))
            ctx.setFillColor(gray: dark ? 0.8 : 0.2, alpha: 1)
            for y in stride(from: 20, to: points.height / 2, by: 7) { ctx.fill(CGRect(x: 40, y: y, width: points.width / (dark ? 2 : 3), height: 1)) }
            return try SmallTextMeasurement.pixels(ctx.makeImage()!)
        }
        let url = root.appendingPathComponent("\(UUID().uuidString).mp4")
        let light = try screen(dark: false), dark = try screen(dark: true)
        try await SmallTextMeasurement.encode(to: url, size: size, frames: 120) { $0 < 45 ? light : dark }
        return url
    }

    private func pixelSize(_ url: URL) throws -> CGSize {
        let image = try SmallTextMeasurement.load(url)
        return CGSize(width: image.width, height: image.height)
    }

    /// The package of a recording of `points` whose video is `size` px, with a click and a drawing mark.
    private func package(_ points: CGSize, video size: CGSize) async throws -> URL {
        let (dir, _) = try makePartial(video: try await makeVideo(points, size))
        let frame = TokenEstimator.frameSize(for: points), click = Click(t: 2.5, x: points.width / 2, y: 100, button: .left)
        var manifest = try Manifest.load(from: dir)
        manifest.capture.rect = .init(x: 0, y: 0, width: points.width, height: points.height)
        manifest.capture.frameSize = .init(width: Int(frame.width), height: Int(frame.height))
        try PackageWriter.writeJSON(manifest, dir, "manifest")
        try PackageWriter.writeJSON([click], dir, "clicks")
        let marks = await MainActor.run {
            let marks = RecordingMarks()
            marks.click(click, onOwnWindow: false)
            marks.addDrawing([CGPoint(x: 100, y: 200), CGPoint(x: points.width - 100, y: 200)], t: 3.2)
            return marks.marks
        }
        return try await PackageWriter.process(partial: dir, marks: marks, transcribe: { _, _ in [TranscriptSegment(start: 0, end: 1, text: "Two words")] })
    }

    /// The larger video gives the same package as one of `frameSize` px, which every recording had before (and an old
    /// `.partial` folder still has): the same frames, each picture exactly `frameSize`, the same token estimate.
    func testLargerVideoGivesTheSamePictures() async throws {
        for (points, size) in [(CGSize(width: 2560, height: 1440), CGSize(width: 2560, height: 1440)),
                               (CGSize(width: 1728, height: 1117), CGSize(width: 1728, height: 1118)),
                               (CGSize(width: 1440, height: 3440), CGSize(width: 1072, height: 2560))] {
            let frame = TokenEstimator.frameSize(for: points)
            let large = try await package(points, video: size), before = try await package(points, video: frame)
            let a = try RecordingPackage.load(from: large), b = try RecordingPackage.load(from: before)
            XCTAssertEqual(a.frames.map(\.reason), [.interval, .scene, .click], "\(points)")
            XCTAssertEqual(a.frames, b.frames)
            XCTAssertEqual(a.marks.count, 2)
            for file in a.frames.map(\.file) + a.marks.map(\.still) {
                XCTAssertEqual(try pixelSize(large.appendingPathComponent(file)), frame, "\(file) of \(points)")
                XCTAssertEqual(try pixelSize(before.appendingPathComponent(file)), frame, "\(file) of \(points), before")
            }
            XCTAssertEqual(a.manifest.tokenEstimate, Int((5 * frame.width * frame.height / 750 + 9.0 / 4).rounded()))
            XCTAssertEqual(a.manifest.tokenEstimate, b.manifest.tokenEstimate)
            // The marks are drawn at the still's size: the ring at the click, as wide as before.
            let still = try SmallTextMeasurement.load(large.appendingPathComponent("stills/1.jpg")), px = frame.width / points.width
            let pixels = StillMarkerTests(), ring = Int(points.width / 2 * px + StillMarker.ring(frame.width) / 2)
            XCTAssertTrue(pixels.isOrange(pixels.rgb(still, ring, Int(100 * px))), "ring of \(points)")
            try validate(large)
        }
    }

    func testMeetingFramesAreFrameSizeToo() async throws {
        let points = CGSize(width: 2560, height: 1440)
        let (dir, _) = try await makeMeetingPartial(shared: true)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("video.mp4"))
        try FileManager.default.moveItem(at: try await makeVideo(points, points), to: dir.appendingPathComponent("video.mp4"))
        var manifest = try MeetingManifest.load(from: dir)
        manifest.capture.rect = .init(x: 0, y: 0, width: points.width, height: points.height)
        manifest.capture.frameSize = .init(width: 1280, height: 720)
        try PackageWriter.writeJSON(manifest, dir, "manifest")
        let final = try await MeetingProcessor.process(partial: dir, transcribe: { _, _ in [[], []] })
        for file in ["frames/0001.jpg", "frames/0002.jpg"] {
            XCTAssertEqual(try pixelSize(final.appendingPathComponent(file)), CGSize(width: 1280, height: 720))
        }
        XCTAssertEqual(try MeetingManifest.load(from: final).tokenEstimate, 2 * 1280 * 720 / 750 + 1) // 2457.6
        try validate(final)
    }

    /// A capture that already fits isn't redrawn: its key frame is the video's own picture, byte for byte.
    func testSmallCaptureIsUnchanged() async throws {
        let (dir, _) = try makePartial()
        let final = try await PackageWriter.process(partial: dir, transcribe: { _, _ in [] })
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: final.appendingPathComponent("video.mp4")))
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        let own = root.appendingPathComponent("own.jpg")
        try KeyFrames.writeJPEG(try await generator.image(at: .zero).image, to: own)
        XCTAssertEqual(try pixelSize(own), CGSize(width: 760, height: 560))
        XCTAssertEqual(try Data(contentsOf: final.appendingPathComponent("frames/0001.jpg")), try Data(contentsOf: own))
    }
}
