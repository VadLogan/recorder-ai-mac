@preconcurrency import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Key frames: one every 10 s, one 300 ms after each click, one at each scene change.
/// Near-duplicates of the previous kept frame are dropped, except click frames (they show what was clicked).
enum KeyFrames {
    struct Candidate: Equatable {
        var t: Double
        var reason: KeyFrame.Reason
    }

    // ponytail: thresholds picked by eye on the fixture; tune during the eval.
    static let sceneThreshold = 0.06
    static let duplicateThreshold = 0.01

    /// Candidates closer than `merge` seconds collapse into one; click beats scene beats interval.
    static func plan(duration: Double, clicks: [Double], scenes: [Double],
                     interval: Double = 10, clickDelay: Double = 0.3, merge: Double = 0.5) -> [Candidate] {
        let last = max(0, duration - 0.05)
        var all = stride(from: 0, to: max(duration, 0.001), by: interval).map { Candidate(t: $0, reason: .interval) }
        all += clicks.map { Candidate(t: min($0 + clickDelay, last), reason: .click) }
        all += scenes.filter { $0 < duration }.map { Candidate(t: $0, reason: .scene) }
        all.sort { $0.t < $1.t }

        func rank(_ r: KeyFrame.Reason) -> Int { r == .click ? 2 : r == .scene ? 1 : 0 }
        var kept: [Candidate] = []
        for c in all {
            if let prev = kept.last, c.t - prev.t < merge {
                if rank(c.reason) > rank(prev.reason) { kept[kept.count - 1] = c }
            } else {
                kept.append(c)
            }
        }
        return kept
    }

    /// 64×40 grayscale thumbnail for comparing frames.
    static func thumbnail(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: 64 * 40)
        pixels.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 64,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            ctx?.interpolationQuality = .low
            ctx?.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 40))
        }
        return pixels
    }

    /// Mean absolute difference, 0…1.
    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        let sum = zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(sum) / Double(a.count) / 255
    }

    struct Output {
        var frames: [KeyFrame]
        /// Sum over frames of width × height ÷ 750.
        var imageTokens: Double
    }

    /// `size` is the manifest's `capture.frameSize`: the video is larger (047), the frames are exactly this.
    /// `interval` `.infinity`: the first frame only, then scene changes (a meeting, 038).
    static func extract(video: URL, clicks: [Click], size: Manifest.Capture.Size, into dir: URL, interval: Double = 10) async throws -> Output {
        let asset = AVURLAsset(url: video)
        let duration = try await asset.load(.duration).seconds

        // Scene changes: compare 1 fps thumbnails.
        let sampler = AVAssetImageGenerator(asset: asset)
        sampler.maximumSize = CGSize(width: 160, height: 160)
        sampler.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        sampler.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)
        var scenes: [Double] = []
        var previous: [UInt8]?
        let sampleTimes = stride(from: 0, to: duration, by: 1).map { CMTime(seconds: $0, preferredTimescale: 600) }
        for await result in sampler.images(for: sampleTimes) {
            guard let image = try? result.image else { continue }
            let thumb = thumbnail(image)
            if let previous, difference(previous, thumb) > sceneThreshold { scenes.append(result.requestedTime.seconds) }
            previous = thumb
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)

        let framesDir = dir.appendingPathComponent("frames", isDirectory: true)
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
        var output = Output(frames: [], imageTokens: 0)
        var lastKept: [UInt8]?
        for c in plan(duration: duration, clicks: clicks.map(\.t), scenes: scenes, interval: interval) {
            let image = try scaled(await generator.image(at: CMTime(seconds: c.t, preferredTimescale: 600)).image, to: size)
            let thumb = thumbnail(image)
            if c.reason != .click, let lastKept, difference(lastKept, thumb) < duplicateThreshold { continue }
            lastKept = thumb
            let file = String(format: "frames/%04d.jpg", output.frames.count + 1)
            try writeJPEG(image, to: dir.appendingPathComponent(file))
            output.frames.append(KeyFrame(file: file, t: (c.t * 100).rounded() / 100, reason: c.reason))
            output.imageTokens += Double(image.width * image.height) / 750
        }
        return output
    }

    /// `image` at exactly `size`; itself when it already is. `AVAssetImageGenerator.maximumSize` keeps the aspect ratio, so it
    /// can be a pixel off.
    static func scaled(_ image: CGImage, to size: Manifest.Capture.Size) throws -> CGImage {
        guard image.width != size.width || image.height != size.height else { return image }
        let ctx = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        ctx?.interpolationQuality = .high
        ctx?.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        guard let scaled = ctx?.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return scaled
    }

    static func writeJPEG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
}
