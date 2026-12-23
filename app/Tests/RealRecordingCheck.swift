import AVFoundation
import XCTest
@testable import Recorder

/// 047, opt-in: Make Secure on a real recording of `scripts/secure-check.html`. Reports what was found and missed, by planted
/// value, the file size and the time. `scripts/secure-check.sh` runs it. It works on a copy; the recording is only read. The
/// report names a value by its scene and type, never by its text.
///
/// `RECORDER_SECURE_PATH`: the recording's folder, or `drawn` for one made here from the same page. `RECORDER_SECURE_REPORT`:
/// where the report goes. `RECORDER_SECURE_KEEP`: a folder for the hidden version, to look at.
@MainActor
final class RealRecordingCheck: XCTestCase {
    struct Scene: Decodable {
        var pt: Int, look: String, values: [String: [String]]
        var name: String { "\(pt) pt, \(look == "scroll" ? "scrolling" : look)" }
        func value(_ type: SensitiveType) -> String { values[type.rawValue]!.joined() }
    }

    static let types: [SensitiveType] = [.key, .env, .password, .email, .phone, .card]

    static func scenes() throws -> [Scene] {
        let page = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../scripts/secure-check.html").standardizedFileURL
        let html = try String(contentsOf: page, encoding: .utf8), open = #"<script type="application/json" id="scenes">"#
        let start = try XCTUnwrap(html.range(of: open)).upperBound, end = try XCTUnwrap(html.range(of: "</script>", range: start..<html.endIndex)).lowerBound
        return try JSONDecoder().decode([Scene].self, from: Data(html[start..<end].utf8))
    }

    /// The page and the rules agree: each value is one its type's rule finds, and none is there twice.
    func testThePageHasOnlyValuesTheRulesFind() throws {
        let scenes = try Self.scenes()
        XCTAssertEqual(Set(scenes.filter { $0.look != "scroll" }.map(\.pt)), [11, 12, 13, 14])
        for scene in scenes {
            for type in Self.types {
                let value = scene.value(type), found = SensitiveText.find(in: Self.line(value, type))
                XCTAssertTrue(found.contains { $0.type == type }, "\(scene.name) \(type)")
            }
        }
        XCTAssertEqual(Set(scenes.flatMap { s in Self.types.map { SecureFindings.canonical(s.value($0), $0) } }).count, scenes.count * Self.types.count)
    }

    func testAReadingCountsForTheNearestPlantedValueOnly() throws {
        let planted = Self.planted(try Self.scenes()), phones = planted.indices.filter { planted[$0].type == .phone }
        func item(_ value: String, _ type: SensitiveType) -> SecureItem {
            SecureItem(id: 0, type: type, masked: "", values: [Secret(value: value)], covers: [], times: [])
        }
        for i in phones { XCTAssertEqual(Self.matched([item(planted[i].value, .phone)], planted), [i]) }
        let key = planted[0].value
        XCTAssertEqual(Self.matched([item(String(key.dropLast(2)) + "x", .key)], planted), [0], "a little misread")
        XCTAssertEqual(Self.matched([item("someone@else.org", .email)], planted), [])
    }

    /// As the page writes them.
    static func line(_ value: String, _ type: SensitiveType) -> String {
        switch type {
        case .key: "  openai: \"\(value)\","
        case .env: "SESSION_SECRET=\(value)"
        case .password: "DATABASE_URL=postgres://app:\(value)@db.example.com:5432/main"
        case .email: "  author: \"\(value)\","
        case .phone: "  support: \"\(value)\","
        default: "  testCard: \"\(value)\","
        }
    }

    func testReport() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["RECORDER_SECURE_PATH"] else { throw XCTSkip("RECORDER_SECURE_PATH not set") }
        let scenes = try Self.scenes(), fm = FileManager.default
        let maker = SecureJobTests()
        try await maker.setUp()
        defer { try? fm.removeItem(at: maker.root) }

