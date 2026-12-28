import XCTest
@testable import Recorder

final class BuildInfoTests: XCTestCase {
    func testLabel() {
        XCTAssertEqual(BuildInfo.label(branch: "feature/012-build-info-menu"), "Feature 012 · build-info-menu")
        XCTAssertEqual(BuildInfo.label(branch: "fix/B-014-stable-dev-signing"), "Bug B-014 · stable-dev-signing")
        XCTAssertEqual(BuildInfo.label(branch: "user/feature/012-build-info-menu-0524d3"), "Feature 012 · build-info-menu-0524d3")
        XCTAssertEqual(BuildInfo.label(branch: "claude/fix/B-7-x"), "Bug B-7 · x")
        XCTAssertNil(BuildInfo.label(branch: "main"))
        XCTAssertNil(BuildInfo.label(branch: ""))
        XCTAssertNil(BuildInfo.label(branch: "claude/012-build-info-menu-0524d3"))
        XCTAssertNil(BuildInfo.label(branch: "myfeature/012-x"))
    }

    func testDetail() {
        let hash = "4d9aed2c0ffee0000000000000000000000000000"
        XCTAssertEqual(BuildInfo(branch: "main", commit: hash, dirty: true).detail, "main @ 4d9aed2 (modified)")
        XCTAssertEqual(BuildInfo(branch: "", commit: hash, dirty: false).detail, "unknown branch @ 4d9aed2")
        XCTAssertEqual(BuildInfo(branch: "", commit: "", dirty: false).detail, "unknown build")
        XCTAssertEqual(BuildInfo(branch: "main", commit: hash, dirty: false).copyText, "main@\(hash)")
    }

    /// The test host is a Debug Recorder.app, so the build phase must have written its keys (B-069).
    /// The keys went missing on every build after the first, so only a repeated run can catch that.
    func testBuildPhaseWroteTheKeys() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        let current = try XCTUnwrap(BuildInfo.current, "no RecorderGit* keys in the built Info.plist")
        XCTAssertEqual(current.branch, try XCTUnwrap(info["RecorderGitBranch"] as? String))
        XCTAssertEqual(current.commit, try XCTUnwrap(info["RecorderGitCommit"] as? String))
        XCTAssertEqual(current.dirty, try XCTUnwrap(info["RecorderGitDirty"] as? Bool))
    }
}
