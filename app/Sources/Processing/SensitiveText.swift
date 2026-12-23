import Foundation

/// 047: what Make Secure looks for. The order is the spec's table: where two rules match the same text, the first wins.
enum SensitiveType: String, CaseIterable, Comparable, Sendable {
    case key, env, password, email, phone, card, custom, area

    /// The table's order.
    static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }

    /// Stands in for the value in the package's texts. `area` is drawn on the picture, so it has none.
    var placeholder: String? {
        switch self {
        case .key: "[api key]"
        case .env: "[secret]"
        case .password: "[password]"
        case .email: "[email]"
        case .phone: "[phone]"
        case .card: "[card number]"
        case .custom: "[hidden]"
        case .area: nil
        }
    }
}

struct SensitiveMatch: Equatable, Sendable {
    var type: SensitiveType
    var range: Range<String.Index>
}

/// Pure detectors, the same for text read off the screen and for the transcript. Never log what they return.
enum SensitiveText {
    /// What `options` ask for. Throws `slowPattern` when one of the user's patterns doesn't come to an end on `text`.
    static func find(in text: String, _ options: SecureOptions) throws -> [SensitiveMatch] {
        let own = options.types.contains(.custom) ? try options.custom.flatMap { try ranges(of: $0, in: text) } : []
        return find(in: text, types: options.types, own: own)
    }

