import AppKit
import XCTest

/// What VoiceOver reads and presses in a window that isn't shown, for the tests of 047's pages.
@MainActor
struct Element { let role: NSAccessibility.Role?, label: String, value: String, enabled: Bool, frame: NSRect, object: NSObject }

@MainActor
extension XCTestCase {
    /// SwiftUI makes its elements only once something like VoiceOver asks for them. Off again afterwards: it changes how
    /// every window moves.
    func assistive(_ on: Bool) { NSApp.accessibilitySetValue(on, forAttribute: .init(rawValue: "AXEnhancedUserInterface")) }

    func elements(_ window: NSWindow) -> [Element] {
        var out: [Element] = [], seen = Set<ObjectIdentifier>()
        // Dynamic calls: SwiftUI's elements answer them without declaring the protocol.
        func walk(_ any: Any) {
            guard let o = any as? NSObject, seen.insert(ObjectIdentifier(o)).inserted else { return }
            let e = o as AnyObject
            if o.responds(to: #selector(NSView.accessibilityRole)) {
                // A menu button's texts are attributed strings.
                func text(_ name: String) -> String {
                    guard o.responds(to: Selector((name))), let v = o.perform(Selector((name)))?.takeUnretainedValue() else { return "" }
                    return (v as? NSAttributedString)?.string ?? "\(v)"
                }
                let label = [text("accessibilityLabel"), text("accessibilityTitle")].first { !$0.isEmpty } ?? ""
                out.append(Element(role: e.accessibilityRole?() ?? nil, label: label, value: text("accessibilityValue"),
                                   enabled: e.isAccessibilityEnabled?() ?? false, frame: e.accessibilityFrame?() ?? .zero, object: o))
                for child in (e.accessibilityChildren?() ?? nil) ?? [] { walk(child) }
            }
            for child in (o as? NSView)?.subviews ?? [] { walk(child) }
        }
        walk(window.contentView!)
        return out
    }

    func settle(_ seconds: Double = 0.4) async throws { try await Task.sleep(for: .seconds(seconds)) }

    func element(_ window: NSWindow, _ label: String, line: UInt = #line) throws -> Element {
        try XCTUnwrap(elements(window).first { $0.label.hasPrefix(label) }, "no \(label.prefix(20))", line: line)
    }

    func press(_ window: NSWindow, _ label: String, line: UInt = #line) async throws {
        let e = try element(window, label, line: line)
        XCTAssertTrue(e.enabled, "\(label.prefix(20)) is disabled", line: line)
        _ = (e.object as AnyObject).accessibilityPerformPress?()
        try await settle()
    }

    func shows(_ window: NSWindow, _ text: String) -> Bool { elements(window).contains { $0.label.contains(text) || $0.value.contains(text) } }
}
