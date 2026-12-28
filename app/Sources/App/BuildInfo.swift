import Foundation

/// Spec 012: which branch a Debug build came from, written into Info.plist at build time.
/// A key is absent when git didn't know the value; that is "" here (B-072).
struct GitBuildInfo {
    let branch: String
    let commit: String
    let dirty: Bool

    /// nil in Release builds, so the menu shows nothing. A Debug build without git still says "unknown build".
    static let current: GitBuildInfo? = {
        #if DEBUG
        let info = Bundle.main.infoDictionary ?? [:]
        return GitBuildInfo(branch: info["RecorderGitBranch"] as? String ?? "",
                            commit: info["RecorderGitCommit"] as? String ?? "",
                            dirty: info["RecorderGitDirty"] as? String == "true")
        #else
        return nil
        #endif
    }()

    /// Line 1: "Feature 012 · slug" or "Bug B-014 · slug", nil for any other branch.
    static func label(branch: String) -> String? {
        if let m = branch.firstMatch(of: /(?:^|\/)feature\/(\d+)-(.+)$/) { return "Feature \(m.1) · \(m.2)" }
        if let m = branch.firstMatch(of: /(?:^|\/)fix\/B-(\d+)-(.+)$/) { return "Bug B-\(m.1) · \(m.2)" }
        return nil
    }

    var label: String? { Self.label(branch: branch) }

    /// Line 2: "<branch> @ <short hash>", plus " (modified)".
    var detail: String {
        if commit.isEmpty { return "unknown build" }
        return "\(branch.isEmpty ? "unknown branch" : branch) @ \(commit.prefix(7))\(dirty ? " (modified)" : "")"
    }

    /// What clicking either line copies.
    var copyText: String { "\(branch.isEmpty ? "unknown branch" : branch)@\(commit)" }
}
