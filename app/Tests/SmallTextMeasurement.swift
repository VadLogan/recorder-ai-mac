@preconcurrency import AVFoundation
import CoreText
import Vision
import XCTest
@testable import Recorder

/// 047, tasks 1 and 3: how much of what `SensitiveText` looks for does Vision still read in a frame scaled to 1280 px, and in
/// one at 1 px per point, as the video is saved now? And how large do videos of both sizes get (sizes.md)?
/// Opt-in, takes minutes, writes report.md, misses.txt and the frames:
///   TEST_RUNNER_RECORDER_OCR_OUT=/tmp/ocr scripts/rebuild.sh test -only-testing:RecorderTests/SmallTextMeasurement
/// The frames are drawn, not recorded. Every secret in them is made up.
final class SmallTextMeasurement: XCTestCase {
    static let custom = [try! NSRegularExpression(pattern: "ACME-\\d{6}")]
    static let types: [SensitiveType] = [.key, .env, .password, .email, .phone, .card, .custom]

    struct Scene: Sendable, Hashable {
        var terminal: Bool, dark: Bool, width: Int, points: Int, seed: UInt64
        var screen: CGSize { CGSize(width: width, height: [1440: 900, 1728: 1117][width] ?? 1440) }
        var name: String { "\(terminal ? "terminal" : "editor")-\(dark ? "dark" : "light")-\(width)-\(points)pt-\(seed)" }
    }

    /// `jpeg` and `video` are 1280 px wide, `point` is 1 px per point (`TokenEstimator.videoSize`), `native` 2 px per point.
    enum Source: String, CaseIterable, Sendable {
        case jpeg = "JPEG", video = "H.264 + JPEG", point = "1 px per point, H.264 + JPEG", native = "before scaling"
    }

    /// How a frame is read: whole or in 2 × 2 tiles that overlap by a fifth of the frame, enlarged; or both together.
    enum Pass: String, CaseIterable, Sendable {
        case x1 = "×1", x2 = "×2", x3 = "×3", tiles1 = "tiles ×1", tiles2 = "tiles ×2", tiles3 = "tiles ×3", both = "whole ×1 + tiles ×2"
        /// What Vision is run on.
        var parts: [(tiles: Bool, upscale: Int)] {
            switch self {
            case .x1: [(false, 1)]
            case .x2: [(false, 2)]
            case .x3: [(false, 3)]
            case .tiles1: [(true, 1)]
            case .tiles2: [(true, 2)]
            case .tiles3: [(true, 3)]
            case .both: Self.x1.parts + Self.tiles2.parts
            }
        }
    }

    static func passes(_ source: Source) -> [Pass] {
        switch source {
        case .jpeg: [.x1, .x2, .x3]
        case .video: Pass.allCases
        case .point: [.x1, .tiles2, .both]
        case .native: [.x1, .tiles1]
        }
    }

    /// A planted value and where it is, 0…1 from the top left.
    struct Planted: Sendable {
        var type: SensitiveType; var rect: CGRect
        /// Runs off the screen's right edge: not scored, and finding its visible part isn't a false positive.
        var isCut: Bool { rect.maxX > 1 }
    }

    static let widths = [1440, 1728, 2560]

    struct Result: Sendable {
        var scene: Scene, source: Source, pass: Pass
        var hidden: [SensitiveType: Int] = [:], partly = 0, planted: [SensitiveType: Int] = [:], falsePositives = 0
        var misses: [String] = []
    }

