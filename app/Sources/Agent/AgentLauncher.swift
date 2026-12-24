import AppKit
import os

private let log = Logger(subsystem: "io.github.vadlogan.recorder", category: "agent-run")

/// The user's own Claude Code (021): its program, and the PATH of their login shell, which its hooks and tools need.
struct ClaudeCode: Equatable, Sendable {
    let path: String
    let searchPath: String

    /// The app's environment with that PATH. What a Claude Code session around Recorder set for itself isn't passed on.
    func environment(terminal: Bool = false) -> [String: String] {
        var env = ProcessInfo.processInfo.environment.filter { $0.key != "CLAUDECODE" && !$0.key.hasPrefix("CLAUDE_CODE_") }
        env["PATH"] = searchPath
        if terminal {
            env["TERM"] = "xterm-256color"
            env["COLORTERM"] = "truecolor"
        }
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" } // an app started from the Finder has none
        return env
    }
}

/// Finds Claude Code, and hands a session to the macOS Terminal app.
enum AgentLauncher {
    static let installHelp = URL(string: "https://code.claude.com/docs/en/setup")!

    /// `claude` is on the PATH of an interactive login shell only (spec, Technical design). Only the two lines asked for are
    /// read from what the shell prints. Nil when there is none.
    static func find(shell: String = "/bin/zsh") async -> ClaudeCode? {
        let ask = #"printf '\n__recorder_path__%s\n__recorder_claude__%s\n' "$PATH" "$(whence -p claude)""#
        guard let out = await Command.run(shell, ["-lic", ask], timeout: 20)?.out else { return nil }
        return parse(String(decoding: out, as: UTF8.self))
    }

    static func parse(_ out: String) -> ClaudeCode? {
        func value(_ key: String) -> String? {
            out.split(separator: "\n").last { $0.hasPrefix(key) }.map { String($0.dropFirst(key.count)) }
        }
        guard let path = value("__recorder_claude__"), path.hasPrefix("/"), let search = value("__recorder_path__") else { return nil }
        return ClaudeCode(path: path, searchPath: search)
    }

    /// One shell word, whatever is in it.
    static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

    /// The `.command` file that carries a session on in Terminal, in its mode: without one it would take the user's default,
    /// which may ask less.
    static func script(project: String, session: String, mode: RunMode) -> String {
        "#!/bin/zsh -li\ncd \(quote(project)) && exec claude --resume \(quote(session)) --permission-mode \(mode.rawValue)\n"
    }

    /// Writes that file, for this user only.
    static func writeScript(project: String, session: String, mode: RunMode,
                            to dir: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let url = dir.appendingPathComponent("Recorder-\(session).command")
        try? FileManager.default.removeItem(at: url)
        guard FileManager.default.createFile(atPath: url.path, contents: Data(script(project: project, session: session, mode: mode).utf8),
                                             attributes: [.posixPermissions: 0o700]) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    @MainActor static func openInTerminal(_ script: URL) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: .init()) { _, error in
            if let error { log.error("Terminal can't open the session: \(error, privacy: .public)") }
        }
    }
}

/// Runs a short command to its end.
enum Command {
    /// Its exit status and output, or nil when it can't start. The output goes through a file: a login shell may leave
    /// something running that would keep a pipe open.
    static func run(_ executable: String, _ args: [String], in dir: String? = nil, env: [String: String]? = nil,
                    timeout: Double = 15) async -> (status: Int32, out: Data)? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("recorder-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: file) }
                nonisolated(unsafe) let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = args
                if let dir { process.currentDirectoryURL = URL(fileURLWithPath: dir, isDirectory: true) }
                if let env { process.environment = env }
                process.standardInput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
                      let out = try? FileHandle(forWritingTo: file) else { return done.resume(returning: nil) }
                process.standardOutput = out
                do { try process.run() } catch { return done.resume(returning: nil) }
                // An interactive shell ignores SIGTERM.
                let late = DispatchWorkItem { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: late)
                process.waitUntilExit()
                late.cancel()
                try? out.close()
                done.resume(returning: (process.terminationStatus, (try? Data(contentsOf: file)) ?? Data()))
            }
        }
    }
}