        let source: URL
        if path == "drawn" {
            let pages = scenes.enumerated().map { i, scene in
                SecureJobTests.Page(from: Double(i) * 2, lines: Self.types.flatMap { ["  const maxTokens = 4096;", Self.line(scene.value($0), $0)] })
            }
            source = try await maker.recording(pages, size: CGSize(width: 1440, height: 900), seconds: Double(scenes.count) * 2, speech: [])
        } else {
            source = URL(fileURLWithPath: path, isDirectory: true)
        }
        // The copy goes into this test's own temporary library, which is deleted at the end.
        let library = maker.root.appendingPathComponent("copy", isDirectory: true), dir = library.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: dir)
        let package = try SecurePackage(dir), before = try await Self.media(package.media)

        let queue = SecureQueue(library: Library(root: library)), clock = ContinuousClock(), start = clock.now
        let job = queue.secure(dir)
        await job.task?.value
        guard job.state == .review else { return XCTFail("the check ended with \(job.state)") }
        let checking = Double((clock.now - start).components.seconds) + Double((clock.now - start).components.attoseconds) / 1e18
        let items = job.items, pictures = job.total, isSmall = job.isSmall
        let finish = clock.now
        job.finish()
        await job.task?.value
        guard case .secured(let hidden) = job.state else { return XCTFail("hiding ended with \(job.state)") }
        let hiding = Double((clock.now - finish).components.seconds)
        let after = try await Self.media(package.media)
        let again = try await SecureCheck.run(SecurePackage(dir), SecureOptions()) { _ in }.findings.items()

        let planted = Self.planted(scenes), inFirst = Self.matched(items, planted), inSecond = Self.matched(again, planted)
        let found = inFirst.count, types = Self.types
        func names(_ which: Set<Int>) -> [String] { which.sorted().map { "\(scenes[$0 / types.count].name): \(types[$0 % types.count].rawValue)" } }
        let missed = names(Set(planted.indices).subtracting(inFirst)), readable = names(inSecond)
        let rows = scenes.enumerated().map { s, scene in
            "| \(scene.name) |" + types.indices.map { t in
                let i = s * types.count + t
                return " \(inFirst.contains(i) ? "found" : "**missed**")\(inSecond.contains(i) ? ", **still readable**" : "") |"
            }.joined()
        }
        let others = items.filter { Self.matched([$0], planted).isEmpty }
        let kinds = Dictionary(grouping: others, by: \.type).sorted { $0.key < $1.key }.map { "\($0.value.count) \($0.key.rawValue)" }
        func mb(_ bytes: Int) -> String { String(format: "%.1f MB", Double(bytes) / 1_000_000) }
        let report = """
        # Make Secure on \(path == "drawn" ? "a drawn recording" : "a real recording")

        - Screen \(package.rect.map { "\(Int($0.width)) × \(Int($0.height)) pt" } ?? "?"), video \(Int(before.size.width)) × \(Int(before.size.height)) px\(isSmall ? " (smaller than the screen)" : ""), \(String(format: "%.0f", before.seconds)) s\(path != "drawn" && before.seconds < 75 ? ". **Shorter than the page: the last scenes may not be in it**" : "")
        - Video file \(mb(before.bytes)), \(mb(Int(Double(before.bytes) / before.seconds * 60))) a minute. After hiding \(mb(after.bytes))
        - Checked \(pictures) pictures in \(String(format: "%.0f s, %.2f s each", checking, checking / Double(max(1, pictures)))). Hiding took \(String(format: "%.0f s", hiding))
        - **Found \(found) of \(planted.count) planted values.** Hidden in all: \(hidden). Found besides the planted ones: \(kinds.isEmpty ? "nothing" : kinds.joined(separator: ", "))
        - Missed: \(missed.isEmpty ? "none" : missed.joined(separator: "; "))
        - Read again after hiding: \(readable.isEmpty ? "none of the planted values" : "**\(readable.joined(separator: "; "))**"). Anything else: \(again.count { Self.matched([$0], planted).isEmpty })

        | Scene | \(Self.types.map(\.rawValue).joined(separator: " | ")) |
        |---|\(String(repeating: "---|", count: Self.types.count))
        \(rows.joined(separator: "\n"))

        """
        if let out = environment["RECORDER_SECURE_REPORT"] { try report.write(toFile: out, atomically: true, encoding: .utf8) }
        if let keep = environment["RECORDER_SECURE_KEEP"], !keep.isEmpty {
            let to = URL(fileURLWithPath: keep, isDirectory: true)
            try fm.createDirectory(at: to, withIntermediateDirectories: true)
            try fm.copyItem(at: dir, to: to.appendingPathComponent(dir.lastPathComponent))
        }
        print(report)
    }

    static func planted(_ scenes: [Scene]) -> [(value: String, type: SensitiveType)] { scenes.flatMap { s in types.map { (s.value($0), $0) } } }

    /// The planted values that `items` have. Each reading counts for the nearest one only, with up to a fifth misread: made-up
    /// phones differ by three digits.
    static func matched(_ items: [SecureItem], _ planted: [(value: String, type: SensitiveType)]) -> Set<Int> {
        let wanted = planted.map { Array(SecureFindings.canonical($0.value, $0.type)) }
        return Set(items.flatMap(\.values).compactMap { read in
            let near = planted.indices.map { i -> (i: Int, distance: Int) in
                let read = Array(SecureFindings.canonical(read.value, planted[i].type))
                return (i, read.isEmpty ? .max : SecureFindings.distance(wanted[i], read))
            }.min { $0.distance < $1.distance }!
            return near.distance <= wanted[near.i].count / 5 ? near.i : nil
        })
    }

    static func media(_ url: URL) async throws -> (size: CGSize, seconds: Double, bytes: Int) {
        let asset = AVURLAsset(url: url)
        return (try await asset.loadTracks(withMediaType: .video).first?.load(.naturalSize) ?? .zero, try await asset.load(.duration).seconds,
                try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }
}
