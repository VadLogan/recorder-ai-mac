import XCTest
@testable import Recorder

/// 047. Every secret here is made up, and joined from pieces so push protection doesn't take it for a real one.
final class SensitiveTextTests: XCTestCase {
    static let random = "q7Rk2ZtB9xWm4LpV8sNc3HdY6gJf"
    static let openAI = "sk-" + "proj-" + random
    static let jwt = "eyJ" + "hbGciOiJIUzI1NiJ9" + "." + "eyJzdWIiOiIxMjM0NSJ9" + "." + "Tq3xV9mK2pLw8RzB5nYc"

    /// What was found, as (type, matched text).
    private func found(_ text: String, types: Set<SensitiveType> = Set(SensitiveType.allCases), custom: [String] = []) -> [String] {
        let patterns = custom.map { try! NSRegularExpression(pattern: $0) }
        return try! SensitiveText.find(in: text, SecureOptions(types: types, custom: patterns)).map { "\($0.type.rawValue) \(text[$0.range])" }
    }

    private func assertClean(_ texts: [String], line: UInt = #line) {
        for text in texts { XCTAssertEqual(found(text), [], text, line: line) }
    }

    // MARK: key

    func testKeysWithKnownPrefixes() {
        let r = Self.random
        let keys = [Self.openAI, "sk_" + "live_" + r, "gh" + "p_" + r + "a1B2c3D4", "github" + "_pat_" + r, "AK" + "IA" + "Q7RK2ZTB9XWM4LPV",
                    "xox" + "b-" + "1234567890-" + r, "AI" + "za" + r + "a1B2c3D", Self.jwt]
        for key in keys { XCTAssertEqual(found("use \(key), please"), ["key \(key)"]) }
    }

    func testPrefixesWithoutAKeyAreNotKeys() {
        assertClean(["sk-fading-circle-wrapper", "sk-learn", "the ghp_ prefix", "AKIA", "xoxb-", "eyJ", "task-2026-planning-notes-draft"])
    }

    func testPrivateKeyBlock() {
        let block = "-----BEGIN RSA PRIVATE" + " KEY-----\nMIIEow\nq7Rk\n-----END RSA PRIVATE" + " KEY-----"
        XCTAssertEqual(found("a\n\(block)\nb"), ["key \(block)"])
        let cut = "-----BEGIN PRIVATE" + " KEY-----\nMIIEvQIBADANBgkqhkiG9w0B"
        XCTAssertEqual(found("\(cut)\n\nsome other text"), ["key \(cut)"], "no END line: only the key's own lines")
        assertClean(["-----BEGIN PUBLIC KEY-----", "BEGIN PRIVATE KEY"])
    }

