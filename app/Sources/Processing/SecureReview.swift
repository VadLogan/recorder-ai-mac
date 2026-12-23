import SwiftUI

/// Where the player shows the picture in a view, and the one way between that view's points and 0…1 of the picture from its
/// top left, as `SecureArea` and `SecureCover` count.
struct PictureSpace {
    /// The picture in the view: as large as fits, centred, with nothing beside it (`AVLayerVideoGravity.resizeAspect`).
    let picture: CGRect

    init(video: CGSize, view: CGSize) { picture = StillGeometry.fit(video, in: view) }

    /// Nil when nothing of it is on the picture.
    func unit(_ rect: CGRect) -> CGRect? {
        let r = rect.standardized.intersection(picture)
        guard r.width > 0, r.height > 0 else { return nil }
        return CGRect(x: (r.minX - picture.minX) / picture.width, y: (r.minY - picture.minY) / picture.height,
                      width: r.width / picture.width, height: r.height / picture.height)
    }

    func view(_ unit: CGRect) -> CGRect {
        CGRect(x: picture.minX + unit.minX * picture.width, y: picture.minY + unit.minY * picture.height,
               width: unit.width * picture.width, height: unit.height * picture.height)
    }
}

/// 047: what the card, the review and the sidebar row say. Masked values only.
@MainActor
enum SecureReview {
    /// Solid box doesn't blur, and Audio only, which has no pictures to count, has nothing to: then it says "hide".
    static func isBlur(_ job: SecureJob) -> Bool { job.options.cover == .blur && job.total > 0 }

    // MARK: Progress

    /// The sidebar row, in place of the length and size.
    static func status(_ job: SecureJob) -> String {
        switch job.state {
        case .waiting: "Waiting"
        case .checking: job.total == 0 ? "Checking" : "Checking \(job.done) of \(job.total)"
        case .checkingTexts: "Checking transcript"
        case .review: "Review needed"
        case .blurring: job.total == 0 ? "Hiding" : "\(isBlur(job) ? "Blurring" : "Hiding") \(job.done) of \(job.total)"
        case .failed: "Stopped"
        case .secured, .cancelled: ""
        }
    }

    /// The card's line under the bar.
    static func line(_ job: SecureJob) -> String {
        switch job.state {
        case .checkingTexts: "Checking transcript"
        case .blurring where job.total == 0: "Muting the sound"
        default: job.total == 0 ? "Opening the recording" : "Frame \(job.done) of \(job.total)"
        }
    }

    static func fraction(_ job: SecureJob) -> Double {
        job.state == .checkingTexts ? 1 : job.total == 0 ? 0 : Double(job.done) / Double(job.total)
    }

    static func found(_ job: SecureJob) -> String {
        if job.state == .blurring { return "\(job.selected) \(job.selected == 1 ? "item" : "items")" }
        return job.found == 0 ? "Nothing found so far" : "\(job.found) found so far"
    }

    // MARK: The list

    static func groups(_ items: [SecureItem]) -> [(title: String, items: [SecureItem])] {
        let personal: Set<SensitiveType> = [.email, .phone, .card]
        return [("Secrets", items.filter { !personal.contains($0.type) }), ("Personal data", items.filter { personal.contains($0.type) })]
            .filter { !$0.1.isEmpty }
    }

    static func label(_ type: SensitiveType) -> String {
        switch type {
        case .key: "API key"
        case .env: "Secret value"
        case .password: "Password in a URL"
        case .email: "Email address"
        case .phone: "Phone number"
        case .card: "Card number"
        case .custom: "Your own pattern"
        case .area: "Area"
        }
    }

    /// "sk-p••••3cW · 0:09–0:22, said 0:14", or what leaving it means. `said`: when phrases with it begin.
    static func meta(_ item: SecureItem, said: [Double], duration: Double) -> String {
        guard item.isTicked else { return "\(item.masked) · Claude will see this" }
        var ranges: [(start: Double, end: Double)] = []
        for c in item.covers.sorted(by: { $0.start < $1.start }) {
            if let last = ranges.last, c.start <= last.end { ranges[ranges.count - 1].end = max(last.end, c.end) } else { ranges.append((c.start, c.end)) }
        }
        let seen = item.covers.map(\.seen).min()
        let marks = item.times.filter { $0 != seen && !said.contains($0) }
        func list(_ all: [String], _ before: String = "") -> String? {
            all.isEmpty ? nil : before + all.prefix(2).joined(separator: ", ") + (all.count > 2 ? " and \(all.count - 2) more" : "")
        }
        let when = [list(ranges.map { "\(formatDuration($0.start))–\(formatDuration(min($0.end, duration)))" }),
                    list(said.map(formatDuration), "said "), list(marks.map(formatDuration), "in a mark ")].compactMap { $0 }
        return "\(item.masked) · " + (when.isEmpty ? "in the title" : when.joined(separator: ", "))
    }

