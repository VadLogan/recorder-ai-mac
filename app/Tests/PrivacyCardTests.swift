import SwiftUI
import XCTest
@testable import Recorder

/// 047: Settings › Privacy as it is used, over preferences of its own.
@MainActor
final class PrivacyCardTests: XCTestCase {
    /// A path, so that its file isn't left in ~/Library/Preferences.
    let suite = FileManager.default.temporaryDirectory.appendingPathComponent("PrivacyCardTests.\(UUID().uuidString)").path
    var defaults: UserDefaults!
    var window: NSWindow!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        assistive(true)
        try await show()
    }

    override func tearDown() async throws {
        assistive(false)
        window?.close()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(atPath: suite + ".plist")
    }

    /// A new page, as after a relaunch.
    func show() async throws {
        window?.close()
        window = NSWindow(contentRect: .init(x: 0, y: 0, width: 640, height: 900), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PrivacyCard(store: UserDefaults(suiteName: suite)!).frame(width: 640))
        try await settle()
    }

    var settings: PrivacySettings? { UserDefaults(suiteName: suite)!.string(forKey: Prefs.privacy).flatMap(PrivacySettings.init) }

    func switches() -> [Element] { elements(window).filter { $0.role == .checkBox } }

    /// Types into the field, as the keyboard does.
    func type(_ text: String, in label: String) async throws {
        func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
        let field = try XCTUnwrap(fields(window.contentView!).first { $0.isEditable && $0.accessibilityLabel() == label }, "no field \(label)")
        window.makeFirstResponder(field)
        let editor = try XCTUnwrap(field.currentEditor())
        editor.selectAll(nil)
        editor.insertText(text)
        try await settle(0.1)
    }

    func key(_ characters: String, _ code: UInt16) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                       context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    func testEverySwitchHasItsNameAndStateAndIsRemembered() async throws {
        let names = ["API keys and tokens", ".env values and export lines", "Passwords in URLs", "Email addresses", "Phone numbers", "Card numbers"]
        XCTAssertEqual(switches().map(\.label), names)
        XCTAssertEqual(switches().map(\.value), Array(repeating: "1", count: 6), "all on")
        for (n, name) in names.enumerated() {
            try await press(window, name)
            XCTAssertEqual(settings?.off, [PrivacySettings.switches[n]], name)
            XCTAssertEqual(switches().map(\.value), names.map { $0 == name ? "0" : "1" }, name)
            if n < 5 { try await press(window, name) }
        }
        try await show()
        XCTAssertEqual(switches().map(\.value), ["1", "1", "1", "1", "1", "0"], "after a relaunch")
        XCTAssertEqual(SecureOptions.saved(defaults).types, Set(SensitiveType.allCases).subtracting([.card]))
    }

    func testAPatternIsAddedAndRemoved() async throws {
        XCTAssertFalse(shows(window, "Remove pattern"))
        try await press(window, "Add pattern…")
        try await type("ACME-[0-9]{6}", in: "Pattern")
        try await type(" Customer ID ", in: "Name")
        try await press(window, "Add")
        XCTAssertEqual(settings?.patterns, [.init(pattern: "ACME-[0-9]{6}", name: "Customer ID")])
        XCTAssertFalse(shows(window, "Cancel"), "the form is closed")
        // Return in the field adds too; without a name the row and its button say the pattern.
        try await press(window, "Add pattern…")
        try await type("ORD-[A-Z]+", in: "Pattern")
        window.firstResponder?.doCommand(by: #selector(NSResponder.insertNewline))
        try await settle()
        XCTAssertEqual(settings?.patterns.map(\.pattern), ["ACME-[0-9]{6}", "ORD-[A-Z]+"])
        try await show()
        XCTAssertTrue(shows(window, "Customer ID"))
        XCTAssertTrue(shows(window, "Remove pattern ORD-[A-Z]+"))
        try await press(window, "Remove pattern Customer ID")
        XCTAssertEqual(settings?.patterns.map(\.pattern), ["ORD-[A-Z]+"])
        XCTAssertEqual(SecureOptions.saved(defaults).custom.map(\.pattern), ["ORD-[A-Z]+"])
    }

    func testARefusedPatternStaysInTheFormWithItsReason() async throws {
        try await press(window, "Add pattern…")
        for (text, reason) in [("", "Type a pattern."), ("(", "This isn’t a valid regular expression."), ("a*", "This matches empty text")] {
            try await type(text, in: "Pattern")
            try await press(window, "Add")
            XCTAssertTrue(shows(window, reason), reason)
            XCTAssertNil(settings, "nothing is saved")
        }
        try await type("ok", in: "Pattern")
        XCTAssertFalse(shows(window, "This matches empty text"), "gone with the next key")
        // Esc closes the form and keeps nothing of it.
        window.sendEvent(try key("\u{1b}", 53))
        try await settle()
        XCTAssertTrue(shows(window, "Add pattern…"))
        XCTAssertNil(settings)
        try await press(window, "Add pattern…")
        try await press(window, "Add")
        XCTAssertTrue(shows(window, "Type a pattern."), "it opens empty")
    }

    func testHideWithIsRemembered() async throws {
        let solid = try XCTUnwrap(elements(window).first { $0.label == "Solid box" })
        _ = (solid.object as AnyObject).accessibilityPerformPress?()
        try await settle()
        XCTAssertEqual(settings?.cover, .solid)
        XCTAssertEqual(SecureOptions.saved(defaults).cover, .solid)
        XCTAssertEqual(settings?.off, [])
    }

    func testTheLimitsAreStated() {
        for text in ["It can miss text that scrolls past quickly, handwriting and text in photos. Look through the review before you finish.",
                     "In a meeting, others’ voices that your microphone picks up aren’t silenced on your track, and speaker names aren’t checked."] {
            XCTAssertTrue(shows(window, text))
        }
    }

    func testDamagedPreferencesShowEverythingOn() async throws {
        defaults.set("{\"off\":", forKey: Prefs.privacy)
        try await show()
        XCTAssertEqual(switches().map(\.value), Array(repeating: "1", count: 6))
        try await press(window, "Phone numbers")
        XCTAssertEqual(settings?.off, [.phone], "and it can be used again")
    }

    /// Drawn to PNGs for review, as `SecureSnapshotTests`; skipped unless RECORDER_SNAPSHOTS names an output folder.
    func testSnapshots() async throws {
        guard let out = ProcessInfo.processInfo.environment["RECORDER_SNAPSHOTS"] else { throw XCTSkip("RECORDER_SNAPSHOTS not set") }
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        func save(_ name: String) async throws {
            for (suffix, look) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                window.appearance = NSAppearance(named: look)
                window.setContentSize(window.contentView!.fittingSize)
                try await settle()
                let view = window.contentView!, rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "\(out)/047-settings-\(name)-\(suffix).png"))
            }
        }
        try await save("01-default")
        defaults.set(PrivacySettings(off: [.phone], patterns: [.init(pattern: "ACME-[0-9]{6}", name: "Customer ID"), .init(pattern: "ORD-[A-Z]+", name: "")],
                                     cover: .solid).rawValue, forKey: Prefs.privacy)
        try await show()
        try await save("02-patterns")
        try await press(window, "Add pattern…")
        try await type("a*", in: "Pattern")
        try await press(window, "Add")
        try await save("03-form-error")
    }
}
