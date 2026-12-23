import CoreGraphics
import Foundation

/// One thing found, as the review lists it. Only the masked value is meant for the screen.
struct SecureItem: Identifiable, Sendable {
    let id: Int
    let type: SensitiveType
    let masked: String
    /// Every way it was read.
    let values: [Secret]
    /// Where it is hidden in the picture, with the margin, for how long. Empty when it is only in the texts.
    let covers: [SecureCover]
    /// When it was first seen, and each phrase or mark that has it.
    let times: [Double]
    /// An unticked item stays visible, unless a ticked one lies over it.
    var isTicked = true
}

/// A rectangle to hide, 0…1 of the picture from its top left, from `start` to `end`.
struct SecureCover: Equatable, Sendable {
    var rect: CGRect
    var start, end: Double
    /// When the text appeared there; its blur is made from the picture at that time.
    var seen: Double
}

/// Drawn by the user, for what the check missed.
struct SecureArea: Identifiable, Equatable, Sendable {
    var id = UUID()
    var rect: CGRect
    var start, end: Double
}

/// 047: everything a check found, in memory only. Groups readings into items and says what to hide where.
struct SecureFindings: Sendable {
    /// One reading in one picture. `file` is a key frame or still, nil the video at `t`. The video has shown the same pixels
    /// there from `since` on, so the text was there too, read or not.
    struct Place: Sendable { var since, t: Double; var file: String?; var rect: CGRect; var node: Int }
    /// When a key frame or still was taken. A drawn area counts for it when it begins by `latest` and ends after `t`: a
    /// click's still shows the moment before its mark, where the player stops.
    struct Picture: Sendable { var t, latest: Double }

    private struct Key: Hashable { var type: SensitiveType; var value: String }
    private struct Node { var parent: Int; var type: SensitiveType; var values: [Secret]; var isCut: Bool }

    /// The video samples' times, in order.
    let samples: [Double]
    let pictures: [String: Picture]
    /// Height / width of the picture, for margins.
    let aspect: Double
    private var nodes: [Node] = []
    private var known: [Key: Int] = [:]
    private(set) var places: [Place] = []
    private var textTimes: [Int: [Double]] = [:]

    init(samples: [Double], pictures: [String: Picture], aspect: Double) {
        self.samples = samples
        self.pictures = pictures
        self.aspect = aspect
    }

    // MARK: Adding

    /// `previous`: the places in the picture just before, or, for a key frame, in the video at its time. `isSame` says whether
    /// the pixels there are still the same. If they are, it is the same text, however it was read this time, and also when it
    /// wasn't read at all. `since`: from when on the video has had these pixels there. Returns the video's places at `t`.
    mutating func add(_ found: [ScreenReader.Finding], t: Double, file: String? = nil, previous: [Place] = [],
                      isSame: (CGRect) -> Bool = { _ in false }, since: ((CGRect) -> Double)? = nil) -> [Place] {
        let new = found.map { f in
            let node = self.node(f.type, f.values, isCut: f.isCut)
            for p in previous where ScreenReader.samePlace(p.rect, f.rect) {
                let old = nodes[root(p.node)]
                if isSame(f.rect) && (old.type == f.type || ScreenReader.covers(p.rect, f.rect))
                    || old.type == f.type && Self.isSameValue(old.values[0].value, f.values[0].value, old.type) {
                    join(p.node, node)
                }
            }
            // A key frame can differ from the video at its time; then it says nothing about the video before it.
            return Place(since: file == nil || isSame(f.rect) ? since?(f.rect) ?? t : t, t: t, file: file, rect: f.rect, node: node)
        }
        places += new
        // Same item, and hidden as far: a reading of half the value doesn't cover the rest.
        func isCovered(_ p: Place, by others: [Place]) -> Bool {
            others.contains { root($0.node) == root(p.node) && padded($0.rect).contains(p.rect) }
        }
        if file != nil { return previous + new.filter { isSame($0.rect) && !isCovered($0, by: previous) } }
        let carried = previous.filter { isSame($0.rect) && !isCovered($0, by: new) }
            .map { Place(since: $0.since, t: t, file: nil, rect: $0.rect, node: $0.node) }
        places += carried
        return new + carried
    }

