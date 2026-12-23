import XCTest
@testable import Recorder

/// 047: Settings › Privacy: what is stored, what a check makes of it, and which patterns are taken. In a suite of its own, never
/// the preferences of the Recorder on this Mac.
@MainActor
final class PrivacySettingsTests: XCTestCase {
    /// A path, so that its file isn't left in ~/Library/Preferences.
    let suite = FileManager.default.temporaryDirectory.appendingPathComponent("PrivacySettingsTests.\(UUID().uuidString)").path
    var defaults: UserDefaults!

    override func setUp() async throws { defaults = UserDefaults(suiteName: suite) }
    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(atPath: suite + ".plist")
    }

    func store(_ settings: PrivacySettings) { defaults.set(settings.rawValue, forKey: Prefs.privacy) }
    /// Another instance, as after a relaunch.
    var options: SecureOptions { .saved(UserDefaults(suiteName: suite)!) }

    // MARK: Stored

    func testWithoutPreferencesEverythingIsLookedForAndBlurred() {
        XCTAssertEqual(options.types, Set(SensitiveType.allCases))
        XCTAssertTrue(options.custom.isEmpty)
        XCTAssertEqual(options.cover, .blur)
    }

    func testSettingsSurviveARelaunch() throws {
        var settings = PrivacySettings()
        settings.off = [.phone, .card]
        settings.patterns = [.init(pattern: "ACME-[0-9]{6}", name: "Customer ID"), .init(pattern: #"\\"a" é🙂"#, name: "")]
        settings.cover = .solid
        store(settings)
        XCTAssertEqual(PrivacySettings(rawValue: try XCTUnwrap(UserDefaults(suiteName: suite)!.string(forKey: Prefs.privacy))), settings)
        XCTAssertEqual(options.types, Set(SensitiveType.allCases).subtracting([.phone, .card]))
        XCTAssertEqual(options.custom.map(\.pattern), ["ACME-[0-9]{6}", #"\\"a" é🙂"#])
        XCTAssertEqual(options.cover, .solid)
    }

    /// Only what is off is stored, so a type added by a later version starts on.
    func testOnlyWhatIsSwitchedOffIsStored() {
        var settings = PrivacySettings()
        settings.off = [.phone]
        XCTAssertTrue(settings.rawValue.contains("phone"))
        for type in PrivacySettings.switches where type != .phone { XCTAssertFalse(settings.rawValue.contains(type.rawValue), type.rawValue) }
    }

    func testDamagedPreferencesNeverSwitchAnythingOff() {
        let all = Set(SensitiveType.allCases)
        for damaged: Any in ["", "{", "[]", "null", "7", 7, ["off"], Data([1, 2]), #"{"off":"all"}"#, #"{"off":[1,2]}"#, #"{"off":{"key":true}}"#,
                             #"{"off":["everything","custom","area"]}"#, #"{"cover":"nothing","patterns":"x"}"#] {
            defaults.set(damaged, forKey: Prefs.privacy)
            XCTAssertEqual(options.types, all, "\(damaged)")
            XCTAssertEqual(options.cover, .blur, "\(damaged)")
            XCTAssertTrue(options.custom.isEmpty, "\(damaged)")
        }
        // One damaged part doesn't take the others with it.
        defaults.set(#"{"off":["card","new type"],"patterns":[{"pattern":"("},{"name":"x"},3,{"pattern":"a*"},{"pattern":"ok[0-9]"}],"cover":"solid"}"#, forKey: Prefs.privacy)
        XCTAssertEqual(options.types, all.subtracting([.card]))
        XCTAssertEqual(options.custom.map(\.pattern), ["ok[0-9]"])
        XCTAssertEqual(options.cover, .solid)
    }

    func testEverythingMayBeSwitchedOff() {
        var settings = PrivacySettings()
        settings.off = Set(PrivacySettings.switches)
        store(settings)
        XCTAssertEqual(options.types, [.custom, .area])
    }

    // MARK: Patterns

    func testARefusedPatternSaysWhy() {
        let settings = PrivacySettings(patterns: [.init(pattern: "ACME-[0-9]{6}", name: "Customer ID")])
        for (pattern, reason) in [("", "Type a pattern."), ("  ", "Type a pattern."), ("(", "This isn’t a valid regular expression."),
                                  ("[a-", "This isn’t a valid regular expression."), ("a*", "This matches empty text, so it would match everywhere."),
                                  ("x?|y", "This matches empty text, so it would match everywhere."), (#"\b"#, "This matches empty text, so it would match everywhere."),
                                  ("^", "This matches empty text, so it would match everywhere."), ("ACME-[0-9]{6}", "This pattern is already in the list.")] {
            XCTAssertEqual(settings.problem(with: pattern), reason, pattern)
        }
        for pattern in ["acme-[0-9]{6}", "ACME-[0-9]{7}", "a+", "^x", "(a+)+$", "é"] { XCTAssertNil(settings.problem(with: pattern), pattern) }
    }

    func testAPatternIsCaseSensitive() throws {
        store(PrivacySettings(patterns: [.init(pattern: "ACME-[0-9]+", name: "")]))
        XCTAssertEqual(try SensitiveText.find(in: "ACME-1 acme-2", options).count, 1)
    }

    // MARK: Slow patterns

    /// `(a+)+$` takes twice as long for every character more: 4 s at 26, years at 60. And on a very long text the engine gives
    /// up and reports no match. Neither may pass as "nothing found".
    func testAPatternThatNeverEndsStopsTheCheckAndNamesItself() {
        let slow = SecureOptions(custom: [try! NSRegularExpression(pattern: "(a+)+$")]), start = Date.now
        XCTAssertThrowsError(try SensitiveText.find(in: String(repeating: "a", count: 60) + "!", slow)) {
            XCTAssertEqual($0 as? SecureError, .slowPattern("(a+)+$"))
            XCTAssertTrue($0.localizedDescription.contains("(a+)+$"))
        }
        XCTAssertLessThan(Date.now.timeIntervalSince(start), 5)
        let deep = SecureOptions(custom: [try! NSRegularExpression(pattern: "(a|a)*b")])
        XCTAssertThrowsError(try SensitiveText.find(in: String(repeating: "a", count: 300_000), deep), "the engine gave up") {
            XCTAssertEqual($0 as? SecureError, .slowPattern("(a|a)*b"))
        }
        XCTAssertEqual(try SensitiveText.find(in: "the end: aaaa", slow).count, 1, "where it does end, it counts")
    }

    func testCancelReachesASlowPattern() async {
        let slow = SecureOptions(custom: [try! NSRegularExpression(pattern: "(a+)+$")]), text = String(repeating: "a", count: 60) + "!"
        let task = Task.detached { while !Task.isCancelled { await Task.yield() }; return Result { try SensitiveText.find(in: text, slow) } }
        task.cancel()
        let result = await task.value
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
    }

    /// After the check, where nothing can fail any more: the whole text is hidden rather than the part a pattern didn't reach.
    func testATextAPatternCannotFinishIsHiddenWhole() {
        let slow = SecureOptions(custom: [try! NSRegularExpression(pattern: "(a+)+$")])
        XCTAssertEqual(SecureTexts([], slow).hide(String(repeating: "a", count: 60) + "!", visible: []).text, "[hidden]")
    }

    // MARK: Each switch

    static let password = "hunter" + "2pw9Q", card = "4111 1111 " + "1111 1111", customer = "ACME-" + "204951"
    static let samples: [(type: SensitiveType, line: String, value: String)] = [
        (.key, "openai \(SecureJobTests.key)", SecureJobTests.key), (.env, "DB_PASSWORD=\(SecureJobTests.password)", SecureJobTests.password),
        (.password, "postgres://admin:\(password)@db.example.com/app", password), (.email, "to \(SecureJobTests.email)", SecureJobTests.email),
        (.phone, "call \(SecureJobTests.phone)", SecureJobTests.phone), (.card, "card \(card) today", card), (.custom, "customer \(customer)", customer),
    ]

    func testASwitchLeavesOutItsTypeAndNothingElse() throws {
        // On screen and in text, by the same options.
        let image = SecureJobTests.draw(.init(from: 0, lines: Self.samples.map(\.line)), CGSize(width: 1000, height: 500))
        let text = Self.samples.map(\.line).joined(separator: "\n")
        for off in [nil] + PrivacySettings.switches.map(Optional.some) {
            store(PrivacySettings(off: off.map { [$0] } ?? [], patterns: [.init(pattern: "ACME-[0-9]{6}", name: "")]))
            let wanted = Self.samples.filter { $0.type != off }.map(\.type)
            XCTAssertEqual(try SensitiveText.find(in: text, options).map(\.type), wanted, "text, without \(off?.rawValue ?? "none")")
            XCTAssertEqual(try ScreenReader.read(image, options).map(\.type).sorted(), wanted.sorted(), "screen, without \(off?.rawValue ?? "none")")
        }
    }
}