    func testLongRandomStrings() {
        XCTAssertEqual(found("Bearer \(Self.random)"), ["key \(Self.random)"])
        XCTAssertEqual(found("x k3v9q2m7x4p8w1z6r5t0b2n8 y"), ["key k3v9q2m7x4p8w1z6r5t0b2n8"])
        assertClean(["MainWindowSnapshotTests", "testTokenProjectionMatchesPlanItem7", "feature/047-redact-sensitive-data-2026-12-22",
                     "claude-opus-5-6-with-a-long-suffix-20261222", "01JFQ8Z6K3M9T2V7X4B5N8P0RD", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"])
    }

    // MARK: env

    func testValueAfterASecretNameKeepsTheName() {
        XCTAssertEqual(found("API_KEY=abc123"), ["env abc123"])
        XCTAssertEqual(found("export DB_PASSWORD='hunter two'"), ["env hunter two"])
        XCTAssertEqual(found("STRIPE_SECRET: s3cr3t!"), ["env s3cr3t!"])
        XCTAssertEqual(found("GITHUB_TOKEN = \"abc\";"), ["env abc"])
        XCTAssertEqual(found("SMTP_PASS=a&b,c#d"), ["env a&b,c#d"])
        XCTAssertEqual(found("SECRET_KEY=3f786850e387550fdab836ed7e6dc881de23001b"), ["env 3f786850e387550fdab836ed7e6dc881de23001b"])
    }

    func testLowercaseAndCamelCaseNames() {
        XCTAssertEqual(found("password: hunter2"), ["env hunter2"])
        XCTAssertEqual(found("{\"api_key\": \"abc12345\", \"id\": 7}"), ["env abc12345"])
        XCTAssertEqual(found("let dbPassword: String = \"swordfish\""), ["env swordfish"])
        XCTAssertEqual(found("https://x.io/cb?token=abc12345&page=2"), ["env abc12345"])
        XCTAssertEqual(found("run: {api_key:abc12345}"), ["env abc12345"], "inside another value")
        XCTAssertEqual(found("cmd=\"API_KEY=abc ./run\""), ["env abc"], "inside another value")
    }

    func testNamesAndValuesThatAreNotSecrets() {
        assertClean(["API_KEY=", "API_KEY=\nNAME=abc", "API_KEY=\"\"", "API_KEY=   # set me", "USERNAME=vadym", "if KEY == other",
                     "SSH_KEY_PATH=~/.ssh/id_ed25519", "TOKEN_URL=https://auth.example.com/token", "keyCode: 36", "tokenEstimate: 4800",
                     "monkey: banana99", "bypass = true1", "var password: String", "token = getToken()", "\"key\": \"title\""])
    }

    // MARK: password

    func testPasswordInAURL() {
        XCTAssertEqual(found("postgres://app:hunter2@db.example.com:5432/main"), ["password hunter2"])
        XCTAssertEqual(found("redis://:p@ss@cache.local"), ["password p@ss"])
        assertClean(["postgres://app@db.example.com/main", "http://localhost:3000/@vadym", "https://example.com:8443/a?b=c"])
    }

    // MARK: email

    func testEmail() {
        XCTAssertEqual(found("Write to jane.doe+test@mail.example.co.uk."), ["email jane.doe+test@mail.example.co.uk"])
        XCTAssertEqual(found("mailto:jane@example.com"), ["email jane@example.com"])
        assertClean(["jane@localhost", "icon_16x16@2x.png", "react@18.2.0-beta.rc", "@MainActor", "git@github.com:org/repo.git", "ssh://git@github.com/org/repo"])
    }

    // MARK: phone

    func testPhone() {
        for phone in ["+380 50 123 45 67", "+14155550123", "+44 (20) 7946-0958", "(415) 555-0123", "415-555-0123", "020 7946 0958", "050 123 45 67"] {
            XCTAssertEqual(found("call \(phone), ok"), ["phone \(phone)"])
        }
        assertClean(["4155550123", "2026-12-22", "+2026-12-22 10:30", "05.12.2026 10:30", "192.168.100.200", "10:30:45.123", "1280 800 3000", "+12 -3"])
    }

    // MARK: card

    func testCard() {
        for card in ["4111 1111 1111 1111", "5555-5555-5555-4444", "4111111111111111", "3782 822463 10005"] {
            XCTAssertEqual(found("card \(card) 12/28"), ["card \(card)"])
        }
        assertClean(["4111 1111 1111 1112", "411111111111", "41111111111111111111111"])
    }

    func testTheEndOfACardIsNotAPhone() {
        XCTAssertEqual(found("pay 4397 0623 4134 5190 now"), ["card 4397 0623 4134 5190"])
        XCTAssertEqual(found("42 020 7946 0958"), ["phone 020 7946 0958"])
    }

    // MARK: text recognition slips, seen while measuring

    func testMisreadCharacters() {
        XCTAssertEqual(found("ask jane@@example.com"), ["email jane@@example.com"])
        assertClean(["Session 3f7e861e-bab0-cd85-5cle-7eff416334f2 started", "87fc8bal-dd55-9c8b-e83f-8bb64e77d4bd",
                     "commit 7c96e4cfe33e5eeb88132f5edla7d1c74d924d64", "commit 52icf662706sc868d3b35cea1348d15e83881d74"])
    }

    // MARK: custom, switches

    func testCustomPatterns() {
        XCTAssertEqual(found("ticket ACME-1234 is open", custom: ["ACME-\\d+"]), ["custom ACME-1234"])
        XCTAssertEqual(found("ticket ACME-x is open", custom: ["ACME-\\d+", "z*"]), [])
    }

    func testOnlyTheTypesAskedFor() {
        XCTAssertEqual(found("jane@example.com 415-555-0123", types: [.phone]), ["phone 415-555-0123"])
        XCTAssertEqual(found("ACME-1", types: [.phone], custom: ["ACME-\\d"]), [])
    }

    // MARK: overlaps

    func testFirstRowOfTheTableWins() {
        XCTAssertEqual(found("OPENAI_API_KEY=\(Self.openAI)"), ["key \(Self.openAI)"])
        XCTAssertEqual(found("https://bot:\(Self.openAI)@example.com"), ["key \(Self.openAI)"])
        XCTAssertEqual(found("DB_PASSWORD=jane@example.com"), ["env jane@example.com"])
        XCTAssertEqual(found("jane@example.com", custom: ["jane@example\\.com"]), ["email jane@example.com"])
    }

    /// Dropping the longer match would leave part of a secret readable.
    func testTheRestOfALongerMatchStaysCovered() {
        XCTAssertEqual(found("Bearer \(Self.random)", custom: ["Bearer \\S+"]), ["custom Bearer ", "key \(Self.random)"])
        XCTAssertEqual(found("DB_PASSWORD=ab!\(Self.random)!yz"), ["env ab!", "key \(Self.random)", "env !yz"])
    }

    // MARK: the spec's "not reported" list

    func testNotReportedAsSecrets() {
        assertClean(["bbffe69", "commit 3f786850e387550fdab836ed7e6dc881de23001b", "9F1C2D3E-4B5A-6978-8A9B-0C1D2E3F4A5B",
                     "9f1c2d3e-4b5a-6978-8a9b-0c1d2e3f4a5b",
                     "/Users/me/Library/Developer/Xcode/DerivedData/Recorder-gkq7Rk2ZtB9xWm4LpV8sNc3Hd/Build", "app/Sources/Capture/RecordingSession.swift:205",
                     "https://docs.example.com/d/1q7Rk2ZtB9xWm4LpV8sNc3HdY6gJf/edit", "http://localhost:3000",
                     "#1f2937", "#FF8800CC", "rgba(31, 41, 55, 0.8)", "v18.2.0-rc.1", "27.2.0.1234", "KEY="])
    }

    // MARK: placeholder and mask

    func testPlaceholders() {
        XCTAssertEqual(SensitiveType.allCases.map(\.placeholder),
                       ["[api key]", "[secret]", "[password]", "[email]", "[phone]", "[card number]", "[hidden]", nil])
    }

    func testMaskShowsOnlyTheEnds() {
        XCTAssertEqual(SensitiveText.mask("sk-p" + "q7Rk2ZtB9xWm4" + "3cW"), "sk-p••••3cW")
        XCTAssertEqual(SensitiveText.mask("hunter2-abc"), "hu••••")
        XCTAssertEqual(SensitiveText.mask("hunter2"), "••••")
        XCTAssertEqual(SensitiveText.mask(""), "••••")
    }

    /// Check Again reads texts that already hold placeholders.
    func testPlaceholdersAreNotFoundAgain() {
        for type in SensitiveType.allCases {
            guard let placeholder = type.placeholder else { continue }
            for text in ["SECRET_KEY=\(placeholder)", "password: \"\(placeholder)\"", "postgres://app:\(placeholder)@db.example.com/main", "It is \(placeholder), I think."] {
                XCTAssertEqual(SensitiveText.find(in: text).count, 0, text)
            }
        }
        XCTAssertEqual(SensitiveText.find(in: "KEY=[secret] and TOKEN=abc123def").count, 1, "only the placeholder is skipped")
    }
}
