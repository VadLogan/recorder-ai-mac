import Foundation
import os

private let log = Logger(subsystem: "io.github.vadlogan.recorder", category: "projects")

/// A folder the user runs Claude Code in (021): reported by an MCP server, or added by hand.
struct Project: Codable, Equatable, Identifiable {
    let path: String
    var name: String
    var lastUsedAt: Date
    var id: String { path }

    /// "~/work/shop-web".
    var shortPath: String { (path as NSString).abbreviatingWithTildeInPath }
    var exists: Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
    }

    static func defaultName(_ path: String) -> String { (path as NSString).lastPathComponent }
}

/// The project a recording or meeting is about; `path` nil is "No project" picked by hand.
struct ProjectLink: Codable, Equatable {
    var path: String?
    /// The user's pick, which an agent reading the item never changes.
    var manual: Bool

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path) // null, not left out
        try c.encode(manual, forKey: .manual)
    }
}

/// Spec 021: the projects and which item belongs to which, kept in `projects.json` and fed by `AgentMonitor`.
@Observable @MainActor
final class ProjectStore {
    fileprivate struct Contents: Codable, Equatable {
        /// Last used first.
        var projects: [Project] = []
        var links: [String: ProjectLink] = [:]
        /// When the user removed a project: only a session started later brings it back.
        var removed: [String: Date] = [:]
        /// How many lines of `reads.jsonl` were taken in, so an old read can't undo what the user did since.
        var readsSeen = 0
        /// Projects the user lets Claude Code work in, for the Claude view; `claude -p` doesn't ask (021). Absent in older files.
        var trusted: [String]?
        /// The mode picked last for a project; Manual without one (021). Absent in older files.
        var modes: [String: RunMode]?
    }

    let agent: AgentMonitor
    /// Choose Folder… and Add Folder…; tests pass their own.
    @ObservationIgnored var pickFolder: @MainActor () -> URL? = { ProjectFolder.pick() }
    private var contents = Contents()
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let now: () -> Date

