import XCTest
@testable import Recorder

/// 047: how readings become items, and what is hidden when. No pictures here. Every value is made up.
final class SecureFindingsTests: XCTestCase {
    let samples = stride(from: 0.0, to: 5, by: 0.5).map { $0 }
    let place = CGRect(x: 0.2, y: 0.3, width: 0.3, height: 0.02)

    func found(_ type: SensitiveType, _ value: String, _ rect: CGRect? = nil, cut: Bool = false) -> ScreenReader.Finding {
        .init(type: type, values: [Secret(value: value)], rect: rect ?? place, isCut: cut)
    }

    func findings(_ pictures: [String: SecureFindings.Picture] = [:]) -> SecureFindings {
        SecureFindings(samples: samples, pictures: pictures, aspect: 0.5)
    }

    func testTheSameValueIsOneItemWithAllItsPlaces() {
        var f = findings()
        _ = f.add([found(.email, "anna@example.com")], t: 1)
        _ = f.add([found(.email, "Anna@@example.com", place.offsetBy(dx: 0, dy: 0.4))], t: 3)
        f.add(.email, Secret(value: "anna@example.com"), textAt: 4)
        f.add(.phone, Secret(value: "+44 20 7946 0958"), textAt: 2)
        f.add(.phone, Secret(value: "+44 20-7946-0958"), textAt: nil)
        let items = f.items()
        XCTAssertEqual(items.map(\.type), [.email, .phone])
        XCTAssertEqual(items[0].covers.count, 2)
        XCTAssertEqual(items[0].times, [1, 4])
        XCTAssertEqual(items[1].covers.count, 0)
        XCTAssertEqual(f.count, 2)
    }

    /// Reading one long key slightly differently from picture to picture must not make many items.
    func testMisreadingsOfTheSamePixelsAreOneItem() {
        let key = "sk-" + "proj-Qx7RmT2vKp9LwZ4nYb8HcD3f"
        var f = findings(), last: [SecureFindings.Place] = []
        for (n, value) in [key, key.replacingOccurrences(of: "m", with: "rn"), String(key.dropLast(9)) + "Xy", key].enumerated() {
            last = f.add([found(.key, value)], t: Double(n) / 2, previous: last, isSame: { _ in true })
        }
        XCTAssertEqual(f.items().count, 1)
        XCTAssertEqual(f.items()[0].covers, [SecureCover(rect: f.items()[0].covers[0].rect, start: 0, end: 2, seen: 0)])
    }

    /// Two readings of one value, first in different windows, then both at one place (whole picture and tile): one item.
    func testAPlaceReadBothWaysJoinsTheTwoItems() {
        let key = "sk-" + "proj-Qx7RmT2vKp9LwZ4nYb8HcD3f", other = key.replacingOccurrences(of: "m", with: "rn")
        var f = findings()
        _ = f.add([found(.key, key)], t: 0)
        _ = f.add([found(.key, other, place.offsetBy(dx: 0, dy: 0.4))], t: 1)
        XCTAssertEqual(f.items().count, 2)
        var both = found(.key, key)
        both.values.append(Secret(value: other))
        _ = f.add([both], t: 2)
        XCTAssertEqual(f.items().count, 1)
    }

    /// Code fonts draw a zero with a slash, and Vision reads it as `Ø`.
    func testASlashedZeroIsReadAsAZero() throws {
        let key = "AK" + "IA5ORZDBZM0X7FWV2E"
        XCTAssertEqual(ScreenReader.plain("openai: \"" + key.replacingOccurrences(of: "0", with: "Ø") + "\", søren@example.com"),
                       "openai: \"" + key + "\", søren@example.com")
        let image = SecureJobTests.draw(.init(from: 0, lines: ["  openai: \"\(key)\","]), CGSize(width: 1440, height: 900))
        XCTAssertEqual(try ScreenReader.read(image, SecureOptions()).map(\.type), [.key])
    }

    /// Two values on the same line of a list, one after the other, are two items: unticking one must not show the other.
    func testAnotherValueAtTheSamePlaceIsAnotherItem() {
        var f = findings()
        let first = f.add([found(.email, "anna12@example.com")], t: 0)
        _ = f.add([found(.email, "anna34@example.com")], t: 0.5, previous: first)
        XCTAssertEqual(f.items().count, 2)
    }

    func testAValueBeingTypedIsOneItemNamedByTheWholeValue() {
        var f = findings(), last: [SecureFindings.Place] = []
        for (n, value) in ["hun", "hunter", "hunter2secret"].enumerated() { last = f.add([found(.env, value)], t: Double(n) / 2, previous: last) }
        XCTAssertEqual(f.items().map(\.masked), [SensitiveText.mask("hunter2secret")])
    }

