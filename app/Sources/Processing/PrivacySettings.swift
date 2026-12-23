import Foundation

/// Settings › Privacy (047): what Make Secure looks for and how it hides it. Kept as JSON text under one key.
struct PrivacySettings: Equatable, RawRepresentable {
    struct Pattern: Equatable {
        var pattern: String
        /// Empty: the list shows only the pattern.
        var name: String
    }

    /// The types with a switch, in the page's order.
    static let switches: [SensitiveType] = [.key, .env, .password, .email, .phone, .card]

    /// What is switched off, so a type added later starts on.
    var off: Set<SensitiveType> = []
    var patterns: [Pattern] = []
    var cover = SecureOptions.Cover.blur

    init(off: Set<SensitiveType> = [], patterns: [Pattern] = [], cover: SecureOptions.Cover = .blur) {
        (self.off, self.patterns, self.cover) = (off, patterns, cover)
    }

    /// Damaged text, or a damaged part of it, gives the defaults: it never switches anything off.
    init?(rawValue: String) {
        guard let all = try? JSONSerialization.jsonObject(with: Data(rawValue.utf8)) as? [String: Any] else { return nil }
        off = Set((all["off"] as? [String] ?? []).compactMap(SensitiveType.init)).intersection(Self.switches)
        for item in all["patterns"] as? [Any] ?? [] {
            guard let item = item as? [String: Any], let pattern = item["pattern"] as? String, problem(with: pattern) == nil else { continue }
            patterns.append(Pattern(pattern: pattern, name: item["name"] as? String ?? ""))
        }
        cover = (all["cover"] as? String).flatMap(SecureOptions.Cover.init) ?? .blur
    }

    var rawValue: String {
        let all: [String: Any] = ["off": off.map(\.rawValue).sorted(), "cover": cover.rawValue,
                                  "patterns": patterns.map { ["pattern": $0.pattern, "name": $0.name] }]
        return (try? JSONSerialization.data(withJSONObject: all, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// Why `pattern` can't be added; nil when it can.
    func problem(with pattern: String) -> String? {
        if pattern.allSatisfy(\.isWhitespace) { return "Type a pattern." }
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return "This isn’t a valid regular expression." }
        // `a*`, `^` and `\b` match nothing at all in any text. A few characters can't take long, whatever the pattern.
        if ["", " a0"].contains(where: { text in
            regex.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).contains { $0.range.length == 0 }
        }) { return "This matches empty text, so it would match everywhere." }
        return patterns.contains { $0.pattern == pattern } ? "This pattern is already in the list." : nil
    }
}

extension SecureOptions {
    /// As Settings › Privacy has them now.
    static func saved(_ defaults: UserDefaults = .standard) -> SecureOptions {
        let settings = defaults.string(forKey: Prefs.privacy).flatMap(PrivacySettings.init) ?? PrivacySettings()
        return SecureOptions(types: Set(SensitiveType.allCases).subtracting(settings.off),
                             custom: settings.patterns.compactMap { try? NSRegularExpression(pattern: $0.pattern) }, cover: settings.cover)
    }
}
