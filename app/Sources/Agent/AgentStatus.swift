import AppKit

/// One line of `agent/reads.jsonl`, appended by the MCP server after each successful `get_recording`.
struct AgentRead: Codable, Equatable, Sendable {
    var id: String
    var at: Date
    var frames: Int
}

/// One `agent/<pid>.json`, rewritten by a running MCP server.
struct AgentProcess: Codable, Equatable, Sendable {
    var pid: Int32
    var client: String?
    var startedAt: Date
    var reading: String?
}

enum AgentState: Equatable {
    case none
    case connected(client: String?, since: Date)
    case reading(client: String?, since: Date, id: String)

    var isConnected: Bool { self != .none }
    var readingID: String? { if case let .reading(_, _, id) = self { id } else { nil } }
    var since: Date? {
        switch self {
        case .none: nil
        case let .connected(_, since), let .reading(_, since, _): since
        }
    }

    /// `clientInfo.name` as shown to people; other agents' names are BL-07.
    var clientName: String {
        switch self {
        case .none: "Agent"
        case let .connected(client, _), let .reading(client, _, _):
            client == "claude-code" ? "Claude Code" : client ?? "Agent"
        }
    }

    /// The label next to the dot everywhere, so the state isn't told by colour alone.
    var title: String {
        switch self {
        case .none: "No agent connected"
        case .connected: "\(clientName) connected"
        case .reading: "Claude is reading a recording"
        }
    }

    var color: NSColor? {
        switch self {
        case .none: nil
        case .connected: .systemGreen
        case .reading: .systemBlue
        }
    }
}

struct AgentSnapshot: Equatable {
    var processes: [AgentProcess] = []
    var reads: [AgentRead] = []

    var state: AgentState {
        guard let first = processes.min(by: { $0.startedAt < $1.startedAt }) else { return .none }
        if let reader = processes.first(where: { $0.reading != nil }) {
            return .reading(client: reader.client, since: first.startedAt, id: reader.reading!)
        }
        return .connected(client: first.client, since: first.startedAt)
    }

    func lastRead(of id: String) -> AgentRead? { reads.last { $0.id == id } }
}

/// Watches the status folder the MCP server writes (`<recordings>/../agent`). The folder event catches a
/// short `reading`; the 2 s tick notices servers killed without cleanup and appends to `reads.jsonl`.
@Observable @MainActor
final class AgentMonitor {
    let dir: URL
    private(set) var snapshot = AgentSnapshot()
    /// No agent → connected. Not called for what was already there at launch.
    @ObservationIgnored var onConnect: ((AgentState) -> Void)?
    /// Each read appended after launch.
    @ObservationIgnored var onRead: ((AgentRead) -> Void)?
    @ObservationIgnored private let isAlive: @Sendable (Int32) -> Bool
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var timer: Timer?

    var state: AgentState { snapshot.state }

    /// Suffix for a recent item in the menu. In the title, not a badge: NSMenu always shows the title.
    func menuMark(_ id: String) -> String {
        if state.readingID == id { return "  ·  Reading…" }
        return snapshot.lastRead(of: id) == nil ? "" : "  ·  ✓ Read"
    }

    init(dir: URL, isAlive: @escaping @Sendable (Int32) -> Bool = AgentMonitor.isAlive) {
        self.dir = dir
        self.isAlive = isAlive
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        snapshot = Self.scan(dir, isAlive: isAlive)
        watch()
    }

    func refresh() {
        let new = Self.scan(dir, isAlive: isAlive)
        guard new != snapshot else { return }
        let old = snapshot
        snapshot = new
        if !old.state.isConnected, new.state.isConnected { onConnect?(new.state) }
        if new.reads.count > old.reads.count { new.reads[old.reads.count...].forEach { onRead?($0) } }
    }

    nonisolated static func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    /// Live servers and all well-formed reads. Status files of dead pids are deleted; malformed files and lines are skipped.
    // ponytail: re-reads all of reads.jsonl each tick; it is never trimmed (spec, Out of scope), track an offset if it grows large.
    nonisolated static func scan(_ dir: URL, isAlive: (Int32) -> Bool) -> AgentSnapshot {
        let fm = FileManager.default
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var snapshot = AgentSnapshot()
        for url in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url), let p = try? decoder.decode(AgentProcess.self, from: data) else { continue }
            if isAlive(p.pid) { snapshot.processes.append(p) } else { try? fm.removeItem(at: url) }
        }
        snapshot.processes.sort { $0.pid < $1.pid }
        if let text = try? String(contentsOf: dir.appendingPathComponent("reads.jsonl"), encoding: .utf8) {
            snapshot.reads = text.split(separator: "\n").compactMap { try? decoder.decode(AgentRead.self, from: Data($0.utf8)) }
        }
        return snapshot
    }

    private func watch() {
        let fd = open(dir.path, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
            source.setCancelHandler { close(fd) }
            source.resume()
            watcher = source
        }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        RunLoop.main.add(timer, forMode: .common) // keeps ticking while a menu is open
        self.timer = timer
    }

    /// Plugin install instructions, opened by "Connect Claude Code…" and "How to connect".
    static let connectHelp = URL(string: "https://github.com/VadLogan/recorder-ai-plugin#readme")!
}

extension Library {
    /// `<recordings>/../agent`, the folder the MCP server writes; outside the recordings folder so it is never listed.
    var agentDir: URL { root.deletingLastPathComponent().appending(path: "agent", directoryHint: .isDirectory) }
}

/// Status dots drawn as images, because menus and the menu bar only take images.
enum AgentDot {
    /// Filled dot, or the hollow grey ring for no agent (design 01).
    static func image(_ state: AgentState, size: CGFloat = 9) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            if let color = state.color {
                color.setFill()
                NSBezierPath(ovalIn: rect).fill()
            } else {
                NSColor.secondaryLabelColor.setStroke()
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
                ring.lineWidth = 1.5
                ring.stroke()
            }
            return true
        }
        image.accessibilityDescription = state.title
        return image
    }

    /// The record symbol with a status dot cut into its bottom-right corner. Nil for no agent: the plain template symbol stays.
    static func menuBarIcon(_ state: AgentState, symbol: String) -> NSImage? {
        guard let color = state.color,
              let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
              .withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) else { return nil }
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            // Drawn at display time, so labelColor follows the menu bar's light or dark appearance.
            let symbol = base.withSymbolConfiguration(.init(paletteColors: [.labelColor])) ?? base
            let s = symbol.size
            symbol.draw(in: NSRect(x: (rect.width - s.width) / 2, y: (rect.height - s.height) / 2, width: s.width, height: s.height))
            let dot = NSRect(x: rect.maxX - 7.4, y: 0.6, width: 6.4, height: 6.4)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.4, dy: -1.4)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            color.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Recorder, \(state.title)"
        return image
    }
}
