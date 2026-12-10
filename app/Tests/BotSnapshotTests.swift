import SwiftUI
import XCTest
@testable import Recorder

/// Renders the 011 bot offscreen to PNGs for review. Skipped unless RECORDER_SNAPSHOTS names an output folder:
///   TEST_RUNNER_RECORDER_SNAPSHOTS=/tmp/shots xcodebuild test … -only-testing:RecorderTests/BotSnapshotTests
@MainActor
final class BotSnapshotTests: XCTestCase {
    nonisolated(unsafe) var out: URL! // set in the nonisolated setUp, read by the tests after it

    override func setUpWithError() throws {
        guard let dir = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    }

    func snap(_ view: some View, _ name: String, dark: Bool) throws {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("\(name).png"))
        window.close()
    }

    let states: [(String, RecordingStatus?, AgentState)] = [
        ("Idle", nil, .none),
        ("Idle · agent", nil, .connected(client: "claude-code", since: .now)),
        ("Green", RecordingStatus(length: .ok, voice: []), .none),
        ("Yellow · 5 min", RecordingStatus(length: .warn, voice: []), .none),
        ("Yellow · quiet", RecordingStatus(length: .ok, voice: [.tooQuiet]), .none),
        ("Red · no input", RecordingStatus(length: .ok, voice: [.noInput]), .connected(client: "claude-code", since: .now)),
        ("Red · 10 min", RecordingStatus(length: .over, voice: []), .reading(client: nil, since: .now, id: "x")),
    ]

    func testMenuBar() throws {
        for dark in [false, true] {
            let strip = HStack(spacing: 18) {
                ForEach(states, id: \.0) { name, status, agent in
                    VStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Image(nsImage: Bot.menuBarIcon(status, agent: agent))
                            if status != nil { Text("1:23").font(.system(size: 13)).monospacedDigit() }
                        }
                        .frame(height: 24)
                        Text(name).font(.system(size: 9)).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(10)
            .background(dark ? Color(white: 0.17) : Color(white: 0.92))
            try snap(strip, "011-menubar-\(dark ? "dark" : "light")", dark: dark)
        }
    }

    func testHUD() throws {
        let huds: [(String, RecordingStatus, Double, Float)] = [
            ("green", RecordingStatus(length: .ok, voice: []), 42, 0.6),
            ("yellow-quiet", RecordingStatus(length: .ok, voice: [.tooQuiet]), 95, 0.25),
            ("yellow-length", RecordingStatus(length: .warn, voice: []), 312, 0.5),
            ("red-noinput", RecordingStatus(length: .ok, voice: [.noInput]), 64, 0),
            ("red-length-clipping", RecordingStatus(length: .over, voice: [.clipping]), 615, 1),
        ]
        for (name, status, elapsed, mic) in huds {
            let hud = HUDContent(elapsed: elapsed, status: status, micLevel: mic, tokens: 18_400, clicks: 7, animated: false, stop: {})
                .padding(12)
            try snap(hud, "011-hud-\(name)", dark: true)
        }
    }

    /// Animation frames at 2×: recording loop and poor-voice loop.
    func testFrames() throws {
        let green = RecordingStatus(length: .ok, voice: [])
        let poor = RecordingStatus(length: .ok, voice: [.tooQuiet])
        let frames: [(RecordingStatus, Double?)] = [(green, nil), (poor, nil), (green, 0), (green, 0.3), (green, 0.7), (green, 5.64), (poor, 0), (poor, 0.5), (poor, 1.5)]
        let strip = HStack(spacing: 12) {
            ForEach(Array(frames.enumerated()), id: \.offset) { _, f in
                Canvas { c, size in
                    c.translateBy(x: 14, y: 14)
                    c.withCGContext { Bot.draw($0, HUDBot.pose(f.0, at: f.1), ink: CGColor(gray: 1, alpha: 1), side: 56) }
                }
                .frame(width: 84, height: 84)
            }
        }
        .padding(12)
        .background(Color(white: 0.11))
        try snap(strip, "011-hud-frames", dark: true)
    }
}
