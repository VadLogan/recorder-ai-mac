import Accelerate
import CoreGraphics
import CoreVideo
import Foundation

/// How far the picture inside a part of the screen moved between two frames (B-068), by phase correlation: the shift most of
/// its edges agree on. For maps and canvases, which move their picture while their element stays where it is.
struct PictureMotion: Sendable {
    private static let columns = 512, rows = 256
    private static let log2Columns = vDSP_Length(9), log2Rows = vDSP_Length(8)
    nonisolated(unsafe) private static let setup = vDSP_create_fftsetup(9, FFTRadix(kFFTRadix2))!  // only read after this

    /// `.lost`: neither still nor moved, e.g. zoomed.
    enum Result: Equatable { case still, moved(CGVector), lost }

    private let re: [Float], im: [Float]
    private let size: CGSize

    /// `pane`: the part to look at, in points of `area`, which the whole buffer (32BGRA) shows.
    init?(_ buffer: CVPixelBuffer, pane: CGRect, area: CGSize) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let kx = CGFloat(CVPixelBufferGetWidth(buffer)) / area.width, ky = CGFloat(CVPixelBufferGetHeight(buffer)) / area.height
        let crop = CGRect(x: pane.minX * kx, y: pane.minY * ky, width: pane.width * kx, height: pane.height * ky)
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA, let base = CVPixelBufferGetBaseAddress(buffer),
              let source = CGContext(data: base, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                                     bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let image = source.makeImage()?.cropping(to: crop) else { return nil }
        self.init(image, size: pane.size)
    }

    init?(_ image: CGImage, size: CGSize) {
        let w = Self.columns, h = Self.rows
        guard let gray = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let data = gray.data else { return nil }
        gray.interpolationQuality = .medium
        gray.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Edges, fading out towards the sides: the transform wraps around, and what enters at a side was not in the other frame.
        // vDSP throughout: plain loops take 60 ms a frame in a debug build.
        let count = w * h
        let p = vDSP.integerToFloatingPoint(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: count), floatingPointType: Float.self)
        var re = [Float](repeating: 0, count: count), im = re
        for step in [1, w] {
            let across = vDSP.absolute(vDSP.subtract(p[(2 * step)...], p[..<(count - 2 * step)]))
            vDSP.add(re[step..<(count - step)], across, result: &re[step..<(count - step)])
        }
        vDSP.multiply(vDSP.clip(re, to: 0...40), Self.fade, result: &re)
        Self.transform(&re, &im, FFT_FORWARD)
        self.re = re
        self.im = im
        self.size = size
    }

    private static let fade: [Float] = (0..<rows).flatMap { y in
        (0..<columns).map { x in sin(.pi * Float(x) / Float(columns)) * sin(.pi * Float(y) / Float(rows)) }
    }

    private static func transform(_ re: inout [Float], _ im: inout [Float], _ direction: Int) {
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                var s = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft2d_zip(setup, &s, 1, 0, log2Columns, log2Rows, FFTDirection(direction))
            }
        }
    }

    /// The cross-power spectrum: only the phases, so every edge counts the same.
    private static func agreement(_ a: PictureMotion, _ b: PictureMotion, _ re: inout [Float], _ im: inout [Float]) {
        let n = re.count
        // conj(a) · b
        re = vDSP.add(multiplication: (a: a.re, b: b.re), multiplication: (c: a.im, d: b.im))
        im = vDSP.subtract(multiplication: (a: a.re, b: b.im), multiplication: (c: a.im, d: b.re))
        let length = vDSP.multiply(Float(n), vDSP.threshold(vDSP.hypot(re, im), to: 1e-6, with: .clampToThreshold))
        re = vDSP.divide(re, length)
        im = vDSP.divide(im, length)
    }

    /// From this frame to `later`, in points. Up to a third of the pane: a larger one can't be told from one the other way.
    /// The limits are from a recorded map with fixed panels on it: at rest 0.99 of the edges agree on no shift; dragged, 0.05–0.25
    /// (the panels) do and at least 0.14 agree on the drag; zoomed by 5 % or more, at most 0.035 agree on anything.
    func shift(to later: PictureMotion) -> Result {
        let w = Self.columns, h = Self.rows
        var re = [Float](repeating: 0, count: w * h), im = re
        Self.agreement(self, later, &re, &im)
        Self.transform(&re, &im, FFT_INVERSE)
        guard re[0] < 0.5 else { return .still }
        func at(_ x: Int, _ y: Int) -> Float { re[((y + h) % h) * w + (x + w) % w] }
        var best = (x: 0, y: 0, agree: Float(0))
        let still = re[0]
        re[0] = 0
        for y in -h / 3...h / 3 {
            let row = ((y + h) % h) * w
            for (columns, x0) in [(0...w / 3, 0), (w - w / 3...w - 1, -w)] {
                let (i, agree) = vDSP.indexOfMaximum(re[(row + columns.lowerBound)...(row + columns.upperBound)])
                if agree > best.agree { best = (columns.lowerBound + Int(i) + x0, y, agree) }
            }
        }
        if still > 0.3, still > best.agree { return .still }  // less than a pixel
        guard best.agree > 0.1, best.agree > still / 2 else { return .lost }
        // Between two pixels the agreement is split over them.
        func middle(_ a: Float, _ b: Float, _ c: Float) -> CGFloat { CGFloat((max(c, 0) - max(a, 0)) / (max(a, 0) + b + max(c, 0))) }
        let dx = CGFloat(best.x) + middle(at(best.x - 1, best.y), best.agree, at(best.x + 1, best.y))
        let dy = CGFloat(best.y) + middle(at(best.x, best.y - 1), best.agree, at(best.x, best.y + 1))
        return .moved(CGVector(dx: dx * size.width / CGFloat(w), dy: dy * size.height / CGFloat(h)))
    }
}

