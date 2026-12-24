import SwiftUI
import XCTest
@testable import Recorder

/// Renders the 010 agent UI offscreen to PNGs for review (no screen-recording permission needed).
/// Skipped unless RECORDER_SNAPSHOTS names an output folder:
///   TEST_RUNNER_RECORDER_SNAPSHOTS=/tmp/shots xcodebuild test … -only-testing:RecorderTests/AgentSnapshotTests
final class AgentSnapshotTests: XCTestCase {
    let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("schema/fixtures/sample-recording")
    var base: URL!
    var out: URL!

    let titles = [("01JEB5R2X0Q8M4N7T9V3W6Y1Z3", "Checkout button does nothing", -300.0),
                  ("01JEB5R2X0Q8M4N7T9V3W6Y1Z2", "Filter resets on reload", -3600.0),
                  ("01JEB5R2X0Q8M4N7T9V3W6Y1Z1", "Onboarding copy typo", -86_400.0)]

    override func setUpWithError() throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: base.appendingPathComponent("agent"), withIntermediateDirectories: true)
        for (id, title, age) in titles {
            let dir = root.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: fixture, to: dir)
            let url = dir.appendingPathComponent("manifest.json")
            var m = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
            m["id"] = id
            m["title"] = title
            m["createdAt"] = iso(Date().addingTimeInterval(age))
            try JSONSerialization.data(withJSONObject: m).write(to: url)
        }
    }

    override func tearDownWithError() throws { if let base { try? FileManager.default.removeItem(at: base) } }

    func iso(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }

    /// `connected`/`reading` write a status file; reads go to reads.jsonl.
    @MainActor func agent(_ state: String, reads: [(String, Double)] = []) throws -> (Library, AgentMonitor) {
        let dir = base.appendingPathComponent("agent")
        for f in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) { try FileManager.default.removeItem(at: f) }
        if state != "none" {
            let reading = state == "reading" ? "\"\(titles[0].0)\"" : "null"
            let since = iso(Date().addingTimeInterval(-1800))
            try #"{"pid":4242,"client":"claude-code","startedAt":"\#(since)","reading":\#(reading)}"#
                .write(to: dir.appendingPathComponent("4242.json"), atomically: true, encoding: .utf8)
        }
        let lines = reads.map { #"{"id":"\#($0.0)","at":"\#(iso(Date().addingTimeInterval($0.1)))","frames":4}"# }
        try (lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("reads.jsonl"), atomically: true, encoding: .utf8)
        let library = Library(root: base.appendingPathComponent("recordings"))
        return (library, AgentMonitor(dir: library.agentDir, isAlive: { _ in true }))
    }

    @MainActor func snap(_ view: some View, _ size: NSSize, _ name: String, dark: Bool = false, toolbar: Bool = false) throws {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = toolbar ? "Recordings" : ""
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view)
        if toolbar { host.sceneBridgingOptions = [.toolbars, .title] }
        window.contentView = host
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        let frame = toolbar ? window.contentView!.superview! : window.contentView!
        let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)!
        frame.cacheDisplay(in: frame.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("\(name).png"))
        window.close()
    }

    /// The menu's first rows, laid out like NSMenu (an approximation: the real menu is drawn by AppKit).
    @MainActor func testMenuRows() throws {
        let read = [(titles[0].0, -120.0)]
        for (state, reads) in [("connected", read), ("reading", read), ("none", read)] {
            let (library, agent) = try agent(state, reads: reads)
            try snap(MenuMock(library: library, agent: agent), NSSize(width: 340, height: 230), "01-menu-\(state)")
        }
        let (library, agent) = try agent("connected")
        try snap(MenuMock(library: library, agent: agent), NSSize(width: 340, height: 200), "01-menu-connected-nothing-read")
    }

    @MainActor func testRecordingsWindow() throws {
        let reads = [(titles[1].0, -3000.0), (titles[0].0, -120.0)]
        for (state, dark) in [("connected", false), ("none", false), ("connected", true)] {
            let (library, agent) = try agent(state, reads: reads)
            let capture = CaptureController(library: library, installer: ModelInstaller(), agent: agent)
            capture.showMain(.item(titles[0].0))
            let window = try XCTUnwrap(capture.main)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: 1100, height: 1000))
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            let frame = window.contentView!.superview!
            let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)!
            frame.cacheDisplay(in: frame.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("02-main-\(state)\(dark ? "-dark" : "").png"))
            window.close()
        }
    }

    @MainActor func testSettingsGeneral() throws {
        let reads = [(titles[1].0, -3000.0), (titles[0].0, -120.0)]
        for (state, dark) in [("connected", false), ("none", false), ("connected", true)] {
            let (library, agent) = try agent(state, reads: reads)
            try snap(AgentPage(agent: agent, library: library, nav: MainNav(defaults: UserDefaults(suiteName: base.appendingPathComponent("preferences").path)!),
                               projects: ProjectStore(file: library.projectsFile, agent: agent), items: []),
                     NSSize(width: 720, height: 560), "03-settings-\(state)\(dark ? "-dark" : "")", dark: dark)
        }
    }
}

private struct MenuMock: View {
    let library: Library
    let agent: AgentMonitor

    var body: some View {
        let row = AgentMenuRow(agent: agent, library: library)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 8) {
                Image(nsImage: AgentDot.image(row.state)).padding(.top, 4)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title)
                    if let detail = row.detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary) }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 3)
            if row.state == .none { item("Connect Claude Code…").padding(.leading, 17) }
            Divider().padding(.vertical, 4)
            item("Start Recording")
            Divider().padding(.vertical, 4)
            Text("Recent").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 10)
            ForEach(MenuModel.recent(library: library, agent: agent), id: \.id) { r in
                item(r.text)
            }
        }
        .font(.system(size: 13))
        .padding(5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    func item(_ title: String) -> some View { Text(title).padding(.horizontal, 10).padding(.vertical, 2) }
}
