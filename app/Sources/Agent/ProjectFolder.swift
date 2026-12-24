import AppKit

/// What a folder picked by hand turned out to be (021). The paths have their symlinks resolved, as the MCP server's do.
enum ProjectFolder: Equatable {
    /// Inside a git repo (then the repo's folder, a worktree's main repo), or holds `CLAUDE.md` or `.claude/`.
    case project(String)
    /// Neither: the user is asked.
    case unsure(String)
    /// The home folder or a system folder, with no way past.
    case refused(String)

    static func check(_ path: String, home: String = NSHomeDirectory()) -> ProjectFolder {
        let path = real(path) ?? path
        let refused: Set = [real(home) ?? home, "/", "/System", "/Library", "/Applications", "/usr"]
        if refused.contains(path) { return .refused(path) }
        // A home folder kept in git doesn't make every folder in it a project.
        if let top = repoTop(path), !refused.contains(top) { return .project(top) }
        let has = { (name: String) in FileManager.default.fileExists(atPath: path + "/" + name) }
        return has("CLAUDE.md") || has(".claude") ? .project(path) : .unsure(path)
    }

    /// Choose Folder… and Add Folder…: the system's panel, or nil when it was canceled.
    @MainActor static func pick() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder of a project you use Claude Code in."
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// The path the MCP server reports for the same folder (`realpath`; Foundation's own drops `/private`).
    private static func real(_ path: String) -> String? {
        guard let c = realpath(path, nil) else { return nil }
        defer { free(c) }
        return String(cString: c)
    }

    /// The git repo around `path`, found as `mcp/src/project.ts` finds it; nil outside one.
    private static func repoTop(_ path: String) -> String? {
        var top = URL(fileURLWithPath: path, isDirectory: true)
        while true {
            let git = top.appendingPathComponent(".git")
            if FileManager.default.fileExists(atPath: git.path) { return mainRepo(top, git) ?? top.path }
            if top.path == "/" { return nil }
            top.deleteLastPathComponent()
        }
    }

    /// A linked worktree's `.git` is a file naming `<main>/.git/worktrees/<name>`, whose `commondir` leads to `<main>/.git`.
    private static func mainRepo(_ top: URL, _ git: URL) -> String? {
        func text(_ url: URL) -> String? {
            (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let line = text(git)?.split(separator: "\n").first(where: { $0.hasPrefix("gitdir: ") }) else { return nil }
        let gitDir = URL(fileURLWithPath: String(line.dropFirst(8)), relativeTo: top)
        guard let common = text(gitDir.appendingPathComponent("commondir")),
              let main = real(common.hasPrefix("/") ? common : gitDir.path + "/" + common), main.hasSuffix("/.git") else { return nil }
        return String(main.dropLast(5))
    }
}
