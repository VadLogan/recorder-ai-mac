import XCTest
@testable import Recorder

final class BuildInfoTests: XCTestCase {
    func testLabel() {
        XCTAssertEqual(GitBuildInfo.label(branch: "feature/012-build-info-menu"), "Feature 012 · build-info-menu")
        XCTAssertEqual(GitBuildInfo.label(branch: "fix/B-014-stable-dev-signing"), "Bug B-014 · stable-dev-signing")
        XCTAssertEqual(GitBuildInfo.label(branch: "user/feature/012-build-info-menu-0524d3"), "Feature 012 · build-info-menu-0524d3")
        XCTAssertEqual(GitBuildInfo.label(branch: "claude/fix/B-7-x"), "Bug B-7 · x")
        XCTAssertNil(GitBuildInfo.label(branch: "main"))
        XCTAssertNil(GitBuildInfo.label(branch: ""))
        XCTAssertNil(GitBuildInfo.label(branch: "claude/012-build-info-menu-0524d3"))
        XCTAssertNil(GitBuildInfo.label(branch: "myfeature/012-x"))
    }

    func testDetail() {
        let hash = "4d9aed2c0ffee0000000000000000000000000000"
        XCTAssertEqual(GitBuildInfo(branch: "main", commit: hash, dirty: true).detail, "main @ 4d9aed2 (modified)")
        XCTAssertEqual(GitBuildInfo(branch: "", commit: hash, dirty: false).detail, "unknown branch @ 4d9aed2")
        XCTAssertEqual(GitBuildInfo(branch: "", commit: "", dirty: false).detail, "unknown build")
        XCTAssertEqual(GitBuildInfo(branch: "main", commit: hash, dirty: false).copyText, "main@\(hash)")
    }

    /// The test host is a Debug Recorder.app, so the build phase must have written what git knows (B-069)
    /// and left out what it doesn't: no branch on a detached HEAD, nothing without git (B-072).
    /// The keys went missing on every build after the first, so only a repeated run can catch that.
    func testBuildPhaseWroteWhatGitKnows() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        let branch = try git("symbolic-ref", "--short", "-q", "HEAD")
        let commit = try git("rev-parse", "-q", "--verify", "HEAD")
        XCTAssertEqual(info["RecorderGitBranch"] as? String, branch)
        XCTAssertEqual(info["RecorderGitCommit"] as? String, commit)
        let dirty = info["RecorderGitDirty"] as? String
        XCTAssertTrue(commit == nil ? dirty == nil : ["true", "false"].contains(dirty), "dirty: \(dirty ?? "absent")")

        let current = try XCTUnwrap(GitBuildInfo.current, "a Debug build always has the menu section")
        XCTAssertEqual(current.branch, branch ?? "")
        XCTAssertEqual(current.commit, commit ?? "")
        XCTAssertEqual(current.dirty, dirty == "true")
    }

    /// What git says about this checkout, nil when it doesn't know.
    private func git(_ arguments: String...) throws -> String? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", URL(fileURLWithPath: #filePath).deletingLastPathComponent().path] + arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()
        return process.terminationStatus == 0 && !output.isEmpty ? output : nil
    }
}
