import CoreGraphics
import Foundation

/// Plan item 7. An image costs about width × height ÷ 750 tokens; transcript about 200 tokens a minute.
enum TokenEstimator {
    /// Key frame and still size for a capture size in points, `capture.frameSize`: long side at most 1280.
    static func frameSize(for size: CGSize) -> CGSize { fitted(size, longSide: 1280) }

    /// The video's size: 1 px per point, so Make Secure can read small text in it (047), long side at most 2560.
    static func videoSize(for size: CGSize) -> CGSize { fitted(size, longSide: 2560) }

    /// `size` at 1 px per point or smaller, never enlarged, even dimensions for H.264.
    private static func fitted(_ size: CGSize, longSide: CGFloat) -> CGSize {
        let scale = min(1, longSide / max(size.width, size.height, 1))
        return CGSize(width: max(2, (size.width * scale / 2).rounded() * 2),
                      height: max(2, (size.height * scale / 2).rounded() * 2))
    }

    static func frameTokens(_ size: CGSize) -> Double {
        let f = frameSize(for: size)
        return f.width * f.height / 750
    }

    /// Live projection: one frame every 10 s plus the one at t=0, plus transcript. Click and scene
    /// frames are left out because they can't be predicted; the final estimate counts real frames.
    static func projected(seconds t: Double, area: CGSize) -> Double {
        (floor(t / 10) + 1) * frameTokens(area) + 200 * t / 60
    }

    static func perMinute(area: CGSize) -> Double { 6 * frameTokens(area) + 200 }

    /// A meeting (037) costs its transcript plus a frame at each scene change; the bar shows the transcript alone.
    static let meetingPerMinute: Double = 200

    /// "0.2k": the bar's per-minute figure in a meeting.
    static var meetingPerMinuteText: String { String(format: "%.1fk", meetingPerMinute / 1000) }

    /// Live projection for a meeting: the transcript, plus the first frame when something is shared (`area` nil: Audio only).
    /// Scene frames can't be predicted; the final estimate counts the real ones.
    static func meetingProjected(seconds t: Double, area: CGSize?) -> Double {
        (area.map(frameTokens) ?? 0) + meetingPerMinute * t / 60
    }

    /// "3.4k", or the plain number below 1000.
    static func format(_ tokens: Double) -> String {
        tokens >= 1000 ? String(format: "%.1fk", tokens / 1000) : String(Int(tokens))
    }
}

/// Sortable recording id: 48-bit millisecond time + 80 random bits, Crockford base32.
enum ULID {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func make(date: Date = .now) -> String {
        var ms = UInt64(max(0, date.timeIntervalSince1970 * 1000))
        var time = [Character]()
        for _ in 0..<10 { time.insert(alphabet[Int(ms % 32)], at: 0); ms /= 32 }
        return String(time) + String((0..<16).map { _ in alphabet[Int.random(in: 0..<32)] })
    }
}