    /// A pattern can take twice as long for every character more (`(a+)+$`), and on a very long text the engine gives up and
    /// reports no match. Both would let a value through, or never end, so both are errors.
    /// ponytail: a limit per text, not per check. A pattern that stays just below it on every line makes a check take hours,
    /// but Cancel works; add up the time per pattern if that happens to somebody.
    private static func ranges(of pattern: NSRegularExpression, in text: String) throws -> [NSRange] {
        // This thread's own time: a busy Mac doesn't make a good pattern slow. An ordinary line takes a millionth of a second.
        func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }
        let limit = now() + 100_000_000
        var found: [NSRange] = [], isWhole = true, isCancelled = false
        pattern.enumerateMatches(in: text, options: [.reportProgress, .reportCompletion], range: NSRange(text.startIndex..., in: text)) { match, flags, stop in
            if let match, match.range.length > 0 { found.append(match.range) }
            if Task.isCancelled { isCancelled = true }
            if flags.contains(.internalError) || now() > limit { isWhole = false }
            if isCancelled || !isWhole { stop.pointee = true }
        }
        if isCancelled { throw CancellationError() }
        guard isWhole else { throw SecureError.slowPattern(pattern.pattern) }
        return found
    }

    /// Matches in text order, never overlapping. `own`: where the user's patterns match. `area` has no detector.
    static func find(in text: String, types: Set<SensitiveType> = Set(SensitiveType.allCases), own: [NSRange] = []) -> [SensitiveMatch] {
        let source = text as NSString
        // What an earlier run hid isn't found again.
        let hidden = placeholders.ranges(in: source)
        var claimed = IndexSet()
        var found: [(type: SensitiveType, range: NSRange)] = []
        for type in SensitiveType.allCases where types.contains(type) {
            for match in type == .custom ? own : matches(type, in: source) where !hidden.contains(where: { NSIntersectionRange($0, match).length > 0 }) {
                guard let range = Range(match) else { continue }
                var free = IndexSet(integersIn: range)
                free.subtract(claimed)
                if free.count < range.count {
                    // An earlier row has part of it. What is left of a secret or a user's pattern is still hidden;
                    // what is left of an address or a number isn't one.
                    guard [.key, .env, .password, .custom].contains(type) else { continue }
                }
                claimed.insert(integersIn: range)
                for rest in free.rangeView where source.substring(with: NSRange(rest)).contains(where: { $0.isLetter || $0.isNumber }) {
                    found.append((type, NSRange(rest)))
                }
            }
        }
        return found.sorted { $0.range.location < $1.range.location }
            .compactMap { item in Range(item.range, in: text).map { SensitiveMatch(type: item.type, range: $0) } }
    }

    /// What an earlier run put in place of values, in text order.
    static func placeholders(in text: String) -> [Range<String.Index>] {
        placeholders.ranges(in: text as NSString).compactMap { Range($0, in: text) }
    }

    /// For the review: `sk-p••••3cW`. The dots don't tell the length, and a short value shows less or nothing.
    static func mask(_ value: String) -> String {
        switch value.count {
        case 16...: "\(value.prefix(4))••••\(value.suffix(3))"
        case 8...: "\(value.prefix(2))••••"
        default: "••••"
        }
    }

    // MARK: Rules

    private static func matches(_ type: SensitiveType, in text: NSString) -> [NSRange] {
        switch type {
        case .key: keyPattern.ranges(in: text) + randomStrings(in: text)
        case .env: assignedSecrets(in: text)
        case .password: urlPassword.ranges(in: text, group: 1)
        case .email:
            // `user:password@host.com` isn't an address, also when passwords in URLs aren't looked for.
            email.ranges(in: text).filter { range in !urlPassword.ranges(in: text, group: 1).contains { NSIntersectionRange($0, range).length > 0 } }
        case .phone:
            // The last groups of a card number can look like a phone, which would leave the card's start readable.
            phone.ranges(in: text).filter { range in
                (9...15).contains(digits(text.substring(with: range)).count)
                    && !cards(in: text).contains { NSIntersectionRange($0, range).length > 0 }
            }
        case .card: cards(in: text)
        case .custom, .area: []
        }
    }

    private static let placeholders = regex(SensitiveType.allCases.compactMap(\.placeholder).map(NSRegularExpression.escapedPattern).joined(separator: "|"))
    private static let keyPattern = regex([
        // A key has a capital or a digit; `sk-fading-circle-wrapper` is a CSS class.
        #"(?<![A-Za-z0-9])sk-(?=[\w-]*[A-Z0-9])[\w-]{16,}"#,
        #"(?<![A-Za-z0-9])[sr]k_(?:live|test)_[A-Za-z0-9]{10,}"#,
        #"(?<![A-Za-z0-9])gh[pousr]_[A-Za-z0-9]{20,}"#,
        #"(?<![A-Za-z0-9])github_pat_\w{20,}"#,
        #"(?<![A-Za-z0-9])A[KS]IA[0-9A-Z]{16}(?![A-Za-z0-9])"#,
        #"(?<![A-Za-z0-9])xox[a-z]-[A-Za-z0-9-]{10,}"#,
        #"(?<![A-Za-z0-9])AIza[\w-]{30,}"#,
        #"(?<![A-Za-z0-9])eyJ[\w-]{8,}\.[\w-]{8,}(?:\.[\w-]+)?"#,
        // Without an END line (cut off, or one line read off the screen): the header and the base64 lines after it.
        #"-+BEGIN [A-Z ]*PRIVATE KEY-+(?:[\s\S]*?-+END [A-Z ]*PRIVATE KEY-+|(?:\s*[A-Za-z0-9+/=]{16,})*)"#,
    ].joined(separator: "|"))

    /// `NAME=value`, `name: "value"`, `let name: Type = "value"`. 1: name, 2: quote, 3: quoted value, 4: plain value.
    /// The value is only looked at, not used up, so an assignment inside it is found too.
    private static let assignment = regex(
        #"(?<![A-Za-z0-9_.-])([A-Za-z_][A-Za-z0-9_.-]*)["'`]?(?:[ \t]*:[ \t]*\w+\??(?=[ \t]*=))?[ \t]*(?::=|=>|[=:])(?![=:]|//)[ \t]*(?=(["'`])((?:\\.|(?!\2)[^\\\n])+)\2|(?!#[ \t])(\S+))"#)
    private static let secretWords = ["KEY", "TOKEN", "SECRET", "PASSWORD", "PASS"]
    private static let nameParts = regex("[A-Z]?[a-z]+|[A-Z]+(?![a-z])")
    private static let urlPassword = regex(#"(?i)\b[a-z][a-z0-9+.-]*://[^\s/:@"'`]*:([^\s/"'`]+)@(?=[\w\[])"#)
    /// `@@` is how text recognition sometimes reads `@`. Not `git@host:path`, `scheme://user@host`, `icon@2x.png` or `package@1.2.3-beta.rc`.
    private static let email = regex(
        #"(?<![\w.%+-])(?<!//)[\w.%+-]+@{1,2}(?![23]x\.|\d+\.\d+)(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,}+(?![\w-]|:[\w~./-]+/)"#)
    /// `+` and digits; a US number; or groups after a leading 0. The digit count is checked apart.
    private static let phone = regex([
        #"(?<![\w.+-])\+(?!\d{4}-\d\d-\d\d)[1-9](?:[ .()-]{0,2}\d){8,14}(?![\w])"#,
        #"(?<![\w.:/#+-])(?:1[ .-])?(?:\(\d{3}\) ?|\d{3}[ .-])\d{3}[ .-]\d{4}(?![\w:]|[.-]\d)"#,
        #"(?<![\w.:/#+-])\(?0\d{1,4}\)?(?:[ .-]\d{2,4}){2,4}(?![\w:]|[.-]\d)"#,
    ].joined(separator: "|"))
    /// Longest first; each length on its own, so `4111 1111 1111 1111 12/28` still gives the card.
    private static let cardPatterns = [
        #"\d{4}([ -])\d{4}\1\d{4}\1\d{4}\1\d{3}"#, #"\d{4}([ -])\d{4}\1\d{4}\1\d{4}"#,
        #"\d{4}([ -])\d{6}\1\d{5}"#, #"\d{4}([ -])\d{6}\1\d{4}"#, #"\d{13,19}"#,
    ].map { regex(#"(?<![\w.])"# + $0 + #"(?!\w|\.\d)"#) }

    private static func cards(in text: NSString) -> [NSRange] {
        cardPatterns.flatMap { $0.ranges(in: text) }.filter { isLuhn(digits(text.substring(with: $0))) }
    }

    /// A name in capitals counts when it contains one of the words, as in a `.env`. Any other name must have it as a
    /// whole part (`dbPassword`, not `bypass`), and its value must look like a literal, or half of any code would match.
    private static func assignedSecrets(in text: NSString) -> [NSRange] {
        assignment.matches(in: text as String, range: text.whole).compactMap { match in
            let name = text.substring(with: match.range(at: 1))
            let quoted = match.range(at: 3).location != NSNotFound
            var range = match.range(at: quoted ? 3 : 4)
            if name == name.uppercased() {
                guard secretWords.contains(where: name.contains) else { return nil }
                if !quoted { range = text.trim(range, CharacterSet(charactersIn: "\"'`;,")) }
            } else {
                let parts = nameParts.ranges(in: name as NSString).map { (name as NSString).substring(with: $0).uppercased() }
                guard parts.contains(where: { secretWords.contains($0) || ["PASSWD", "PASSPHRASE", "APIKEY"].contains($0) }) else { return nil }
                if !quoted {
                    range = text.trim(range, CharacterSet(charactersIn: "\"'`"))
                    let end = text.rangeOfCharacter(from: CharacterSet(charactersIn: "\"'`,;&)}]"), range: range)
                    if end.location != NSNotFound { range.length = end.location - range.location }
                }
                let value = text.substring(with: range)
                let hasDigit = value.contains(where: \.isNumber)
                if parts.contains(where: { $0.hasPrefix("PASS") || $0 == "SECRET" }) {
                    guard quoted || hasDigit, !value.contains("(") else { return nil }
                } else {
                    guard value.count >= 8, hasDigit, value.contains(where: \.isLetter), !value.contains("(") else { return nil }
                }
            }
            guard range.length > 0, !isPathOrPlainURL(text.substring(with: range)) else { return nil }
            return range
        }
    }

    private static func isPathOrPlainURL(_ value: String) -> Bool {
        let all = (value as NSString).whole
        return pathOrURL.firstMatch(in: value, options: .anchored, range: all)?.range == all
            && urlPassword.firstMatch(in: value, range: all) == nil
    }

    private static let pathOrURL = regex(
        #"(?<![\w/])(?:[A-Za-z][A-Za-z0-9+.-]*://|~/|\.{1,2}/|/(?:Users|Library|Applications|System|Volumes|private|home|root|etc|var|usr|opt|tmp|run|mnt|srv|bin|dev|app)/)[^\s"'`<>]*"#)
    private static let randomCandidate = regex(#"(?<![A-Za-z0-9+/_-])(?<!sha256-|sha384-|sha512-)[A-Za-z0-9+/_-]{24,}={0,2}"#)
    private static let identifier = regex(
        #"^(?:[0-9A-Za-z]{8}(?:-[0-9A-Za-z]{4}){3}-[0-9A-Za-z]{12}|01[0-9A-HJKMNP-TV-Z]{24})$"#) // UUID (any letter: recognition reads 1 as l), ULID

    /// Long strings that change between lower case, upper case and digits far more often than words and names do.
    /// ponytail: a cheap stand-in for entropy. Hex, also with a few misread letters, is never reported, because a hex key
    /// looks the same as a git SHA: only a name (`SECRET_KEY=`) gives it away. Tune the ratios if real recordings show misses.
    private static func randomStrings(in text: NSString) -> [NSRange] {
        let skipped = pathOrURL.ranges(in: text)
        return randomCandidate.ranges(in: text).filter { range in
            guard !skipped.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { return false }
            let value = text.substring(with: range)
            guard identifier.firstMatch(in: value, range: (value as NSString).whole) == nil else { return false }
            let kinds = value.map { $0.isNumber ? 0 : $0.isUppercase ? 1 : $0.isLowercase ? 2 : 3 }
            let count = kinds.filter { $0 != 3 }.count, digits = kinds.filter { $0 == 0 }.count
            let hex = value.filter(\.isHexDigit).count // about a third of a random string, all of a hash
            guard count >= 24, digits >= 1, Double(hex) < 0.85 * Double(count) else { return false }
            let changes = zip(kinds, kinds.dropFirst()).filter { $0 != $1 && $0 != 3 && $1 != 3 }.count
            let mixed = kinds.contains(1) && kinds.contains(2)
            return Double(changes) / Double(count) >= (mixed ? 0.42 : 0.25) && (mixed || digits >= 3)
        }
    }

    private static func digits(_ value: String) -> [Int] { value.compactMap(\.wholeNumberValue) }

    private static func isLuhn(_ digits: [Int]) -> Bool {
        guard digits.contains(where: { $0 != 0 }) else { return false }
        let sum = digits.reversed().enumerated().reduce(0) { sum, item in
            let doubled = item.element * (item.offset % 2 + 1)
            return sum + (doubled > 9 ? doubled - 9 : doubled)
        }
        return sum % 10 == 0
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern) // fixed patterns, all compiled by the tests
    }
}

private extension NSRegularExpression {
    func matches(in text: String, range: NSRange) -> [NSTextCheckingResult] { matches(in: text, options: [], range: range) }
    func firstMatch(in text: String, range: NSRange) -> NSTextCheckingResult? { firstMatch(in: text, options: [], range: range) }

    func ranges(in text: NSString, group: Int = 0) -> [NSRange] {
        matches(in: text as String, range: text.whole).map { $0.range(at: group) }.filter { $0.location != NSNotFound }
    }
}

private extension NSString {
    var whole: NSRange { NSRange(location: 0, length: length) }

    func rangeOfCharacter(from set: CharacterSet, range: NSRange) -> NSRange {
        rangeOfCharacter(from: set, options: [], range: range)
    }

    /// `range` without the characters of `set` at both ends.
    func trim(_ range: NSRange, _ set: CharacterSet) -> NSRange {
        let first = rangeOfCharacter(from: set.inverted, options: [], range: range)
        guard first.location != NSNotFound else { return NSRange(location: range.location, length: 0) }
        let last = rangeOfCharacter(from: set.inverted, options: .backwards, range: range)
        return NSRange(location: first.location, length: NSMaxRange(last) - first.location)
    }
}
