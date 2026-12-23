import AVKit
import SwiftUI
import XCTest
@testable import Recorder

/// 047: what the card and the review say, and how a rectangle in the player becomes one in the picture.
@MainActor
final class SecureReviewTests: XCTestCase {
    func item(_ id: Int, _ type: SensitiveType, _ value: String, covers: [SecureCover] = [], times: [Double] = []) -> SecureItem {
        SecureItem(id: id, type: type, masked: SensitiveText.mask(value), values: [Secret(value: value)], covers: covers, times: times)
    }

    func cover(_ start: Double, _ end: Double, seen: Double? = nil) -> SecureCover {
        SecureCover(rect: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.1), start: start, end: end, seen: seen ?? start)
    }

    // MARK: Coordinates

    func assertSame(_ a: CGRect?, _ b: CGRect, accuracy: Double = 0.000001, _ message: String = "", line: UInt = #line) {
        guard let a else { return XCTFail("nothing \(message)", line: line) }
        for (a, b) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] {
            XCTAssertEqual(a, b, accuracy: accuracy, message, line: line)
        }
    }

    func testARectangleIsTheSameInThePlayerAndInThePictureAtAnyWindowSize() {
        let videos = [CGSize(width: 1728, height: 1084), CGSize(width: 2560, height: 1080), CGSize(width: 600, height: 1200), CGSize(width: 1280, height: 803)]
        let views = [CGSize(width: 228, height: 95), CGSize(width: 640, height: 352), CGSize(width: 1400, height: 827), CGSize(width: 300, height: 900)]
        for video in videos {
            for view in views {
                let space = PictureSpace(video: video, view: view)
                // The same place as AppKit's: letterboxed at two opposite sides, as large as fits.
                XCTAssertEqual(space.picture.width / space.picture.height, video.width / video.height, accuracy: 0.0001)
                XCTAssertTrue(abs(space.picture.width - view.width) < 0.001 || abs(space.picture.height - view.height) < 0.001)
                XCTAssertEqual(space.picture.midX, view.width / 2, accuracy: 0.001)
                XCTAssertEqual(space.picture.midY, view.height / 2, accuracy: 0.001)
                assertSame(space.unit(space.picture), CGRect(x: 0, y: 0, width: 1, height: 1))
                let there = CGRect(x: 0.2, y: 0.7, width: 0.3, height: 0.1)
                assertSame(space.unit(space.view(there)), there)
            }
        }
        // 1000 × 500 in 1000 × 1000: 250 pt of nothing above and below, and top is top.
        let space = PictureSpace(video: CGSize(width: 1000, height: 500), view: CGSize(width: 1000, height: 1000))
        assertSame(space.unit(CGRect(x: 100, y: 300, width: 200, height: 50)), CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.1))
        assertSame(space.unit(CGRect(x: -50, y: 0, width: 150, height: 300)), CGRect(x: 0, y: 0, width: 0.1, height: 0.1), "only what is on the picture")
        XCTAssertNil(space.unit(CGRect(x: 100, y: 0, width: 200, height: 200)), "beside the picture")
    }

    func testThePlayerDrawsItsPictureWhereThePreviewDrawsItsBoxes() async throws {
        let made = SecureJobTests()
        try await made.setUp()
        let url = try await made.media(SecureJobTests.pages, SecureJobTests.small, seconds: 2, tracks: 0)
        let item = AVPlayerItem(url: url), view = AVPlayerView()
        view.controlsStyle = .none
        view.player = AVPlayer(playerItem: item)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 700, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        for size in [CGSize(width: 700, height: 500), CGSize(width: 900, height: 300), CGSize(width: 228, height: 95)] {
            window.setContentSize(size)
            view.layoutSubtreeIfNeeded()
            // It follows the new size a moment later.
            let mine = PictureSpace(video: SecureJobTests.small, view: size).picture
            for _ in 0..<150 where abs(view.videoBounds.minX - mine.minX) > 1 || abs(view.videoBounds.width - mine.width) > 1 {
                try await Task.sleep(for: .milliseconds(20))
            }
            assertSame(view.videoBounds, mine, accuracy: 1, "\(size)")
        }
        window.close()
        try await made.tearDown()
    }

    // MARK: Drawn areas

    func testANewAreaLastsUntilTheNextSceneChange() {
        let frames = [KeyFrame(file: "1", t: 0, reason: .interval), KeyFrame(file: "2", t: 4, reason: .click),
                      KeyFrame(file: "3", t: 9, reason: .scene), KeyFrame(file: "4", t: 20, reason: .scene)]
        let rect = CGRect(x: 0, y: 0, width: 0.1, height: 0.1)
        func times(_ t: Double) -> [Double] { let a = SecureReview.area(rect, at: t, frames: frames); return [a.start, a.end] }
        XCTAssertEqual(times(3), [3, 9])
        XCTAssertEqual(times(9), [9, 20], "the change it begins at isn't the next one")
        XCTAssertEqual(times(21), [21, .infinity], "to the end, whatever the length is rounded to")
    }

    func testTimesAreReadAsTheyAreWritten() {
        for (t, text) in [(0, "0:00"), (9, "0:09"), (14.7, "0:14.7"), (61.25, "1:01.3"), (3725, "62:05"), (59.96, "1:00")] {
            XCTAssertEqual(SecureReview.clock(t), text)
        }
        for (text, t) in [("0:14.7", 14.7), ("1:01", 61), ("14", 14), (" 0:09,5 ", 9.5), ("1:02:05", 3725)] {
            XCTAssertEqual(try XCTUnwrap(SecureReview.seconds(text)), t, accuracy: 0.0001, text)
        }
        for text in ["", "abc", "-3", "0:-3", "inf", "nan", ":", "1::2", "1e3"] { XCTAssertNil(SecureReview.seconds(text), text) }
    }

    func testAnEditedAreaKeepsAValidRange() {
        let area = SecureArea(rect: CGRect(x: 0, y: 0, width: 1, height: 1), start: 5, end: 10)
        func edit(_ start: String?, _ end: String?) -> [Double]? { SecureReview.edited(area, start: start, end: end, duration: 60).map { [$0.start, $0.end] } }
        XCTAssertEqual(edit("0:02", nil), [2, 10])
        XCTAssertEqual(edit(nil, "0:30.5"), [5, 30.5])
        XCTAssertEqual(edit(nil, "1:00"), [5, .infinity], "the end of the video, all of it")
        XCTAssertEqual(edit(nil, "9:00"), [5, .infinity])
        XCTAssertNil(edit("0:10", nil), "nothing left")
        XCTAssertNil(edit(nil, "0:04"))
        XCTAssertNil(edit("1:00", "2:00"), "after the video")
        XCTAssertNil(edit("x", nil))
    }

    // MARK: Words

    func testTheListShowsMaskedValuesAndTimes() {
        let key = item(1, .key, SecureJobTests.key, covers: [cover(8.5, 22, seen: 9), cover(20, 22.5), cover(30, 31)], times: [9])
        XCTAssertEqual(SecureReview.meta(key, said: [], duration: 48), "\(key.masked) · 0:08–0:22, 0:30–0:31")
        XCTAssertFalse(SecureReview.meta(key, said: [], duration: 48).contains(SecureJobTests.key.dropFirst(6).prefix(6)))
        let email = item(2, .email, SecureJobTests.email, covers: [cover(9, .infinity)], times: [9, 14, 31])
        XCTAssertEqual(SecureReview.meta(email, said: [14], duration: 48), "\(email.masked) · 0:09–0:48, said 0:14, in a mark 0:31")
        let phone = item(3, .phone, SecureJobTests.phone, times: [31])
        XCTAssertEqual(SecureReview.meta(phone, said: [31], duration: 48), "\(phone.masked) · said 0:31")
        XCTAssertEqual(SecureReview.meta(item(4, .email, SecureJobTests.email), said: [], duration: 48), "\(email.masked) · in the title")
        let often = item(5, .env, SecureJobTests.password, covers: (0..<5).map { cover(Double($0) * 10, Double($0) * 10 + 2) }, times: [0])
        XCTAssertEqual(SecureReview.meta(often, said: [], duration: 48), "\(often.masked) · 0:00–0:02, 0:10–0:12 and 3 more")
        var visible = key
        visible.isTicked = false
        XCTAssertEqual(SecureReview.meta(visible, said: [], duration: 48), "\(key.masked) · Claude will see this", "still says which one (B-056)")
    }

    func testEveryTypeIsInOneGroupWithALabel() {
        let items = SensitiveType.allCases.filter { $0 != .area }.enumerated().map { item($0.offset, $0.element, "x") }
        let groups = SecureReview.groups(items)
        XCTAssertEqual(groups.map(\.title), ["Secrets", "Personal data"])
        XCTAssertEqual(groups.map { $0.items.map(\.type) }, [[.key, .env, .password, .custom], [.email, .phone, .card]])
        XCTAssertEqual(SecureReview.groups([items[0]]).map(\.title), ["Secrets"], "no empty group")
        XCTAssertEqual(Set(items.map { SecureReview.label($0.type) }).count, items.count)
    }

    func testTheTranscriptShowsWhatClaudeWillRead() {
        let segments = SecureJobTests.speech
        let items = [item(1, .email, SecureJobTests.email), item(2, .phone, SecureJobTests.phone), item(3, .env, SecureJobTests.password)]
        let texts = SecureReview.Texts(items, SecureOptions(), segments)
        XCTAssertEqual(texts.said, [1: [0], 2: [2.6], 3: [2.6]])
        XCTAssertNil(texts.line(1, segments[1].text, visible: []), "nothing in it")
        for visible in [Set<Int>(), [2], [1, 2, 3]] {
            for (n, s) in segments.enumerated() {
                guard let line = texts.line(n, s.text, visible: visible) else { continue }
                let shown = String(line.shown.characters).replacingOccurrences(of: "\u{2009}", with: "")
                XCTAssertEqual(shown, SecureTexts(items, SecureOptions()).hide(s.text, visible: visible).text, "what Finish writes")
                for value in [SecureJobTests.email, SecureJobTests.phone, SecureJobTests.password] { XCTAssertFalse(line.spoken.contains(value), "VoiceOver") }
            }
        }
        let hidden = try! XCTUnwrap(SecureReview.Texts.secured("I log in as [email], the test account."))
        XCTAssertEqual(String(hidden.characters).replacingOccurrences(of: "\u{2009}", with: ""), "I log in as [email], the test account.")
        XCTAssertEqual(hidden.runs.count, 3, "text, chip, text")
        XCTAssertNil(SecureReview.Texts.secured("Nothing here."))
    }

    func testBoxesFollowTheTimeAndTheTicks() {
        var hidden = item(1, .key, "a", covers: [cover(2, 4), cover(6, 7)]), visible = item(2, .key, "b", covers: [cover(0, 9)])
        visible.isTicked = false
        let area = SecureArea(rect: CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.1), start: 3, end: 5)
        func count(_ t: Double) -> Int { SecureReview.boxes([hidden, visible], [area], at: t).count }
        XCTAssertEqual([1, 2, 3, 4, 4.5, 5, 6.5, 8].map(count), [0, 1, 2, 2, 1, 0, 1, 0])
        hidden.isTicked = false
        XCTAssertEqual(count(2), 0)
    }
}
