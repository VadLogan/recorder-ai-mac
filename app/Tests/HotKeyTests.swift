import XCTest
@testable import Recorder

/// B-048: ⌃⌥P / ⌃⌥D pick Point / Draw through the HUD's `select`, registered only while a video records.
@MainActor
final class HotKeyTests: XCTestCase {
    override func tearDown() { HotKey.unregisterTools() }

    func testToolKeysSelectPointAndDrawOnlyWhileRegistered() {
        var picked: [MarkTool] = []
        HotKey.fire(HotKey.pointID)
        XCTAssertTrue(picked.isEmpty, "nothing outside a recording")
        XCTAssertFalse(HotKey.toolsRegistered)

        HotKey.registerTools { picked.append($0) }
        XCTAssertTrue(HotKey.toolsRegistered, "⌃⌥P and ⌃⌥D are registered with Carbon")
        HotKey.fire(HotKey.pointID)
        HotKey.fire(HotKey.drawID)
        XCTAssertEqual(picked, [.point, .draw])

        HotKey.unregisterTools()
        XCTAssertFalse(HotKey.toolsRegistered, "free again after Stop or cancel")
        HotKey.fire(HotKey.drawID)
        XCTAssertEqual(picked, [.point, .draw])
    }
}
