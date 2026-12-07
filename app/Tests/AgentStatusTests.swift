import XCTest
@testable import Recorder

final class AgentStatusTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func status(_ pid: Int32, reading: String? = nil, startedAt: String = "2026-12-07T13:58:00Z") throws {
        let json = #"{"pid":\#(pid),"client":"claude-code","startedAt":"\#(startedAt)","reading":\#(reading.map { "\"\($0)\"" } ?? "null")}"#
        try json.write(to: dir.appendingPathComponent("\(pid).json"), atomically: true, encoding: .utf8)
    }

    func reads(_ text: String) throws {
        try text.write(to: dir.appendingPathComponent("reads.jsonl"), atomically: true, encoding: .utf8)
    }

    let since = ISO8601DateFormatter().date(from: "2026-12-07T13:58:00Z")!

    func testNoFilesIsNoAgent() {
        XCTAssertEqual(AgentMonitor.scan(dir, isAlive: { _ in true }).state, .none)
    }

    func testLivePidIsConnected() throws {
        try status(ProcessInfo.processInfo.processIdentifier)
        let state = AgentMonitor.scan(dir, isAlive: AgentMonitor.isAlive).state
        XCTAssertEqual(state, .connected(client: "claude-code", since: since))
        XCTAssertEqual(state.title, "Claude Code connected")
    }

    func testDeadPidIsIgnoredAndDeleted() throws {
        try status(4242)
        XCTAssertEqual(AgentMonitor.scan(dir, isAlive: { _ in false }).state, .none)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("4242.json").path))
    }

    func testReadingFieldIsReadingState() throws {
        try status(1, startedAt: "2026-12-07T13:58:00Z")
        try status(2, reading: "01JE", startedAt: "2026-12-07T14:00:00Z")
        let state = AgentMonitor.scan(dir, isAlive: { _ in true }).state
        XCTAssertEqual(state, .reading(client: "claude-code", since: since, id: "01JE"))
        XCTAssertEqual(state.readingID, "01JE")
    }

    func testReadIdsFromReadsSkippingMalformedLines() throws {
        try reads("""
        {"id":"A","at":"2026-12-07T14:07:12Z","frames":14}
        not json
        {"id":"B"}

        {"id":"B","at":"2026-12-07T14:09:00Z","frames":3}
        {"id":"A","at":"2026-12-07T14:10:00Z","frames":
        """)
        let snapshot = AgentMonitor.scan(dir, isAlive: { _ in true })
        XCTAssertEqual(snapshot.reads.map(\.id), ["A", "B"])
        XCTAssertEqual(snapshot.lastRead(of: "A")?.frames, 14)
        XCTAssertNil(snapshot.lastRead(of: "C"))
    }

    func testMalformedStatusFileIsSkippedNotDeleted() throws {
        let url = dir.appendingPathComponent("9.json")
        try "{".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(AgentMonitor.scan(dir, isAlive: { _ in false }).state, .none)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testOtherClientShowsRawName() {
        XCTAssertEqual(AgentState.connected(client: "cursor", since: since).title, "cursor connected")
    }

    @MainActor func testMonitorReportsConnectAndNewReadsOnly() throws {
        try reads(#"{"id":"old","at":"2026-12-07T14:00:00Z","frames":1}"# + "\n")
        let monitor = AgentMonitor(dir: dir, isAlive: { _ in true })
        var connects = 0, newReads: [String] = []
        monitor.onConnect = { _ in connects += 1 }
        monitor.onRead = { newReads.append($0.id) }

        try status(7)
        monitor.refresh()
        try status(7, reading: "new")
        monitor.refresh()
        try reads(#"{"id":"old","at":"2026-12-07T14:00:00Z","frames":1}"# + "\n" + #"{"id":"new","at":"2026-12-07T14:01:00Z","frames":4}"# + "\n")
        try status(7)
        monitor.refresh()

        XCTAssertEqual(connects, 1, "reading and back is the same session, not a new connect")
        XCTAssertEqual(newReads, ["new"])
    }
}
