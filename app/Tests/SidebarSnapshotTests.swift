import SwiftUI
import XCTest
@testable import Recorder

/// B-051: the sidebar with a list long enough to scroll, and a short one, light and dark, cropped to the sidebar.
/// Uses nothing B-051 added, so the same test draws the before shots on main. Skipped unless RECORDER_SNAPSHOTS is set.
extension MainWindowSnapshotTests {
    func sidebarWindow(recordings: Int, meetings: Int) throws -> (CaptureController, MainWindow) {
        for i in 0..<recordings {
            try add("sample-recording", "r\(i)", ["id": String(format: "01JEB5R2X0Q8M4N7T9V3W6Y1%02d", i),
                                                  "title": "Recording \(i + 1)", "createdAt": iso(Double(i) * 30_000 + 600)])
        }
        for i in 0..<meetings {
            try add("sample-meeting", "m\(i)", ["id": String(format: "01JEMX7Q2B4C6D8E9F0G1H2J%02d", i),
                                                "title": "Meeting \(i + 1)", "createdAt": iso(Double(i) * 40_000 + 900)])
        }
        UserDefaults.standard.removeObject(forKey: "main.closedSections")
        UserDefaults.standard.removeObject(forKey: "main.openSection")
        let library = Library(root: root)
        let capture = CaptureController(library: library, installer: ModelInstaller(), agent: AgentMonitor(dir: library.agentDir))
        capture.nav.collapsed = false
        capture.showMain(.list)
        let window = try XCTUnwrap(capture.main)
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1280, height: 900)), display: true)
        return (capture, window)
    }

    func sidebarShot(_ window: NSWindow, _ name: String) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        let view = try XCTUnwrap(window.contentView?.superview)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let crop = try XCTUnwrap(rep.cgImage?.cropping(to: CGRect(x: 0, y: 0, width: 300 * scale, height: CGFloat(rep.pixelsHigh))))
        try XCTUnwrap(NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]))
            .write(to: out.appendingPathComponent("\(name).png"))
    }

    func testSidebarSections() throws {
        let prefix = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOT_PREFIX"] ?? "B-051"
        let saved = UserDefaults.standard.string(forKey: Prefs.appearance)
        defer { UserDefaults.standard.set(saved, forKey: Prefs.appearance) }
        let (capture, window) = try sidebarWindow(recordings: 20, meetings: 12)
        for suffix in ["dark", "light"] {
            UserDefaults.standard.set(suffix, forKey: Prefs.appearance)
            window.applyAppearance()
            capture.showMain(.item("01JEB5R2X0Q8M4N7T9V3W6Y100"))
            try sidebarShot(window, "\(prefix)-1-recordings-top-\(suffix)")
            capture.showMain(.item("01JEB5R2X0Q8M4N7T9V3W6Y119"))
            try sidebarShot(window, "\(prefix)-2-recordings-scrolled-\(suffix)")
            capture.showMain(.item("01JEMX7Q2B4C6D8E9F0G1H2J11"))
            try sidebarShot(window, "\(prefix)-3-meetings-\(suffix)")
        }
        window.close()
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).forEach { try FileManager.default.removeItem(at: $0) }
        let (short, small) = try sidebarWindow(recordings: 3, meetings: 2)
        defer { small.close() }
        for suffix in ["dark", "light"] {
            UserDefaults.standard.set(suffix, forKey: Prefs.appearance)
            small.applyAppearance()
            short.showMain(.item("01JEB5R2X0Q8M4N7T9V3W6Y100"))
            try sidebarShot(small, "\(prefix)-4-short-\(suffix)")
        }
    }
}
