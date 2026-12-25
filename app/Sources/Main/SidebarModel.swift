import Foundation

/// One row of the main window's list (046): a recording or meeting, finished or still processing.
struct SidebarItem: Identifiable, Equatable {
    enum State: Equatable {
        /// Still processing: the current step ("Transcribing…") stands in for the size.
        case processing(String)
        case ready, failed
    }

    let id: String
    /// `.recording` or `.meeting`: the section it is listed in.
    let kind: PackageKind
    let title: String
    let createdAt: Date
    let durationSec: Double
    let state: State
    let sizeBytes: Int64
    /// A recording with marks (034); nil otherwise.
    let marks: MarkState?
    let url: URL
    /// 047: its Make Secure run, while that locks it; the row shows how far it is.
    var secure: SecureJob?
    /// 021: its Claude Code run, which shows in place of the length.
    var run: RunState?

    var isProcessing: Bool { if case .processing = state { true } else { false } }
    /// Processing or being secured.
    var isBusy: Bool { isProcessing || secure != nil }
    var canDelete: Bool { !isBusy && run?.isLive != true }
    /// Why it can't be deleted, or nil.
    var lock: String? { isBusy ? "Processing, can’t delete yet" : canDelete ? nil : "Claude is working on it, can’t delete yet" }
}

/// A section of the list: its items grouped under day headings, newest first, processing ones first.
struct SidebarSection: Equatable {
    struct Day: Equatable {
        let title: String
        let items: [SidebarItem]
    }

    let kind: PackageKind
    let items: [SidebarItem]
    let days: [Day]

    var title: String { kind == .meeting ? "Meetings" : "Recordings" }
}

/// The list's contents, kept apart from the views so they can be tested.
@MainActor
enum SidebarModel {
    static let kinds: [PackageKind] = [.recording, .meeting]

    /// Processing jobs (newest first) and the library's finished packages, those being secured among them.
    static func items(recordings: [Recording], meetings: [MeetingEntry], jobs: [ProcessingJob], securing: [SecureJob] = [],
                      runs: [String: RunState] = [:]) -> [SidebarItem] {
        func secure(_ id: String) -> SecureJob? { securing.first { $0.isLocked && $0.itemID == id } }
        let processing = jobs.filter { !$0.isFinished }.map { job in
            SidebarItem(id: job.itemID, kind: job.isMeeting ? .meeting : .recording,
                        title: job.manifest?.title ?? job.meeting?.title ?? AfterRecordingView.heading(job),
                        createdAt: job.createdAt ?? .now, durationSec: job.durationSec, state: .processing(step(job)),
                        sizeBytes: 0, marks: nil, url: job.folder)
        }
        let ids = Set(processing.map(\.id))
        let recs = recordings.filter { !ids.contains($0.id) }.map { r in
            SidebarItem(id: r.id, kind: .recording, title: r.manifest.title, createdAt: r.manifest.createdAt,
                        durationSec: r.manifest.durationSec, state: r.manifest.status == .failed ? .failed : .ready,
                        sizeBytes: r.sizeBytes, marks: r.hasMarks ? r.markState : nil, url: r.url, secure: secure(r.id), run: runs[r.id])
        }
        let meets = meetings.filter { !ids.contains($0.id) }.map { m in
            SidebarItem(id: m.id, kind: .meeting, title: m.manifest.title, createdAt: m.manifest.createdAt,
                        durationSec: m.manifest.durationSec, state: m.manifest.status == .failed ? .failed : .ready,
                        sizeBytes: m.sizeBytes, marks: nil, url: m.url, secure: secure(m.id), run: runs[m.id])
        }
        return processing + recs + meets
    }

    /// "Saving…", "Picking key frames…", "Transcribing…", …: the step a processing item is on.
    static func step(_ job: ProcessingJob) -> String {
        if job.isFinishing { return "Saving…" }
        switch job.step {
        case nil, .frames?: return "Picking key frames…"
        case .transcript?: return "Transcribing…"
        case .matching?: return "Matching marks…"
        case .speakers?: return "Telling voices apart…"
        case .package?: return "Packaging…"
        }
    }

    /// Recordings then Meetings, each newest first with processing items on top, grouped by day. With a query, only
    /// items whose title or transcript (`text`) contains it, case-insensitive; sections with no match are left out.
    /// `shows` is the project filter (021), given an item's id.
    static func sections(_ items: [SidebarItem], query: String = "", text: (SidebarItem) -> String = { _ in "" },
                         shows: (String) -> Bool = { _ in true }, now: Date = .now) -> [SidebarSection] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return kinds.compactMap { kind in
            let mine = items.filter { item in
                item.kind == kind && shows(item.id) && (q.isEmpty || item.title.localizedCaseInsensitiveContains(q) || text(item).localizedCaseInsensitiveContains(q))
            }
            .sorted { a, b in
                a.isProcessing != b.isProcessing ? a.isProcessing : a.createdAt > b.createdAt
            }
            if !q.isEmpty && mine.isEmpty { return nil }
            var days: [SidebarSection.Day] = []
            for item in mine {
                // A processing item stays in the first group, whatever its date, so it heads the section.
                let title = item.isProcessing ? day(now, now: now) : day(item.createdAt, now: now)
                if days.last?.title == title {
                    days[days.count - 1] = .init(title: title, items: days[days.count - 1].items + [item])
                } else {
                    days.append(.init(title: title, items: [item]))
                }
            }
            return SidebarSection(kind: kind, items: mine, days: days)
        }
    }

    /// "Today", "Yesterday", else "Thu, Dec 17".
    static func day(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    /// What to say when nothing is listed: for a search, else for a project filter (B-059). An empty library has its own line.
    static func message(_ sections: [SidebarSection], of items: [SidebarItem], query: String, filter: ProjectFilter, project: String) -> String? {
        guard sections.allSatisfy(\.items.isEmpty) else { return nil }
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { return "Nothing matches “\(query)”." }
        if items.isEmpty { return nil }
        return switch filter {
        case .all: nil
        case .none: "Every item has a project."
        case .project: "Nothing in “\(project)” yet."
        }
    }

    /// "17 items · 1.2 GB", or with a project filter "5 of 17 items · 214 MB". Unfinished items don't count yet.
    static func footer(_ items: [SidebarItem], filter: ProjectFilter = .all, shows: (String) -> Bool = { _ in true }) -> String {
        let finished = items.filter { !$0.isProcessing }, shown = finished.filter { shows($0.id) }
        let size = shown.reduce(Int64(0)) { $0 + $1.sizeBytes }.formatted(.byteCount(style: .file))
        return (filter == .all ? "" : "\(shown.count) of ") + "\(MainNav.items(finished.count)) · \(size)"
    }

    /// The rows ↑/↓ move through: open sections only.
    static func visibleIDs(_ sections: [SidebarSection], open: Set<PackageKind>) -> [String] {
        sections.filter { open.contains($0.kind) }.flatMap { $0.items.map(\.id) }
    }
}