    func testATilesCutReadingJoinsTheWholeOne() {
        let whole = found(.key, "sk-" + "proj-Qx7RmT2vKp9L"), part = found(.env, "sk-p", CGRect(x: 0.2, y: 0.3, width: 0.05, height: 0.02), cut: true)
        for order in [[whole, part], [part, whole]] {
            let merged = ScreenReader.merged(order)
            XCTAssertEqual(merged.map(\.type), [.key])
            XCTAssertEqual(merged[0].values[0], whole.values[0])
        }
        let below = found(.env, "abc", place.offsetBy(dx: 0, dy: 0.025))
        XCTAssertEqual(ScreenReader.merged([whole, below]).count, 2, "the next line is another place")
    }

    // MARK: When

    func testACoverRunsFromTheSampleBeforeToTheSampleAfter() {
        var f = findings()
        for t in [1.0, 1.5, 2] { _ = f.add([found(.key, "k")], t: t) }
        let cover = f.items()[0].covers[0]
        XCTAssertEqual([cover.start, cover.end, cover.seen], [0.5, 2.5, 1])
        XCTAssertLessThan(cover.rect.minX, place.minX)
        XCTAssertGreaterThan(cover.rect.maxX, place.maxX)
        XCTAssertLessThan(cover.rect.minY, place.minY)
        XCTAssertGreaterThan(cover.rect.maxY, place.maxY)
        _ = f.add([found(.key, "k")], t: 4.5)
        XCTAssertEqual(f.items()[0].covers.last?.end, .infinity, "to the end of the video")
    }

    func testScrollingTextIsHiddenOnItsWay() {
        var f = findings()
        _ = f.add([found(.key, "k")], t: 1)
        _ = f.add([found(.key, "k", place.offsetBy(dx: 0, dy: 0.4))], t: 1.5)
        let way = f.items()[0].covers.filter { $0.start == 1 && $0.end == 1.5 }
        XCTAssertEqual(way.count, 1)
        XCTAssertTrue(way[0].rect.contains(place.offsetBy(dx: 0, dy: 0.2)))
    }

    // MARK: Key frames and stills

    func testAKeyFrameGetsItsOwnBoxesTheVideosAndBothNeighbours() {
        let pictures = ["frames/0001.jpg": SecureFindings.Picture(t: 1.2, latest: 1.25), "frames/0002.jpg": .init(t: 3, latest: 3.05)]
        for (t, file, expected) in [(1.2, "frames/0001.jpg", 1), (1.2, nil, 1), (1, nil, 1), (1.5, nil, 1), (0.5, nil, 0), (2, nil, 0)] as [(Double, String?, Int)] {
            var f = findings(pictures)
            _ = f.add([found(.key, "k")], t: t, file: file)
            let id = f.items()[0].id
            XCTAssertEqual(f.boxes(ticked: [id], areas: [])["frames/0001.jpg"]?.count ?? 0, expected, "\(t)")
            XCTAssertNil(f.boxes(ticked: [id], areas: [])["frames/0002.jpg"])
            XCTAssertEqual(f.boxes(ticked: [], areas: []).count, 0, "unticked")
            XCTAssertEqual(f.count(in: "frames/0001.jpg"), expected)
        }
    }

    func testADrawnAreaHidesTheKeyFramesOfItsTime() {
        let f = findings(["a": .init(t: 1, latest: 1.05), "still": .init(t: 2.3, latest: 2.45), "b": .init(t: 3, latest: 3.05)])
        let rect = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)
        func hidden(_ start: Double, _ end: Double) -> [String] { f.boxes(ticked: [], areas: [.init(rect: rect, start: start, end: end)]).keys.sorted() }
        XCTAssertEqual(hidden(1, 3), ["a", "still"], "up to the next scene, not into it")
        XCTAssertEqual(hidden(2.4, 3), ["still"], "the still shows the moment before its mark at 2.4")
        XCTAssertEqual(hidden(1.1, 2), [])
    }

    func testValuesNeverPrintThemselves() {
        let secret = Secret(value: "hunter2"), finding = found(.env, "hunter2")
        var dumped = ""
        dump(finding, to: &dumped)
        for text in ["\(secret)", String(reflecting: secret), "\(finding)", String(describing: Optional(secret)), dumped] {
            XCTAssertFalse(text.contains("hunter2"))
        }
    }
}