    // MARK: In the player

    /// What is hidden at `t`, as far as it is chosen.
    static func boxes(_ items: [SecureItem], _ areas: [SecureArea], at t: Double) -> [CGRect] {
        items.filter(\.isTicked).flatMap(\.covers).filter { $0.start <= t && t <= $0.end }.map(\.rect)
            + areas.filter { $0.start <= t && t < $0.end }.map(\.rect)
    }

    /// Drawn at `t`: until the next scene change. Without one to the end, however the length is rounded.
    static func area(_ rect: CGRect, at t: Double, frames: [KeyFrame]) -> SecureArea {
        SecureArea(rect: rect, start: t, end: frames.filter { $0.reason == .scene && $0.t > t + 0.05 }.map(\.t).min() ?? .infinity)
    }

    /// `area` with a time as typed; nil when that leaves nothing of it.
    static func edited(_ area: SecureArea, start: String?, end: String?, duration: Double) -> SecureArea? {
        guard let from = start.map(seconds) ?? area.start, let to = end.map(seconds) ?? area.end, from < min(to, duration) else { return nil }
        var area = area
        (area.start, area.end) = (from, to >= duration ? .infinity : to)
        return area
    }

    /// "0:14.7": tenths only when there are any.
    static func clock(_ t: Double) -> String {
        let tenths = Int((t * 10).rounded())
        return String(format: "%d:%02d", tenths / 600, tenths / 10 % 60) + (tenths % 10 == 0 ? "" : ".\(tenths % 10)")
    }

    /// Reads "0:14.7", "14", "1:02:05".
    static func seconds(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").components(separatedBy: ":")
        let numbers = parts.compactMap { part in part.allSatisfy { $0.isASCII && $0.isNumber || $0 == "." } ? Double(part) : nil }
        return numbers.count == parts.count ? numbers.reduce(0) { $0 * 60 + $1 } : nil
    }

    // MARK: In the transcript

    /// The items in the transcript, found once for a review: ticking changes only how they look.
    struct Texts {
        /// By segment.
        private let hits: [Int: [SecureTexts.Hit]]
        /// By item: the starts of the segments that have it.
        let said: [SecureItem.ID: [Double]]
        private let masked: [SecureItem.ID: String]

        init(_ items: [SecureItem], _ options: SecureOptions, _ segments: [TranscriptSegment]) {
            let texts = SecureTexts(items, options)
            var hits: [Int: [SecureTexts.Hit]] = [:], said: [SecureItem.ID: [Double]] = [:]
            for (n, segment) in segments.enumerated() {
                let found = texts.hits(in: segment.text)
                if !found.isEmpty { hits[n] = found }
                for id in Set(found.compactMap(\.item)) { said[id, default: []].append(segment.start) }
            }
            (self.hits, self.said) = (hits, said)
            masked = Dictionary(items.map { ($0.id, $0.masked) }) { a, _ in a }
        }

        /// Segment `n` with a chip for each hidden value and the others in red; nil when it has none. `spoken` is for VoiceOver.
        func line(_ n: Int, _ text: String, visible: Set<SecureItem.ID>) -> (shown: AttributedString, spoken: String)? {
            guard let hits = hits[n] else { return nil }
            var shown = AttributedString(), spoken = "", from = text.startIndex
            for hit in hits {
                let before = text[from..<hit.range.lowerBound]
                shown += AttributedString(before)
                spoken += before
                if let item = hit.item, visible.contains(item) {
                    var value = AttributedString(text[hit.range])
                    value.foregroundColor = Palette.redText
                    shown += value
                    spoken += masked[item] ?? "••••"
                } else {
                    shown += Self.chip(hit.type.placeholder ?? "")
                    spoken += hit.type.placeholder ?? ""
                }
                from = hit.range.upperBound
            }
            return (shown + AttributedString(text[from...]), spoken + text[from...])
        }

        /// A secured recording's text, with a chip for each placeholder; nil without one.
        static func secured(_ text: String) -> AttributedString? {
            let ranges = SensitiveText.placeholders(in: text)
            guard !ranges.isEmpty else { return nil }
            var out = AttributedString(), from = text.startIndex
            for range in ranges {
                out += AttributedString(text[from..<range.lowerBound]) + chip(String(text[range]))
                from = range.upperBound
            }
            return out + AttributedString(text[from...])
        }

        private static func chip(_ text: String) -> AttributedString {
            var chip = AttributedString("\u{2009}\(text)\u{2009}")
            chip.font = .system(size: 12, design: .monospaced)
            chip.foregroundColor = Palette.yellow
            chip.backgroundColor = Palette.line
            return chip
        }
    }
}