    /// The picture hasn't changed since the last one that was read.
    mutating func repeated(_ last: [Place], t: Double) -> [Place] {
        let new = last.map { Place(since: $0.since, t: t, file: nil, rect: $0.rect, node: $0.node) }
        places += new
        return new
    }

    /// Found in a text. `t` nil: the title.
    mutating func add(_ type: SensitiveType, _ value: Secret, textAt t: Double?) {
        let node = node(type, [value], isCut: false)
        textTimes[node, default: []] += t.map { [$0] } ?? []
    }

    private mutating func node(_ type: SensitiveType, _ values: [Secret], isCut: Bool) -> Int {
        let keys = values.map { Key(type: type, value: Self.canonical($0.value, type)) }
        let node: Int
        if let old = keys.compactMap({ known[$0] }).first {
            node = root(old)
            nodes[node].values += values.filter { !nodes[node].values.contains($0) }
        } else {
            node = nodes.count
            nodes.append(Node(parent: node, type: type, values: values, isCut: isCut))
        }
        for key in keys { if let other = known[key] { join(other, node) } else { known[key] = node } }
        return node
    }

    private func root(_ n: Int) -> Int {
        var n = n
        while nodes[n].parent != n { n = nodes[n].parent }
        return n
    }

    private mutating func join(_ a: Int, _ b: Int) {
        var a = root(a), b = root(b)
        guard a != b else { return }
        // The better reading names the item: a whole value over a cut one, then the longer (typed on), then the first.
        let (x, y) = (nodes[a], nodes[b])
        if x.isCut && !y.isCut || x.isCut == y.isCut && y.values[0].value.count > x.values[0].value.count { swap(&a, &b) }
        nodes[b].parent = a
        nodes[a].type = min(x.type, y.type)
        nodes[a].values += nodes[b].values.filter { !nodes[a].values.contains($0) }
    }

    // MARK: The same value

    /// The value without what text recognition mixes up (0 and O, 1 and l and I, capitals) and, for a number, without its separators.
    static func canonical(_ value: String, _ type: SensitiveType) -> String {
        if type == .phone || type == .card { return value.filter(\.isNumber) }
        return String(value.lowercased().replacingOccurrences(of: "@@", with: "@").compactMap { c in
            switch c {
            case "o": "0"
            case "i", "l", "|", "!": "1"
            case "s": "5"
            case "z": "2"
            case "b": "8"
            case _ where c.isWhitespace: nil
            default: c
            }
        })
    }