    func testMeasure() async throws {
        guard let out = ProcessInfo.processInfo.environment["RECORDER_OCR_OUT"] else { throw XCTSkip("RECORDER_OCR_OUT not set") }
        let dir = URL(fileURLWithPath: out, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var scenes: [Scene] = []
        // 1728 last: the others keep the seeds they were first measured with.
        for width in [1440, 2560, 1728] { for points in 11...14 { for terminal in [false, true] { for dark in [true, false] {
            scenes.append(Scene(terminal: terminal, dark: dark, width: width, points: points, seed: UInt64(scenes.count + 1)))
        } } } }

        // Accuracy: eight scenes at a time. The times are taken apart, one frame at a time.
        var results: [Result] = []
        try await withThrowingTaskGroup(of: [Result].self) { group in
            var next = scenes.makeIterator()
            for _ in 0..<8 { if let scene = next.next() { group.addTask { try await Self.measure(scene, dir: dir) } } }
            while let part = try await group.next() {
                results += part
                if let scene = next.next() { group.addTask { try await Self.measure(scene, dir: dir) } }
            }
        }
        let cut = Self.widths.map { width in
            "\(scenes.filter { $0.width == width }.flatMap { Self.draw($0).planted }.filter(\.isCut).count) at \(width) pt"
        }
        let report = try Self.report(results) + Self.times(scenes, dir: dir)
            + "\nValues cut off at the screen's right edge, left out: \(cut.joined(separator: ", "))\n"
        try report.write(to: dir.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
        try results.sorted { "\($0.scene.name)\($0.source)\($0.pass)" < "\($1.scene.name)\($1.source)\($1.pass)" }
            .map { "## \($0.scene.name) \($0.source.rawValue) \($0.pass.rawValue)\n" + $0.misses.joined(separator: "\n") }
            .joined(separator: "\n").write(to: dir.appendingPathComponent("misses.txt"), atomically: true, encoding: .utf8)
        print(report)
    }

    // MARK: One scene

    static func measure(_ scene: Scene, dir: URL) async throws -> [Result] {
        let (full, planted) = draw(scene)
        // ScreenCaptureKit doesn't say how it scales; RECORDER_OCR_ROUGH=1 tries a cheaper filter.
        let rough = ProcessInfo.processInfo.environment["RECORDER_OCR_ROUGH"] != nil
        let small = scaled(full, to: TokenEstimator.frameSize(for: scene.screen), rough ? .low : .high)
        let jpeg = dir.appendingPathComponent("\(scene.name).jpg"), video = dir.appendingPathComponent("\(scene.name)-video.jpg")
        let native = dir.appendingPathComponent("\(scene.name)-native.jpg"), point = dir.appendingPathComponent("\(scene.name)-point.jpg")
        try KeyFrames.writeJPEG(small, to: jpeg)
        try KeyFrames.writeJPEG(try await throughVideo(small, scene: scene, dir: dir), to: video)
        let larger = scaled(full, to: TokenEstimator.videoSize(for: scene.screen), rough ? .low : .high)
        try KeyFrames.writeJPEG(try await throughVideo(larger, scene: scene, dir: dir), to: point)
        try KeyFrames.writeJPEG(full, to: native)
        var results: [Result] = []
        for (source, file) in [(Source.jpeg, jpeg), (.video, video), (.point, point), (.native, native)] {
            var reads: [Pass: [Read]] = [:]
            for pass in passes(source) {
                reads[pass] = pass == .both ? reads[.x1]! + reads[.tiles2]! : try recognize(load(file), pass)
                results.append(score(reads[pass]!, planted, Result(scene: scene, source: source, pass: pass)))
            }
        }
        return results
    }

    static func load(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }

    static func scaled(_ image: CGImage, to size: CGSize, _ quality: CGInterpolationQuality = .high) -> CGImage {
        let ctx = context(size)
        ctx.interpolationQuality = quality
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        return ctx.makeImage()!
    }

    static func context(_ size: CGSize) -> CGContext {
        CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    }

    struct Read { var text: String; var rect: CGRect; var matches: [(type: SensitiveType, rect: CGRect)] }

    static func recognize(_ image: CGImage, _ pass: Pass) throws -> [Read] {
        let width = Double(image.width), height = Double(image.height)
        return try pass.parts.flatMap { part in
            let tiles = part.tiles
                ? [(0, 0), (0.4, 0), (0, 0.4), (0.4, 0.4)].map { CGRect(x: $0.0 * width, y: $0.1 * height, width: 0.6 * width, height: 0.6 * height).integral }
                : [CGRect(x: 0, y: 0, width: width, height: height)]
            return try tiles.flatMap { tile in
                func whole(_ r: CGRect) -> CGRect {
                    CGRect(x: (tile.minX + r.minX * tile.width) / width, y: (tile.minY + r.minY * tile.height) / height,
                           width: r.width * tile.width / width, height: r.height * tile.height / height)
                }
                return try recognize(image.cropping(to: tile)!, upscale: part.upscale).map { read in
                    Read(text: read.text, rect: whole(read.rect), matches: read.matches.map { ($0.type, whole($0.rect)) })
                }
            }
        }
    }

    static func recognize(_ image: CGImage, upscale: Int) throws -> [Read] {
        let input = upscale == 1 ? image : scaled(image, to: CGSize(width: image.width * upscale, height: image.height * upscale))
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: input).perform([request])
        func flipped(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height) }
        return (request.results ?? []).compactMap { line in
            guard let best = line.topCandidates(1).first else { return nil }
            let matches = SensitiveText.find(in: best.string, custom: custom).compactMap { match -> (SensitiveType, CGRect)? in
                (try? best.boundingBox(for: match.range)).map { (match.type, flipped($0.boundingBox)) }
            }
            return Read(text: best.string, rect: flipped(line.boundingBox), matches: matches)
        }
    }

