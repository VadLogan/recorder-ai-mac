import Foundation

/// 047: one Make Secure run on a finished recording or meeting, from the button to Finish or Cancel. The card, the key-frame
/// strip and the sidebar row read it. What it finds stays in memory, and only masked values are meant for the screen.
@Observable @MainActor
final class SecureJob: Identifiable, Equatable {
    nonisolated static func == (a: SecureJob, b: SecureJob) -> Bool { a === b }

    enum State: Equatable {
        /// Another check is running. Claude can't open this one already.
        case waiting
        case checking, checkingTexts
        case review
        case blurring
        /// Done; `hidden` 0 is "Checked · nothing hidden".
        case secured(hidden: Int)
        /// The original is `ready` again, except when it couldn't be deleted after the swap (the reason says so).
        case failed(String)
        case cancelled
    }

    nonisolated let dir: URL
    nonisolated var id: String { dir.lastPathComponent }
    let options: SecureOptions
    private(set) var state = State.waiting
    /// From Make Secure until Finish or Cancel: Claude can't open the package, the library leaves it out, and nothing else may
    /// change it. Still true after an error only when the package couldn't be put back.
    private(set) var isLocked = false
    /// The item as the library had it, for the lists meanwhile: one of the two.
    private(set) var recording: Recording?
    private(set) var meeting: MeetingEntry?
    var itemID: String { recording?.id ?? meeting?.id ?? id }
    /// "Frame `done` of `total`", for checking and for blurring. 0 for Audio only.
    private(set) var done = 0
    private(set) var total = 0
    /// How far in the video the check, and then the blurring, is.
    private(set) var time = 0.0
    /// Different things found so far.
    private(set) var found = 0
    /// Items in each key frame and still (`frames/0001.jpg`) that is checked; 0 is a green tick.
    private(set) var results: [String: Int] = [:]
    /// The video is smaller than the screen was: "Small text may be missed".
    private(set) var isSmall = false
    /// The review's list.
    private(set) var items: [SecureItem] = []
    private(set) var areas: [SecureArea] = []

    /// What Finish will hide: "Blur n and Finish".
    var selected: Int { items.count(where: \.isTicked) + areas.count }
    var isRunning: Bool {
        switch state {
        case .waiting, .checking, .checkingTexts, .review, .blurring: true
        case .secured, .failed, .cancelled: false
        }
    }

    @ObservationIgnored private var findings: SecureFindings?
    @ObservationIgnored private var package: SecurePackage?
    /// Locked while the job runs.
    @ObservationIgnored private var folder: SecureFolder?
    /// The new version is in place and only the original is left to delete.
    @ObservationIgnored private var isSwapped = false
    /// Tests wait for it.
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private unowned let queue: SecureQueue

    fileprivate init(_ dir: URL, options: SecureOptions, queue: SecureQueue) {
        self.dir = dir
        self.options = options
        self.queue = queue
    }

    // MARK: Review