    /// Two readings on the same spot, one picture later, of pixels that did change. One value being typed (one begins with the
    /// other), or a long key with a few letters misread. Two addresses in a scrolling list differ by as little, so they don't count.
    static func isSameValue(_ a: String, _ b: String, _ type: SensitiveType) -> Bool {
        let a = Array(canonical(a, type)), b = Array(canonical(b, type)), short = min(a.count, b.count), long = max(a.count, b.count)
        guard short > 0 else { return false }
        if a.prefix(short) == b.prefix(short) { return true }
        guard type == .key || type == .env, short >= 16, long - short <= long / 5 else { return false }
        return distance(a, b) <= long / 5
    }

    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let next = min(row[j] + 1, row[j - 1] + 1, diagonal + (a[i - 1] == b[j - 1] ? 0 : 1))
                (diagonal, row[j]) = (row[j], next)
            }
        }
        return row[b.count]
    }

    // MARK: Results

    var count: Int { Set(places.map { root($0.node) }).union(textTimes.keys.map(root)).count }

    /// Different items in a key frame or still, as hidden there.
    func count(in file: String) -> Int { Set(places(in: file).map { root($0.node) }).count }

    /// Its own file, the video at its time, and the samples on both sides.
    private func places(in file: String) -> [Place] {
        guard let t = pictures[file]?.t else { return [] }
        let from = before(t) ?? t, to = after(t) ?? t
        return places.filter { $0.file == file || $0.t >= from && $0.since <= to }
    }

    private func before(_ t: Double) -> Double? { samples.last { $0 < t } }
    private func after(_ t: Double) -> Double? { samples.first { $0 > t } }

    /// In the order they appear.
    func items() -> [SecureItem] {
        let seen = Dictionary(grouping: places, by: { root($0.node) }), said = Dictionary(grouping: textTimes.keys, by: root)
        return Set(seen.keys).union(said.keys).map { node in
            let places = seen[node] ?? [], texts = (said[node] ?? []).flatMap { textTimes[$0] ?? [] }
            return SecureItem(id: node, type: nodes[node].type, masked: SensitiveText.mask(nodes[node].values[0].value), values: nodes[node].values,
                              covers: covers(places), times: Array(Set((places.map(\.since).min().map { [$0] } ?? []) + texts)).sorted())
        }.sorted { a, b in
            (a.times.first ?? 0, a.covers.first?.rect.minY ?? 2, a.covers.first?.rect.minX ?? 0, a.id)
                < (b.times.first ?? 0, b.covers.first?.rect.minY ?? 2, b.covers.first?.rect.minX ?? 0, b.id)
        }
    }

    /// Each place is hidden from the sample before it appeared to the sample after it; places that stay put become one cover.
    private func covers(_ places: [Place]) -> [SecureCover] {
        var out: [SecureCover] = []
        for p in places.sorted(by: { ($0.since, $0.t) < ($1.since, $1.t) }) {
            let rect = padded(p.rect), start = before(p.since) ?? 0, end = after(p.t) ?? .infinity
            func near(_ a: CGRect, _ b: CGRect) -> Bool {
                max(abs(a.minX - b.minX), abs(a.maxX - b.maxX), abs(a.minY - b.minY), abs(a.maxY - b.maxY)) < 0.003
            }
            if let i = out.lastIndex(where: { near($0.rect, rect) && $0.end >= start }) {
                out[i].rect = out[i].rect.union(rect)
                out[i].end = max(out[i].end, end)
            } else {
                out.append(SecureCover(rect: rect, start: start, end: end, seen: p.since))
            }
        }
        // Text that scrolls is seen in two samples at two heights and passes everything between them.
        var video = Dictionary(grouping: places.filter { $0.file == nil }, by: \.t)
        for p in places.sorted(by: { $0.t < $1.t }) where p.file == nil && p.since < p.t {
            for s in samples.reversed() where s < p.t {
                guard s >= p.since, video[s] == nil else { break }
                video[s] = [p]
            }
        }
        for (a, b) in zip(samples, samples.dropFirst()) {
            guard let p = video[a], let q = video[b], p.count == 1, q.count == 1, !ScreenReader.samePlace(p[0].rect, q[0].rect) else { continue }
            let from = p[0].rect, to = q[0].rect
            if abs(from.minX - to.minX) < 0.01 || abs(from.minY - to.minY) < 0.01 {
                out.append(SecureCover(rect: padded(from.union(to)), start: a, end: b, seen: a))
            }
        }
        return out
    }

    /// Vision's boxes are tight and sometimes a letter short: half the text's height at the sides, a quarter above and below.
    private func padded(_ r: CGRect) -> CGRect {
        r.insetBy(dx: -r.height * aspect / 2, dy: -r.height / 4).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// What to hide in each key frame and still. Files with nothing to hide aren't in it.
    func boxes(ticked: Set<Int>, areas: [SecureArea]) -> [String: [CGRect]] {
        var out: [String: [CGRect]] = [:]
        for (file, picture) in pictures {
            let found = places(in: file).filter { ticked.contains(root($0.node)) }.map { padded($0.rect) }
            let drawn = areas.filter { $0.start <= picture.latest && $0.end > picture.t }.map(\.rect)
            if !found.isEmpty || !drawn.isEmpty { out[file] = found + drawn }
        }
        return out
    }
}