    /// Hidden: boxes of any type, with a margin of half their height, cover at least 90% of the value's width.
    static func score(_ reads: [Read], _ planted: [Planted], _ start: Result) -> Result {
        var result = start
        let aspect = start.scene.screen.height / start.scene.screen.width
        let boxes = reads.flatMap(\.matches).map { ($0.type, $0.rect.insetBy(dx: -$0.rect.height * aspect / 2, dy: 0)) }
        func same(_ a: CGRect, _ b: CGRect) -> Bool { a.minY < b.midY && b.midY < a.maxY && a.intersects(b) }
        for item in planted where !item.isCut {
            result.planted[item.type, default: 0] += 1
            let steps = 200
            let covered = (0..<steps).filter { step in
                let x = item.rect.minX + item.rect.width * (Double(step) + 0.5) / Double(steps)
                return boxes.contains { same($0.1, item.rect) && $0.1.minX <= x && x <= $0.1.maxX }
            }.count
            if Double(covered) >= 0.9 * Double(steps) { result.hidden[item.type, default: 0] += 1; continue }
            if covered > 0 { result.partly += 1 }
            let line = reads.filter { same($0.rect, item.rect) }.map(\.text).joined(separator: " | ")
            result.misses.append("\(item.type.rawValue) \(covered / 2)%: \(line)")
        }
        var seen: [CGRect] = [] // tiles overlap: the same text is counted once
        for (type, box) in boxes where !planted.contains(where: { same(box, $0.rect) }) && !seen.contains(where: { same($0, box) }) {
            seen.append(box)
            result.falsePositives += 1
            result.misses.append("false \(type.rawValue): " + reads.filter { same($0.rect, box) }.map(\.text).joined(separator: " | "))
        }
        return result
    }