    func tick(_ id: SecureItem.ID, _ on: Bool) {
        guard state == .review, let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].isTicked = on
    }

    func add(_ area: SecureArea) {
        if state == .review, !areas.contains(where: { $0.id == area.id }) { areas.append(area) }
    }

    /// Its times or its rectangle were edited.
    func update(_ area: SecureArea) {
        guard state == .review, let i = areas.firstIndex(where: { $0.id == area.id }) else { return }
        areas[i] = area
    }

    func removeArea(_ id: SecureArea.ID) {
        if state == .review { areas.removeAll { $0.id == id } }
    }

    // MARK: Running

    /// Locks the package at once, so Claude can't open it from here on, and checks it when its turn comes.
    fileprivate func start() {
        (done, total, time, found, results, isSwapped) = (0, 0, 0, 0, [:], false)
        let path = dir.standardizedFileURL.path
        recording = queue.library.recordings.first { $0.url.standardizedFileURL.path == path } ?? recording
        meeting = queue.library.meetings.first { $0.url.standardizedFileURL.path == path } ?? meeting
        do {
            folder = try SecureFolder(dir)
        } catch {
            return state = .failed(error.localizedDescription)
        }
        isLocked = true
        queue.library.refresh()
        state = .waiting
        let previous = queue.last
        let task = Task { [weak self] in
            await previous?.value
            await self?.check()
        }
        (self.task, queue.last) = (task, task)
    }

    private func check() async {
        guard state == .waiting, !Task.isCancelled else { return }
        state = .checking
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Checking a recording")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        do {
            let package = try SecurePackage(dir)
            let result = try await SecureCheck.run(package, options) { [weak self] in self?.apply($0) }
            guard state == .checking || state == .checkingTexts else { return } // cancelled in the last moment
            // Try Again after a failed Finish: the choices made before still hold.
            let left = Set(items.filter { !$0.isTicked }.flatMap { item in item.values.map { [item.type.rawValue, $0.value] } })
            items = result.findings.items().map { item in
                var item = item
                item.isTicked = !item.values.contains { left.contains([item.type.rawValue, $0.value]) }
                return item
            }
            for file in results.keys { results[file] = result.findings.count(in: file) }
            (self.package, findings, isSmall, found, total) = (package, result.findings, result.isSmall, items.count, result.total)
            state = .review
        } catch {
            if !(error is CancellationError) { fail(error) }
        }
    }

    private func apply(_ event: SecureCheck.Event) {
        guard state == .checking || state == .checkingTexts else { return }
        switch event {
        case .picture(let n, let total, let t, let found, let file):
            (done, self.total, time, self.found) = (n, total, t, found)
            if let file { results[file.name] = file.count }
        case .texts: state = .checkingTexts
        }
    }

    /// Hides what is ticked, for good.
    func finish() {
        guard state == .review, let folder, let package, let findings else { return }
        let plan = SecurePlan(findings, items: items, areas: areas, options: options), total = total, before = queue.before
        guard !plan.isEmpty else {
            do {
                try SecureWriter.markChecked(package)
                return finished(hidden: 0)
            } catch { return fail(error) }
        }
        (state, done, time) = (.blurring, 0, 0)
        task = Task { [weak self] in
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Hiding parts of a recording")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                try await SecureWriter.build(package, plan, into: folder.building, total: total, before: before) { [weak self] n, t in
                    guard let self, n > done else { return }
                    (done, time) = (n, t)
                }
                try Task.checkCancellation()
                try before(.swap)
                try await Self.swap(folder)
                self?.swapped()
                try before(.delete)
                try await Self.delete(folder)
                self?.finished(hidden: plan.hidden.reduce(0) { $0 + $1.count })
            } catch {
                self?.fail(error)
            }
        }
    }

    // Off the main actor: a long video takes a moment to reach the disk.
    private nonisolated static func swap(_ folder: SecureFolder) async throws {
        try folder.takeProgress()
        try folder.swap()
    }

    private nonisolated static func delete(_ folder: SecureFolder) async throws { try folder.deleteOriginal() }

    private func swapped() {
        isSwapped = true
        queue.replaced(dir)
    }

    private func finished(hidden: Int) {
        drop()
        (state, isLocked) = (.secured(hidden: hidden), false)
        queue.library.refresh()
    }

    /// Checking, waiting, in the review and, until the swap, while blurring. After an error it closes the card.
    func cancel() {
        switch state {
        case .waiting, .checking, .checkingTexts, .review:
            task?.cancel() // it only reads
            end(.cancelled)
        case .blurring: task?.cancel() // it writes: it cleans up itself once it has stopped
        case .failed:
            drop()
            state = .cancelled
        case .secured, .cancelled: break
        }
    }

    /// After an error: checks again from the start, or, when only the original was left to delete, deletes that.
    func retry() {
        guard case .failed = state else { return }
        guard isSwapped, let folder else { return start() }
        do {
            try folder.deleteOriginal()
            finished(hidden: selected)
        } catch { state = .failed(error.localizedDescription) }
    }

    private func fail(_ error: Error) {
        if isSwapped {
            let left = error as? SecureError ?? .originalLeft(error.localizedDescription)
            (state, isLocked) = (.failed(left.localizedDescription), false)
        } else {
            end(error is CancellationError ? .cancelled : .failed(error.localizedDescription))
        }
    }

    /// Back to the original.
    private func end(_ state: State) {
        do {
            try folder?.restore()
            (self.state, isLocked) = (state, false)
        } catch {
            self.state = .failed("The recording couldn't be put back in the list: \(error.localizedDescription) Quit and open Recorder to try again.")
        }
        let choices = (items, areas)
        drop()
        if case .failed = state { (items, areas) = choices }
        queue.library.refresh()
    }

    /// Nothing found stays in memory longer than needed; the folder is unlocked.
    private func drop() {
        (folder, package, findings, items, areas) = (nil, nil, nil, [], [])
    }
}

/// 047: the Make Secure runs. One check at a time; the next starts when it is done, not when it is reviewed.
@Observable @MainActor
final class SecureQueue {
    /// Newest last. A finished one stays until the item is checked again or the app quits, so its card can say how it ended.
    private(set) var jobs: [SecureJob] = []
    @ObservationIgnored fileprivate var last: Task<Void, Never>?
    @ObservationIgnored let library: Library
    /// The package in this folder was replaced: whoever keeps its texts, pictures or player must let go of them.
    @ObservationIgnored var onReplaced: (URL) -> Void = { _ in }
    /// Tests make each step fail here.
    @ObservationIgnored var before: @Sendable (SecureWriter.Step) throws -> Void = { _ in }

    init(library: Library) { self.library = library }

    func job(_ id: String) -> SecureJob? { jobs.last { $0.id == id } }

    /// The library's, and in their places the locked ones, which it leaves out.
    var recordings: [Recording] { Self.merge(library.recordings, jobs.filter(\.isLocked).compactMap(\.recording), by: \.manifest.createdAt) }
    var meetings: [MeetingEntry] { Self.merge(library.meetings, jobs.filter(\.isLocked).compactMap(\.meeting), by: \.manifest.createdAt) }

    private static func merge<T: Identifiable>(_ listed: [T], _ locked: [T], by date: (T) -> Date) -> [T] {
        let missing = locked.filter { item in !listed.contains { $0.id == item.id } }
        return missing.isEmpty ? listed : (listed + missing).sorted { date($0) > date($1) }
    }

    /// What earlier runs hid in the package in `dir`, as its manifest says; nil: never checked.
    func redactions(_ dir: URL) -> [Redaction]? {
        let path = dir.standardizedFileURL.path
        return recordings.first { $0.url.standardizedFileURL.path == path }?.manifest.redactions
            ?? meetings.first { $0.url.standardizedFileURL.path == path }?.manifest.redactions
    }

    /// The button. One that already runs is returned as it is.
    @discardableResult
    func secure(_ dir: URL, options: SecureOptions = SecureOptions()) -> SecureJob {
        if let job = job(dir.lastPathComponent), job.isRunning { return job }
        jobs.removeAll { $0.id == dir.lastPathComponent }
        let job = SecureJob(dir, options: options, queue: self)
        jobs.append(job)
        job.start()
        return job
    }

    fileprivate func replaced(_ dir: URL) {
        library.replaced(dir)
        onReplaced(dir)
    }
}
