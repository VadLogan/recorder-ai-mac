import AppKit

/// A ready guide in the library (018), with its progress as last read from `progress.json`.
struct GuideItem: Identifiable, Equatable {
    var package: GuidePackage
    var url: URL
    var sizeBytes: Int64
    var id: String { package.manifest.id }
    var title: String { package.manifest.title }
    var marks: [Guide.Mark] { package.guide.marks }
    var progress: GuideProgress { package.progress }

    var doneCount: Int { marks.filter { progress.isDone($0.n) }.count }
    var state: GuideState { GuideState(done: doneCount, of: marks.count) }
    /// Marks still to do, in order.
    var left: [Int] { marks.map(\.n).filter { !progress.isDone($0) } }

    /// `/recorder:guide <id> <n…>`; mark numbers are plain arguments (contract). Nil when nothing is left.
    var promptForLeft: String? { left.isEmpty ? nil : GuideItem.prompt(id, marks: left) }
    var promptForAll: String { GuideItem.prompt(id, marks: []) }

    static func prompt(_ id: String, marks: [Int]) -> String {
        (["/recorder:guide", id] + marks.map(String.init)).joined(separator: " ")
    }

    /// "Done · by Claude, 13:58" / "Done · by you" / "To do".
    func status(of n: Int) -> String {
        guard let entry = progress.marks[String(n)], entry.done else { return "To do" }
        return entry.by == .claude ? "Done · by Claude, \(entry.at.formatted(date: .omitted, time: .shortened))" : "Done · by you"
    }

    /// Ticks or unticks marks by hand: `by: "user"`, other entries kept. Reads `progress.json` fresh first,
    /// since Claude may have written it since the menu last read it, and replaces it atomically.
    func set(_ marks: [Int], done: Bool, now: Date = .now) throws {
        var progress = try GuideProgress.load(from: url)
        for n in marks { progress.marks[String(n)] = .init(done: done, by: .user, at: now) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(progress).write(to: url.appendingPathComponent("progress.json"), options: .atomic)
    }
}

/// Design 018/15: done, partly done or not started, always with text.
enum GuideState: Equatable {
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

    /// Coloured, not a template: NSMenu would otherwise draw the done tick in the text colour.
    var menuImage: NSImage {
        let color: NSColor = self == .done ? .systemGreen : .secondaryLabelColor
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: text)!
            .withSymbolConfiguration(.init(paletteColors: [color]))!
        image.isTemplate = false
        return image
    }
}

extension Library {
    /// Ready guides, newest first. Recordings, `.partial` folders and broken packages are skipped.
    nonisolated static func scanGuides(_ root: URL) -> [GuideItem] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return dirs.compactMap { dir -> GuideItem? in
            guard let package = try? GuidePackage.load(from: dir), package.manifest.status == .ready else { return nil }
            return GuideItem(package: package, url: dir, sizeBytes: size(of: dir))
        }
        .sorted { $0.package.manifest.createdAt > $1.package.manifest.createdAt }
    }
}
