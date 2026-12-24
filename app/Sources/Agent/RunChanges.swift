import Foundation

/// A file a run changed, with its line counts; nil counts for a binary one.
struct ChangedFile: Equatable, Identifiable, Sendable {
    /// From the top of the repo.
    let path: String
    let added: Int?
    let removed: Int?
    var isNew = false
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

/// One line of a diff.
struct DiffLine: Equatable, Sendable {
    enum Kind: Sendable { case same, added, removed }
    let kind: Kind
    let text: String
}

/// Spec 021: what changed in the project since a run started, from git; the user's own edits are among it.
enum RunChanges {
    /// The project as it was at Start: a commit with its unsaved changes, and the files git didn't know.
    struct Base: Codable, Equatable, Sendable {
        var commit: String
        var untracked: [String]
    }

    /// Nil without git, or before the first commit. The commit isn't on any branch, so the user never sees it.
    static func base(_ project: String) async -> Base? {
        guard let head = await text(project, ["rev-parse", "--verify", "HEAD"]) else { return nil }
        let stash = await text(project, ["-c", "user.name=Recorder", "-c", "user.email=recorder@localhost", "stash", "create"])
        return Base(commit: stash ?? head, untracked: await untracked(project))
    }

    /// Nil when git can't tell.
    // ponytail: a file git didn't know at Start and Claude then edits isn't listed; snapshot untracked files too if that is missed.
    static func files(_ project: String, since base: Base) async -> [ChangedFile]? {
        guard let out = await git(project, ["diff", "--numstat", "-z", "--no-renames", "--no-ext-diff", "--no-textconv", base.commit, "--"]) else { return nil }
        let old = Set(base.untracked)
        var files = parse(out)
        guard let top = await text(project, ["rev-parse", "--show-toplevel"]) else { return files }
        for path in await untracked(project) where !old.contains(path) {
            files.append(ChangedFile(path: path, added: lines(top + "/" + path)?.count, removed: 0, isNew: true))
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// `git diff --numstat -z`: "added, tab, removed, tab, path", each ended by a NUL.
    static func parse(_ numstat: Data) -> [ChangedFile] {
        numstat.split(separator: 0).compactMap { entry in
            let parts = String(decoding: entry, as: UTF8.self).split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            return parts.count == 3 ? ChangedFile(path: String(parts[2]), added: Int(parts[0]), removed: Int(parts[1])) : nil
        }
    }

    /// A file's changed lines with three lines around them; empty for a binary file.
    static func diff(_ project: String, _ file: ChangedFile, since base: Base) async -> [DiffLine] {
        if file.isNew {
            guard let top = await text(project, ["rev-parse", "--show-toplevel"]) else { return [] }
            return (lines(top + "/" + file.path) ?? []).map { DiffLine(kind: .added, text: $0) }
        }
        let out = await git(project, ["diff", "--no-color", "--no-renames", "--no-ext-diff", "--no-textconv", base.commit, "--", ":(top,literal)" + file.path])
        return hunks(String(decoding: out ?? Data(), as: UTF8.self))
    }

    /// The lines of a unified diff, without its headers.
    static func hunks(_ patch: String) -> [DiffLine] {
        var out: [DiffLine] = [], inHunk = false
        for line in patch.components(separatedBy: "\n") {
            if line.hasPrefix("@@") { inHunk = true; continue }
            guard inHunk, let mark = line.first else { continue }
            switch mark {
            case "+": out.append(.init(kind: .added, text: String(line.dropFirst())))
            case "-": out.append(.init(kind: .removed, text: String(line.dropFirst())))
            case " ": out.append(.init(kind: .same, text: String(line.dropFirst())))
            default: break // "\ No newline at end of file"
            }
        }
        return out
    }

    /// Nil for a big or binary file.
    private static func lines(_ path: String) -> [String]? {
        guard let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int, size < 1_000_000,
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    private static func untracked(_ project: String) async -> [String] {
        let out = await git(project, ["ls-files", "-z", "--others", "--exclude-standard", "--full-name"]) ?? Data()
        return out.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Nil when git fails or says nothing.
    private static func text(_ project: String, _ args: [String]) async -> String? {
        guard let out = await git(project, args) else { return nil }
        let text = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .newlines)
        return text.isEmpty ? nil : text
    }

    /// The Terminal view starts before Claude Code asked whether the folder is trusted, so git runs no program the repo names
    /// here (`fsmonitor`, and external diffs above).
    private static func git(_ project: String, _ args: [String]) async -> Data? {
        let result = await Command.run("/usr/bin/git", ["--no-optional-locks", "-C", project, "-c", "core.fsmonitor=false"] + args)
        return result?.status == 0 ? result?.out : nil
    }
}
