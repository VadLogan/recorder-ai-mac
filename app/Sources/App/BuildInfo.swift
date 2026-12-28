import Foundation

/// Spec 012: which branch a Debug build came from, written into Info.plist at build time.
/// Release builds carry no keys, so `current` is nil and the menu shows nothing.
struct GitBuildInfo {
    let branch: String
    let commit: String
    let dirty: Bool

    static let current: GitBuildInfo? = {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let branch = info["RecorderGitBranch"] as? String else { return nil }
        return GitBuildInfo(branch: branch, commit: info["RecorderGitCommit"] as? String ?? "",
                            dirty: info["RecorderGitDirty"] as? String == "true")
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
