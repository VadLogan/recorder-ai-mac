import Foundation

/// A recording's marks (031) with their progress as last read from `progress.json`: menu text, prompts, ticking by hand.
extension Recording {
    var hasMarks: Bool { !marks.isEmpty }
    var doneCount: Int { marks.filter { progress.isDone($0.n) }.count }
    var markState: MarkState { MarkState(done: doneCount, of: marks.count) }
    /// Marks still to do, in order.
    var left: [Int] { marks.map(\.n).filter { !progress.isDone($0) } }

    /// `/recorder:last <id> <n…>`; mark numbers are plain arguments (contract). Nil when nothing is left.
    var promptForLeft: String? { left.isEmpty ? nil : Self.prompt(id, marks: left) }
    var promptForAll: String { Self.prompt(id, marks: []) }

    /// `id` nil is the latest recording: `/recorder:last 2`.
    static func prompt(_ id: String?, marks: [Int]) -> String {
        (["/recorder:last"] + [id].compactMap { $0 } + marks.map(String.init)).joined(separator: " ")
    }

    func status(of n: Int) -> String { progress.status(of: n) }

    /// Ticks or unticks marks by hand (`by: "user"`).
    func set(_ marks: [Int], done: Bool, now: Date = .now) throws { try MarkProgress.set(marks, done: done, in: url, now: now) }
}

extension MarkProgress {
    /// "Done · by Claude, 13:58" / "Done · by you" / "To do".
    func status(of n: Int) -> String {
        guard let entry = marks[String(n)], entry.done else { return "To do" }
        return entry.by == .claude ? "Done · by Claude, \(entry.at.formatted(date: .omitted, time: .shortened))" : "Done · by you"
    }

    /// Ticks or unticks marks by hand: `by: "user"`, other entries kept. Reads `progress.json` fresh first, since Claude
    /// may have written it since it was last read, and replaces it atomically.
    @discardableResult
    static func set(_ marks: [Int], done: Bool, in dir: URL, now: Date = .now) throws -> MarkProgress {
        try SecureFolder.assertUnlocked(dir)
        var progress = try load(from: dir)
        for n in marks { progress.marks[String(n)] = .init(done: done, by: .user, at: now) }
        try PackageWriter.writeJSON(progress, dir, "progress")
        return progress
    }
}

/// Design 034/5: done, partly done or not started, always with text.
enum MarkState: Equatable {
    case notStarted(of: Int), partial(Int, of: Int), done

    init(done: Int, of total: Int) {
        self = done >= total ? .done : done == 0 ? .notStarted(of: total) : .partial(done, of: total)
    }

    var text: String {
        switch self {
        case .done: "Done"
        case let .partial(d, n): "\(d) of \(n) done"
        case let .notStarted(n): "0 of \(n) done"
        }
    }

    var symbol: String {
        switch self {
        case .done: "checkmark.circle.fill"
        case .partial: "circle.lefthalf.filled"
        case .notStarted: "circle"
        }
    }
}