    init(file: URL, agent: AgentMonitor, now: @escaping () -> Date = Date.init) {
        self.file = file
        self.agent = agent
        self.now = now
        if let data = try? Data(contentsOf: file) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            do { contents = try decoder.decode(Contents.self, from: data) } catch {
                // Kept beside the new one rather than written over.
                log.error("projects.json can't be read: \(error, privacy: .public)")
                let aside = file.deletingPathExtension().appendingPathExtension("damaged.json")
                try? FileManager.default.removeItem(at: aside)
                try? FileManager.default.moveItem(at: file, to: aside)
            }
        }
        update(from: AgentSnapshot(), to: agent.snapshot)
        agent.onChange = { [weak self] in self?.update(from: $0, to: $1) }
    }

    /// Last used first.
    var projects: [Project] { contents.projects }
    /// Those whose folder is there: the hand-off card's menu.
    var available: [Project] { projects.filter(\.exists) }
    func project(at path: String) -> Project? { projects.first { $0.path == path } }

    /// The project an item is linked to; nil for "No project" and for an item without a link.
    func project(of item: String) -> Project? { contents.links[item]?.path.flatMap(project(at:)) }
    func link(of item: String) -> ProjectLink? { contents.links[item] }
    /// What the hand-off card shows: the item's own project or "No project" (nil); without a link, the last-used project.
    func suggested(for item: String) -> Project? { link(of: item) == nil ? available.first : project(of: item) }

    /// Live sessions working in the project.
    func sessions(in path: String) -> Int { agent.snapshot.processes.filter { $0.project == path }.count }

    // MARK: What the user does

    /// Picks a listed project for an item, or "No project" (nil).
    func link(_ item: String, to path: String?) {
        change { $0.links[item] = ProjectLink(path: path, manual: true) }
    }

    /// Adds a folder by hand; one that is listed already stays as it is.
    func add(_ path: String) {
        guard project(at: path) == nil else { return }
        change {
            $0.removed[path] = nil
            $0.projects.append(Project(path: path, name: Project.defaultName(path), lastUsedAt: time))
        }
    }

    /// A blank name goes back to the folder's.
    func rename(_ path: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        change { c in
            guard let i = c.projects.firstIndex(where: { $0.path == path }) else { return }
            c.projects[i].name = name.isEmpty ? Project.defaultName(path) : name
        }
    }

    /// Forgets the project and its links, never the files.
    func remove(_ path: String) {
        change {
            $0.projects.removeAll { $0.path == path }
            $0.links = $0.links.filter { $0.value.path != path }
            $0.removed[path] = time
            $0.trusted?.removeAll { $0 == path }
            $0.modes?[path] = nil
        }
    }

    /// Trust and Start was pressed for the project.
    func isTrusted(_ path: String) -> Bool { contents.trusted?.contains(path) == true }
    func trust(_ path: String) {
        guard !isTrusted(path) else { return }
        change { $0.trusted = ($0.trusted ?? []) + [path] }
    }

    /// The permission mode the project's next run starts in.
    func mode(of path: String) -> RunMode { contents.modes?[path] ?? .manual }
    func setMode(_ mode: RunMode, of path: String) {
        guard mode != self.mode(of: path) else { return }
        change { $0.modes = ($0.modes ?? [:]).merging([path: mode]) { $1 } }
    }

    /// A deleted item's link goes; Undo puts it back.
    func dropLink(of item: String) -> ProjectLink? {
        let link = link(of: item)
        change { $0.links[item] = nil }
        return link
    }

    func restore(_ link: ProjectLink, of item: String) {
        guard link.path == nil || project(at: link.path!) != nil else { return } // removed meanwhile
        change { $0.links[item] = link }
    }

    // MARK: What the agents report

    private func update(from old: AgentSnapshot, to new: AgentSnapshot) {
        change { c in
            for session in new.processes {
                if let path = session.project { c.see(path, at: session.startedAt, sessionStart: true) }
            }
            // A session that ended was in use until now.
            let live = Set(new.processes.map(\.pid))
            for session in old.processes where !live.contains(session.pid) {
                if let i = c.projects.firstIndex(where: { $0.path == session.project }) { c.projects[i].lastUsedAt = time }
            }
            if new.reads.count < c.readsSeen { c.readsSeen = 0 } // reads.jsonl was deleted
            for read in new.reads.dropFirst(c.readsSeen) {
                guard let path = read.project, c.see(path, at: read.at, sessionStart: false) else { continue }
                if c.links[read.id]?.manual != true { c.links[read.id] = ProjectLink(path: path, manual: false) }
            }
            c.readsSeen = new.reads.count
        }
    }

    /// Whole seconds, as `projects.json` and the server keep them.
    private var time: Date { Date(timeIntervalSince1970: now().timeIntervalSince1970.rounded(.down)) }

    private func change(_ body: (inout Contents) -> Void) {
        var new = contents
        body(&new)
        guard new != contents else { return }
        new.projects.sort { ($1.lastUsedAt, $0.path) < ($0.lastUsedAt, $1.path) }
        contents = new
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(contents).write(to: file, options: .atomic)
        } catch { log.error("projects.json can't be written: \(error, privacy: .public)") }
    }
}

private extension ProjectStore.Contents {
    /// A session or a read in `path`: adds the project or moves its last use on. False for one the user removed, unless
    /// this session started after that.
    @discardableResult
    mutating func see(_ path: String, at date: Date, sessionStart: Bool) -> Bool {
        if let i = projects.firstIndex(where: { $0.path == path }) {
            projects[i].lastUsedAt = max(projects[i].lastUsedAt, date)
            return true
        }
        if let gone = removed[path] {
            guard sessionStart, date > gone else { return false }
            removed[path] = nil
        }
        projects.append(Project(path: path, name: Project.defaultName(path), lastUsedAt: date))
        return true
    }
}

extension Library {
    /// `<recordings>/../projects.json`, beside the agent folder.
    var projectsFile: URL { root.deletingLastPathComponent().appending(path: "projects.json", directoryHint: .notDirectory) }
}
