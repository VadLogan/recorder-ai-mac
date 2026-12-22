import XCTest
@testable import Recorder

/// B-052: the face tells the state without colour, and Reduce Motion (nil time) holds still.
@MainActor
final class BotPoseTests: XCTestCase {
    private let ok = RecordingStatus(length: .ok, voice: [])
    private let quiet = RecordingStatus(length: .ok, voice: [.tooQuiet])
    private let long = RecordingStatus(length: .over, voice: [])

    func testFaceFollowsTheCause() {
        XCTAssertEqual(HUDBot.pose(ok, at: nil).eyes, .open)
        XCTAssertTrue(HUDBot.pose(ok, at: nil).smile)
        XCTAssertEqual(HUDBot.pose(quiet, at: nil).eyes, .squint)
        XCTAssertNotNil(HUDBot.pose(quiet, at: nil).glow)
        XCTAssertEqual(HUDBot.pose(long, at: nil).eyes, .open)
        XCTAssertFalse(HUDBot.pose(long, at: nil).smile)
    }

    func testStaticPoseIsLevelAndLit() {
        for status in [ok, quiet, long] {
            let pose = HUDBot.pose(status, at: nil)
            XCTAssertEqual([pose.tilt, pose.lift, pose.lightOpacity, pose.eyeScale], [0, 0, 1, 1])
        }
    }

    func testLoops() {
        XCTAssertEqual(HUDBot.pose(ok, at: 0.6).lightOpacity, 0.15, accuracy: 0.001)
        XCTAssertEqual(HUDBot.pose(ok, at: 1.5).lift, -1.2, accuracy: 0.001)
        XCTAssertLessThan(HUDBot.pose(ok, at: 3.76).eyeScale, 0.1)
        XCTAssertEqual(HUDBot.pose(quiet, at: 0).tilt, -7, accuracy: 0.001)
        XCTAssertEqual(HUDBot.pose(quiet, at: 1.1).tilt, 7, accuracy: 0.001)
    }
}
