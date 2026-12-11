import XCTest
@testable import Recorder

final class VoiceCheckTests: XCTestCase {
    /// Feeds one buffer every 20 ms from `from` to `to` (seconds since start) and returns the last result.
    @discardableResult
    private func feed(_ check: inout VoiceCheck, _ from: Double, _ to: Double, rms: Float, peak: Float = -20) -> Set<VoiceProblem> {
        var t = from
        var result: Set<VoiceProblem> = []
        while t < to {
            result = check.add(time: t, rmsDb: rms, peakDb: peak)
            t += 0.02
        }
        return result
    }

    func testNoInputAfterFiveSecondsOfSilence() {
        var check = VoiceCheck()
        XCTAssertEqual(feed(&check, 0, 4.9, rms: -120), [])
        XCTAssertEqual(feed(&check, 4.9, 5.2, rms: -120), [.noInput])
    }

    func testTooQuiet() {
        var check = VoiceCheck()
        XCTAssertEqual(feed(&check, 0, 6, rms: -50), [.tooQuiet])
    }

    func testQuietRoomStaysGreen() {
        var check = VoiceCheck()
        XCTAssertEqual(feed(&check, 0, 20, rms: -70), [])
    }

    func testNormalSpeechStaysGreen() {
        var check = VoiceCheck()
        XCTAssertEqual(feed(&check, 0, 20, rms: -25, peak: -6), [])
    }

    func testClipping() {
        var check = VoiceCheck()
        feed(&check, 0, 4, rms: -25)
        XCTAssertEqual(check.add(time: 4.0, rmsDb: -10, peakDb: 0), [])
        XCTAssertEqual(check.add(time: 4.5, rmsDb: -10, peakDb: -0.3), [])
        XCTAssertEqual(check.add(time: 5.0, rmsDb: -10, peakDb: 0), [.clipping])
        // Three clips spread over more than 2 s are not clipping.
        var spread = VoiceCheck()
        feed(&spread, 0, 4, rms: -25)
        for t in [4.0, 5.1, 6.2] { XCTAssertEqual(spread.add(time: t, rmsDb: -10, peakDb: 0), []) }
    }

    func testRecoveryAfterThreeSeconds() {
        var check = VoiceCheck()
        XCTAssertEqual(feed(&check, 0, 6, rms: -120), [.noInput])
        // Sound comes back: the problem holds for 3 s, then clears.
        XCTAssertEqual(feed(&check, 6, 8.9, rms: -25), [.noInput])
        XCTAssertEqual(feed(&check, 8.9, 9.2, rms: -25), [])
    }

    func testClippingRecovers() {
        var check = VoiceCheck()
        feed(&check, 0, 4, rms: -25)
        for t in [4.0, 4.1, 4.2] { _ = check.add(time: t, rmsDb: -10, peakDb: 0) }
        // The first clip leaves the 2 s window at 6.0 (only two left), then 3 s recovery.
        XCTAssertEqual(feed(&check, 4.22, 8.9, rms: -25), [.clipping])
        XCTAssertEqual(feed(&check, 8.9, 9.3, rms: -25), [])
    }

    func testIgnoredInFirstThreeSeconds() {
        var check = VoiceCheck()
        for t in [0.5, 0.6, 0.7, 2.9] { XCTAssertEqual(check.add(time: t, rmsDb: -10, peakDb: 0), []) }
        // Clipping at the very start isn't reported once the grace period ends either (it has to recur).
        XCTAssertEqual(feed(&check, 3.0, 3.5, rms: -25), [])
    }

    func testStatusPriority() {
        let red = RecordingStatus(length: .over, voice: [.clipping])
        XCTAssertEqual(red.color, .red)
        XCTAssertEqual(red.reasons, [.length(.over), .voice(.clipping)])
        XCTAssertEqual(red.short, "Over 10 min")

        let yellow = RecordingStatus(length: .warn, voice: [.tooQuiet])
        XCTAssertEqual(yellow.color, .yellow)
        XCTAssertEqual(yellow.reasons.map(\.text), [
            "I can't hear you well — move closer to the mic",
            "Over 5 min — consider wrapping up",
        ])
        XCTAssertEqual(yellow.short, "Can't hear you")
        XCTAssertTrue(yellow.poorVoice)
        XCTAssertEqual(yellow.accessibilityLabel, "Recording, can't hear you well, over 5 minutes")

        let red2 = RecordingStatus(length: .warn, voice: [.noInput])
        XCTAssertEqual(red2.color, .red)
        XCTAssertEqual(red2.short, "No mic input")

        let green = RecordingStatus(length: .ok, voice: [])
        XCTAssertEqual(green.color, .green)
        XCTAssertEqual(green.reasons, [])
        XCTAssertEqual(green.short, "Recording")
        XCTAssertFalse(green.poorVoice)
        XCTAssertFalse(RecordingStatus(length: .over, voice: []).poorVoice)
    }
}