/// Adds up a picture's motion over the recording's own frames (which never show the marks), as they arrive. One at a time.
final class PictureTracker: @unchecked Sendable {  // `lock` guards what other threads touch; the rest is only used on `queue`
    let queue = DispatchQueue(label: "io.github.vadlogan.recorder.pictures", qos: .userInitiated)
    private let lock = NSLock()
    private struct Frame: @unchecked Sendable { let buffer: CVPixelBuffer }  // never written to after it arrives
    private var latest: Frame?
    private var held: Frame?
    private var run = 0

    private var pane = CGRect.zero, area = CGSize.zero
    private var key: PictureMotion?
    /// The motion up to `key`.
    private var base = CGVector.zero
    private var report: ((CGVector?) -> Void)?

    /// The recording's next frame, on `queue`. Frames come only when something on screen changed.
    func frame(_ buffer: CVPixelBuffer) {
        lock.withLock { latest = Frame(buffer: buffer) }
        if report != nil { measure(buffer) }
    }

    /// Remembers the frame on screen now, before something moves: `begin` measures from it.
    func hold() { lock.withLock { held = latest } }

    /// Measures the picture in `pane` (points of the capture area, sized `area`) from the held frame on; `report` gets the motion
    /// since then, nil when it is lost. `resume`: from where the last measurement lost it instead.
    func begin(pane: CGRect, area: CGSize, resume: Bool, report: @escaping @Sendable (CGVector?) -> Void) {
        let (from, id) = lock.withLock { () -> (Frame?, Int) in run += 1; return (held, run) }
        queue.async { [self] in
            guard lock.withLock({ run == id }) else { return }
            self.pane = pane
            self.area = area
            if !resume {
                key = from.flatMap { PictureMotion($0.buffer, pane: pane, area: area) }
                base = .zero
            }
            self.report = report
            if let now = lock.withLock({ latest }) { measure(now.buffer) }
        }
    }

    func end() {
        lock.withLock { run += 1; held = nil }
        queue.async { [self] in report = nil }
    }

    private func measure(_ buffer: CVPixelBuffer) {
        guard let key, let now = PictureMotion(buffer, pane: pane, area: area) else { return }
        switch key.shift(to: now) {
        case .still: report?(base)
        case .lost: report?(nil)
        case .moved(let d):
            let total = CGVector(dx: base.dx + d.dx, dy: base.dy + d.dy)
            // A new key only now and then, so small errors don't add up with every frame.
            if abs(d.dx) > pane.width / 6 || abs(d.dy) > pane.height / 6 { self.key = now; base = total }
            report?(total)
        }
    }
}