    /// As a meeting's writer encodes it (`MeetingWriter`), read 0.3 s after the text appears, like a click's key frame.
    static func throughVideo(_ image: CGImage, scene: Scene, dir: URL) async throws -> CGImage {
        let url = dir.appendingPathComponent("\(scene.name).mp4")
        try? FileManager.default.removeItem(at: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var blank = scene
        blank.seed += 1000
        let size = CGSize(width: image.width, height: image.height)
        let before = try pixels(scaled(draw(blank).image, to: size)), after = try pixels(image)
        try await encode(to: url, size: size, frames: 60) { $0 < 30 ? before : after }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        return try await generator.image(at: CMTime(seconds: 1.3, preferredTimescale: 600)).image
    }

    /// H.264 with `MeetingWriter`'s settings, 30 frames a second. `picture` gives frame n, or nil when nothing changed on
    /// screen (ScreenCaptureKit sends no frame then).
    static func encode(to url: URL, size: CGSize, frames: Int, picture: (Int) throws -> CVPixelBuffer?) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
        ])
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<frames {
            guard let buffer = try picture(frame) else { continue }
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)) else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: 30))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    static func pixels(_ image: CGImage) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { throw CocoaError(.fileWriteUnknown) }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        ctx?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }

    // MARK: File size

    /// Drawn pages through `encode`: `editing` puts the next page on screen line by line, ten changes a second; `scrolling`
    /// moves the whole picture on every frame. No sound. SCRecordingOutput's own bit rate isn't known, so these compare sizes only.
    func testFileSize() async throws {
        guard let out = ProcessInfo.processInfo.environment["RECORDER_OCR_OUT"] else { throw XCTSkip("RECORDER_OCR_OUT not set") }
        let dir = URL(fileURLWithPath: out, isDirectory: true), seconds = 30
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var text = "| Screen | content | before | MB a minute | now | MB a minute | times |\n|---|---|---|---|---|---|---|\n"
        for width in Self.widths { for scrolling in [false, true] {
            let scenes = (0...seconds / 5).map { Scene(terminal: $0 % 2 == 1, dark: true, width: width, points: 13, seed: UInt64(9000 + $0)) }
            var cells: [String] = [], sizes: [Double] = []
            for size in [TokenEstimator.frameSize(for: scenes[0].screen), TokenEstimator.videoSize(for: scenes[0].screen)] {
                let pages = scenes.map { Self.scaled(Self.draw($0).image, to: size) }, ctx = Self.context(size)
                let url = dir.appendingPathComponent("size-\(width)-\(Int(size.width))-\(scrolling ? "scrolling" : "editing").mp4")
                try? FileManager.default.removeItem(at: url)
                try await Self.encode(to: url, size: size, frames: seconds * 30) { frame in
                    if scrolling {
                        let y = (Double(frame * 4) * size.height / scenes[0].screen.height).truncatingRemainder(dividingBy: size.height)
                        ctx.draw(pages[0], in: CGRect(x: 0, y: y, width: size.width, height: size.height))
                        ctx.draw(pages[1], in: CGRect(x: 0, y: y - size.height, width: size.width, height: size.height))
                    } else {
                        guard frame % 3 == 0 else { return nil }
                        let page = frame / 150, shown = size.height * Double(frame % 150) / 150
                        ctx.draw(pages[page], in: CGRect(origin: .zero, size: size))
                        ctx.saveGState()
                        ctx.clip(to: CGRect(x: 0, y: size.height - shown, width: size.width, height: shown))
                        ctx.draw(pages[page + 1], in: CGRect(origin: .zero, size: size))
                        ctx.restoreGState()
                    }
                    return try Self.pixels(ctx.makeImage()!)
                }
                let mb = Double(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) / 1e6 * 60 / Double(seconds)
                sizes.append(mb)
                cells.append("\(Int(size.width)) × \(Int(size.height)) | " + String(format: "%.1f", mb))
            }
            text += "| \(width) pt | \(scrolling ? "scrolling" : "editing") | \(cells.joined(separator: " | ")) | \(String(format: "%.1f", sizes[1] / sizes[0])) |\n"
        } }
        try text.write(to: dir.appendingPathComponent("sizes.md"), atomically: true, encoding: .utf8)
        print(text)
    }

    // MARK: Report

    static func report(_ results: [Result]) -> String {
        func row(_ name: String, _ part: [Result]) -> String {
            var hidden = 0, planted = 0
            let cells = types.map { type in
                let h = part.reduce(0) { $0 + ($1.hidden[type] ?? 0) }, p = part.reduce(0) { $0 + ($1.planted[type] ?? 0) }
                hidden += h; planted += p
                return "\(h)/\(p)"
            }
            let share = planted == 0 ? 0 : 100 * hidden / planted
            return "| \(name) | **\(hidden)/\(planted) (\(share)%)** | \(cells.joined(separator: " | ")) | "
                + "\(part.reduce(0) { $0 + $1.partly }) | \(part.reduce(0) { $0 + $1.falsePositives }) |\n"
        }
        let head = "| Total | " + types.map(\.rawValue).joined(separator: " | ") + " | partly | false |\n|" + String(repeating: "---|", count: 11) + "\n"
        var text = ""
        let runs = Source.allCases.flatMap { source in passes(source).map { (source, $0) } }
        for width in widths {
            text += "\n### \(width) pt screen\n\n| Text · source · pass " + head
            for (source, pass) in runs {
                let run = results.filter { $0.scene.width == width && $0.source == source && $0.pass == pass }
                for points in 11...14 { text += row("\(points) pt · \(source.rawValue) · \(pass.rawValue)", run.filter { $0.scene.points == points }) }
                text += row("all · \(source.rawValue) · \(pass.rawValue)", run)
            }
        }
        text += "\n### By app and theme, H.264 + JPEG\n\n| Scene " + head
        for pass in [Pass.x1, .both] { for terminal in [false, true] { for dark in [true, false] {
            text += row("\(terminal ? "terminal" : "editor") · \(dark ? "dark" : "light") · \(pass.rawValue)",
                        results.filter { $0.source == .video && $0.pass == pass && $0.scene.terminal == terminal && $0.scene.dark == dark })
        } } }
        return text
    }

    /// Median seconds for reading, upscaling, recognizing and matching one frame, with nothing else running here.
    static func times(_ scenes: [Scene], dir: URL) throws -> String {
        var text = "\n### Seconds per frame\n\n| Frame | pass | median | slowest |\n|---|---|---|---|\n"
        for width in widths {
            let some = scenes.filter { $0.width == width && $0.points != 12 && $0.dark != $0.terminal }
            for (suffix, source) in [("-video", Source.video), ("-point", .point), ("-native", .native)] {
                for pass in passes(source) {
                    let seconds = try some.map { scene in
                        let start = Date()
                        _ = try recognize(load(dir.appendingPathComponent(scene.name + suffix + ".jpg")), pass)
                        return Date().timeIntervalSince(start)
                    }.sorted()
                    text += "| \(width) pt, \(source.rawValue) | \(pass.rawValue) | "
                        + String(format: "%.2f | %.2f |\n", seconds[seconds.count / 2], seconds.last ?? 0)
                }
            }
        }
        return text
    }

    // MARK: Drawing

    struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { // SplitMix64
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    /// `before` + value + `after`; `type` nil: a line with nothing to find.
    typealias Line = (before: String, value: String, after: String, type: SensitiveType?)

    static func lines(_ scene: Scene) -> [Line] {
        var rng = Random(state: scene.seed)
        func pick(_ alphabet: String, _ n: Int) -> String { String((0..<n).map { _ in alphabet.randomElement(using: &rng)! }) }
        let lower = "abcdefghijklmnopqrstuvwxyz", digits = "0123456789", upper = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        func random(_ n: Int) -> String { pick(lower + upper + digits, n) }
        func hex(_ n: Int) -> String { pick("0123456789abcdef", n) }
        func name() -> String { ["anna", "maria.k", "jonas", "olena", "peter.lind", "sofia"].randomElement(using: &rng)! + pick(digits, 2) }
        func card() -> String {
            let body = "4" + pick(digits, 14)
            let last = (0...9).first { check in
                (body + "\(check)").reversed().enumerated().reduce(0) { sum, c in
                    let d = c.element.wholeNumberValue! * (c.offset % 2 + 1); return sum + (d > 9 ? d - 9 : d)
                } % 10 == 0
            }!
            let all = Array(body + "\(last)")
            return stride(from: 0, to: 16, by: 4).map { String(all[$0..<$0 + 4]) }.joined(separator: " ")
        }
        func uuid() -> String { [8, 4, 4, 4, 12].map(hex).joined(separator: "-") }
        let phone = "+44 20 \(pick("123456789", 4)) \(pick(digits, 4))", us = "(\(pick("23456789", 3))) 555-\(pick(digits, 4))"
        let password = pick(lower, 4) + pick(digits, 3) + pick(upper, 3) + "!"

        let secrets: [Line], plain: [Line]
        if scene.terminal {
            secrets = [
                ("$ export GITHUB_TOKEN=", "gh" + "p_" + random(36), "", .key),
                ("$ curl -H \"Authorization: Bearer ", "sk-" + "proj-" + random(40), "\" https://api.example.com/v1/models", .key),
                ("aws_access_key_id     ", "AK" + "IA" + pick(upper + "234567", 16), "   shared-credentials-file", .key),
                ("DB_PASSWORD=", password, "", .env),
                ("SESSION_SECRET=", hex(32), "", .env),
                ("  password: ", pick(lower, 6) + pick(digits, 4), "", .env),
                ("$ psql postgres://app:", random(12), "@db.example.com:5432/main", .password),
                ("REDIS_URL=redis://default:", random(16), "@cache.example.com:6379", .password),
                ("Author: Jonas Berg <", name() + "@example.com", ">", .email),
                (" 1042 | active  | ", name() + "@mail.example.org", " | 2026-11-03", .email),
                (" 1043 | active  | ", phone, " | London", .phone),
                (" 1044 | pending | ", us, " | Boston", .phone),
                (" 1045 | paid    | ", card(), " | 12/28", .card),
                (" 1046 | refund  | ", card(), " | 03/27", .card),
                ("deploying ", "ACME-" + pick(digits, 6), " to staging", .custom),
                ("closed ", "ACME-" + pick(digits, 6), " in 3 days", .custom),
            ]
            plain = [
                ("commit \(hex(40))", "", "", nil), ("Date:   Tue Dec 22 10:14:31 2026 +0100", "", "", nil),
                ("    046: Header buttons wrap under the title when narrow", "", "", nil), ("\(hex(7)) Fix the sidebar row height", "", "", nil),
                ("$ git push origin feature/047-redact-sensitive-data", "", "", nil), ("API_KEY=", "", "", nil),
                ("Session \(uuid()) started", "", "", nil), ("-rw-r--r--  1 dev  staff   4812 Dec 22 09:58 PackageWriter.swift", "", "", nil),
                ("/Users/dev/Library/Developer/Xcode/DerivedData/Recorder-\(pick(lower, 28))/Build", "", "", nil),
                ("Local:   http://localhost:5173/", "", "", nil), ("vite v7.2.4  ready in 412 ms", "", "", nil),
                ("Executed 214 tests, with 0 failures in 31.482 (31.590) seconds", "", "", nil),
                ("PASS src/components/Header.test.tsx (2.318 s)", "", "", nil), ("npm warn deprecated glob@7.2.3: use version 9", "", "", nil),
                ("added 312 packages in 8s, 41 looking for funding", "", "", nil), ("$ docker ps --format '{{.ID}} {{.Image}}'", "", "", nil),
                ("\(hex(12)) postgres:17.2-alpine  0.0.0.0:5432->5432/tcp", "", "", nil), ("inet 192.168.1.42 netmask 0xffffff00", "", "", nil),
            ]
        } else {
            secrets = [
                ("const ai = new OpenAI({ apiKey: \"", "sk-" + "proj-" + random(40), "\" });", .key),
                ("STRIPE_KEY=", "sk_" + "live_" + random(24), "", .key),
                ("  \"idToken\": \"", "eyJ" + random(17) + "." + random(24) + "." + random(22), "\",", .key),
                ("SMTP_PASS=", password, "", .env),
                ("JWT_SECRET=", random(20), "", .env),
                ("  \"password\": \"", pick(lower, 6) + pick(digits, 4), "\",", .env),
                ("DATABASE_URL=postgres://app:", random(12), "@db.example.com:5432/main", .password),
                ("  broker: \"amqp://worker:", random(14), "@mq.example.com\",", .password),
                ("  { id: 1, email: \"", name() + "@example.com", "\", active: true },", .email),
                ("// ask ", name() + "@mail.example.org", " before changing this", .email),
                ("  phone: \"", phone, "\",", .phone),
                ("  fallback: \"", us, "\",", .phone),
                ("  card: \"", card(), "\",", .card),
                ("  await pay(\"", card(), "\", { retry: 2 });", .card),
                ("// TODO ", "ACME-" + pick(digits, 6), ": remove after the release", .custom),
                ("  ticket: \"", "ACME-" + pick(digits, 6), "\",", .custom),
            ]
            plain = [
                ("import { Header } from \"./components/Header\";", "", "", nil), ("export function total(items: Item[]): number {", "", "", nil),
                ("  return items.reduce((sum, item) => sum + item.price, 0);", "", "", nil), ("  color: #1f2937; background: rgba(31, 41, 55, 0.8);", "", "", nil),
                ("  \"version\": \"18.2.0-rc.1\",", "", "", nil), ("  \"id\": \"\(uuid())\",", "", "", nil), ("SECRET_KEY=", "", "", nil),
                ("// see https://docs.example.com/d/\(random(24))/edit", "", "", nil), ("  const path = \"/usr/local/share/app/config.json\";", "", "", nil),
                ("  if (event.keyCode === 27) closeDialog();", "", "", nil), ("  const maxTokens = 4096;", "", "", nil),
                ("  revision: \"\(hex(40))\",", "", "", nil), ("  createdAt: 1766400000000,", "", "", nil), ("}", "", "", nil),
                ("  await writeFile(target, JSON.stringify(result, null, 2));", "", "", nil), ("  for (const row of rows) table.append(row);", "", "", nil),
                ("  test(\"keeps the title when it wraps\", async () => {", "", "", nil), ("  icon: \"icon_16x16@2x.png\",", "", "", nil),
            ]
        }
        // A blank scene (the video's first second) has other text, with nothing planted.
        return (scene.seed > 1000 ? plain : secrets + plain).shuffled(using: &rng)
    }

    /// The window fills the screen, at 2 pixels a point.
    static func draw(_ scene: Scene) -> (image: CGImage, planted: [Planted]) {
        let size = scene.screen, ctx = context(CGSize(width: size.width * 2, height: size.height * 2))
        ctx.scaleBy(x: 2, y: 2)
        func rgb(_ hex: Int) -> CGColor {
            CGColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
        }
        let back = rgb(scene.dark ? 0x1E1E1E : 0xFFFFFF), side = rgb(scene.dark ? 0x252526 : 0xF3F3F3)
        let text = rgb(scene.dark ? 0xD4D4D4 : 0x1F1F1F), dim = rgb(scene.dark ? 0x858585 : 0x6E7681)
        let value = scene.terminal ? text : rgb(scene.dark ? 0xCE9178 : 0xA31515)
        let font = CTFontCreateWithName((scene.terminal ? "Menlo" : "SF Mono") as CFString, Double(scene.points), nil)
        let mono = scene.terminal ? font : (NSFont.monospacedSystemFont(ofSize: Double(scene.points), weight: .regular) as CTFont)

        /// Draws at a top-left baseline and returns the width.
        func put(_ string: String, _ x: Double, _ baseline: Double, _ color: CGColor, _ font: CTFont) -> Double {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
                .init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): color]))
            ctx.textPosition = CGPoint(x: x, y: size.height - baseline)
            CTLineDraw(line, ctx)
            return CTLineGetTypographicBounds(line, nil, nil, nil)
        }
        ctx.setFillColor(back)
        ctx.fill(CGRect(origin: .zero, size: size))
        let ui = CTFontCreateUIFontForLanguage(.system, 12, nil)!
        ctx.setFillColor(side)
        ctx.fill(CGRect(x: 0, y: size.height - 36, width: size.width, height: 36))
        _ = put(scene.terminal ? "dev — -zsh" : "config.ts    .env    seed.json", size.width / 2 - 60, 23, dim, ui)
        if !scene.terminal {
            ctx.fill(CGRect(x: 0, y: 0, width: 240, height: size.height - 36))
            for (n, file) in ["src", "components", "Header.tsx", "Sidebar.tsx", "config.ts", ".env", "package.json", "README.md"].enumerated() {
                _ = put(file, 24, 64 + Double(n) * 22, dim, ui)
            }
        }
        let step = (Double(scene.points) * (scene.terminal ? 1.25 : 1.5)).rounded(), first = scene.terminal ? 12.0 : 300
        // A wide screen has a second pane, with its own secrets. It lies across the tiles' seam.
        let panes = scene.width == 1440 ? [first] : [first, scene.terminal ? 1100 : 1180]
        var planted: [Planted] = []
        for (pane, left) in panes.enumerated() {
            ctx.saveGState()
            ctx.clip(to: CGRect(x: left - 50, y: 0, width: size.width, height: size.height))
            if pane == 1 { ctx.setFillColor(back); ctx.fill(CGRect(x: left - 50, y: 0, width: size.width, height: size.height - 36)) }
            var baseline = 36 + step * 1.5, number = 1
            while baseline < size.height - 8 {
                var part = scene
                if pane == 1 { part.seed += scene.seed > 1000 ? 5000 : 500 }
                if number > 1 { part.seed += 2000 } // below the scene's lines: only plain ones
                for line in lines(part) where baseline < size.height - 8 {
                    if !scene.terminal { _ = put("\(number)", left - 44, baseline, dim, mono) }
                    var x = left + put(line.before, left, baseline, text, mono)
                    if let type = line.type {
                        let width = put(line.value, x, baseline, value, mono), capHeight = CTFontGetCapHeight(mono)
                        planted.append(Planted(type: type, rect: CGRect(x: x / size.width, y: (baseline - capHeight) / size.height,
                                                                        width: width / size.width, height: capHeight / size.height)))
                        x += width
                        _ = put(line.after, x, baseline, text, mono)
                    }
                    baseline += step
                    number += 1
                }
            }
            ctx.restoreGState()
        }
        return (ctx.makeImage()!, planted)
    }
}
