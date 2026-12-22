import CoreGraphics
import Vision

/// A found value. It never prints itself: not in a log, a test's message or the debugger's dump.
struct Secret: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let value: String
    var description: String { "••••" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// What Make Secure looks for and how it hides it. Settings › Privacy stores it.
struct SecureOptions: Sendable {
    enum Cover: String, Sendable { case blur, solid }
    var types = Set(SensitiveType.allCases)
    var custom: [NSRegularExpression] = []
    var cover = Cover.blur
}

/// 047: reads a picture's text and finds what is sensitive in it. Every picture is read whole at ×1 and in four overlapping
/// tiles at ×2: on a wide screen either alone misses values (`SmallTextMeasurement`).
enum ScreenReader {
    /// One place in a picture. Rects are 0…1 of the picture, from its top left.
    struct Finding: Sendable {
        var type: SensitiveType
        /// How it was read, the best reading first.
        var values: [Secret]
        var rect: CGRect
        /// Every reading runs off a tile, so the value isn't whole.
        var isCut = false
    }

    struct Line {
        var text: String
        var rect: CGRect
        var matches: [(type: SensitiveType, value: Secret, rect: CGRect)]
    }

    static func read(_ image: CGImage, _ options: SecureOptions) throws -> [Finding] {
        let width = Double(image.width), height = Double(image.height)
        var all: [Finding] = []
        for (x, y) in [(0, 0), (0.4, 0), (0, 0.4), (0.4, 0.4)] {
            let tile = CGRect(x: x * width, y: y * height, width: 0.6 * width, height: 0.6 * height).integral
                .intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard let part = image.cropping(to: tile) else { throw CocoaError(.fileReadCorruptFile) }
            for match in try lines(part, upscale: 2, options).flatMap(\.matches) {
                let r = match.rect, char = r.height * tile.height / tile.width // about a character's width
                let isCut = tile.minX > 0 && r.minX < char || tile.maxX < width && r.maxX > 1 - char
                    || tile.minY > 0 && r.minY < r.height / 4 || tile.maxY < height && r.maxY > 1 - r.height / 4
                let rect = CGRect(x: (tile.minX + r.minX * tile.width) / width, y: (tile.minY + r.minY * tile.height) / height,
                                  width: r.width * tile.width / width, height: r.height * tile.height / height)
                all.append(Finding(type: match.type, values: [match.value], rect: rect, isCut: isCut))
            }
        }
        all += try lines(image, upscale: 1, options).flatMap(\.matches).map { Finding(type: $0.type, values: [$0.value], rect: $0.rect) }
        return merged(all)
    }

    /// Readings of the same text become one finding: the tiles overlap each other and the whole picture. A tile's edge can cut
    /// `API_KEY=sk-…` so short that it reads as another type, so a cut reading joins whatever whole one is there.
    static func merged(_ all: [Finding]) -> [Finding] {
        var out: [Finding] = []
        for f in all.filter({ !$0.isCut }) + all.filter(\.isCut) {
            if let i = out.firstIndex(where: { samePlace($0.rect, f.rect) && ($0.type == f.type || f.isCut || covers($0.rect, f.rect)) }) {
                // The table's first row wins, but not on half a value.
                if out[i].isCut == f.isCut { out[i].type = min(out[i].type, f.type) }
                out[i].rect = out[i].rect.union(f.rect)
                out[i].values += f.values.filter { !out[i].values.contains($0) }
            } else {
                out.append(f)
            }
        }
        return out
    }

    /// On the same line, over at least half of the shorter one.
    static func samePlace(_ a: CGRect, _ b: CGRect) -> Bool {
        let both = a.intersection(b)
        return !both.isNull && both.height >= 0.5 * min(a.height, b.height) && both.width >= 0.5 * min(a.width, b.width)
    }

    /// The same text, whatever its type: over most of the longer one too.
    static func covers(_ a: CGRect, _ b: CGRect) -> Bool {
        samePlace(a, b) && a.intersection(b).width >= 0.75 * max(a.width, b.width)
    }

    /// Code fonts draw a zero with a slash. Vision takes it for `Ø`, which no key, card or phone number has.
    static func plain(_ text: String) -> String { String(text.map { $0 == "Ø" ? "0" : $0 }) }

    /// Vision's lines of `image`, enlarged first, with what the detectors find in each.
    static func lines(_ image: CGImage, upscale: Int, _ options: SecureOptions) throws -> [Line] {
        try autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US"]
            let input = upscale == 1 ? image
                : try KeyFrames.scaled(image, to: .init(width: image.width * upscale, height: image.height * upscale))
            try VNImageRequestHandler(cgImage: input).perform([request])
            func flipped(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height) }
            return (request.results ?? []).compactMap { line in
                guard let best = line.topCandidates(1).first else { return nil }
                let read = best.string, text = plain(read)
                // Character by character: the two strings' indices differ.
                func index(_ i: String.Index) -> String.Index { read.index(read.startIndex, offsetBy: text.distance(from: text.startIndex, to: i)) }
                let matches = SensitiveText.find(in: text, types: options.types, custom: options.custom).map { match in
                    // Without a box of its own, the whole line is hidden rather than nothing.
                    let range = index(match.range.lowerBound)..<index(match.range.upperBound)
                    let box = (try? best.boundingBox(for: range))?.boundingBox ?? line.boundingBox
                    return (match.type, Secret(value: String(text[match.range])), flipped(box))
                }
                return Line(text: text, rect: flipped(line.boundingBox), matches: matches)
            }
        }
    }
}
