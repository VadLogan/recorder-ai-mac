import AppKit
import SwiftTerm
import SwiftUI

/// One entry of `claude agents --json`.
struct ClaudeSession: Decodable, Equatable, Sendable {
    var pid: Int32?
    var sessionId: String?
    /// "busy", "waiting" or "idle"; missing in the first seconds.
    var status: String?

    static func parse(_ data: Data) -> [ClaudeSession]? { try? JSONDecoder().decode([ClaudeSession].self, from: data) }

    /// Claude Code's own file of a session. Recorder keeps no copy of what was said.
    static func file(of session: String) -> URL? {
        let folder = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        // The project's folder in there has a name of Claude Code's making, so look for the session in each.
        let projects = try? FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("projects"), includingPropertiesForKeys: nil)
        return projects?.map { $0.appendingPathComponent(session + ".jsonl") }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// Spec 021: the interactive `claude` in a terminal of ours. Everything on its screen is Claude Code's own; Recorder types
/// nothing but what the user inserts.
@Observable @MainActor
final class AgentTerminal {
    @ObservationIgnored let view: RunTerminalView
    private(set) var isRunning = false
    /// Claude Code said it isn't showing a choice, so Insert can't land in one.
    private(set) var canInsert = false
    /// It ended by itself, not by `stop`.
    @ObservationIgnored var onExit: () -> Void = {}
    @ObservationIgnored private var isStopping = false
    @ObservationIgnored private var startedAt = Date.distantPast
    @ObservationIgnored private(set) var wasListed = false
    @ObservationIgnored private var wasBusy = false
    /// How long the session's file was at the start: the mode is read from what comes after. Nil once that is settled.
    @ObservationIgnored var logStart: Int?

    init(defaults: UserDefaults = .standard) {
        view = RunTerminalView(defaults: defaults)
        view.onEnd = { [weak self] in self?.processEnded() }
    }

    static func arguments(resuming: Bool, session: String, mode: RunMode, message: String?) -> [String] {
        // `auto`: Claude Code draws in the colours of the terminal it is in, for this run only; the user's setting stays.
        [resuming ? "--resume" : "--session-id", session, "--permission-mode", mode.rawValue, "--settings", #"{"theme":"auto"}"#]
            + (message.map { [$0] } ?? [])
    }

    func start(_ claude: ClaudeCode, resuming: Bool, session: String, mode: RunMode, message: String?, in project: String) {
        guard !isRunning else { return }
        isRunning = true
        isStopping = false
        canInsert = false
        wasListed = false
        wasBusy = false
        startedAt = .now
        view.startProcess(executable: claude.path, args: Self.arguments(resuming: resuming, session: session, mode: mode, message: message),
                          environment: claude.environment(terminal: true).map { "\($0.key)=\($0.value)" }, currentDirectory: project)
    }

    /// SIGTERM, and SIGKILL when that isn't enough.
    func stop() {
        guard isRunning, !isStopping else { return }
        isStopping = true
        canInsert = false
        view.terminate()
        let pid = view.process.shellPid
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if let self, isRunning, isStopping, pid > 0, view.process.shellPid == pid { kill(pid, SIGKILL) }
        }
    }

    /// Returns once the process is gone.
    func ended() async {
        while isRunning { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func processEnded() {
        guard isRunning else { return }
        isRunning = false
        canInsert = false
        // What a killed program leaves behind: the other screen, a hidden cursor, mouse and paste modes.
        view.feed(text: "\u{1b}[?1049l\u{1b}[?25h\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l\u{1b}[?1006l\u{1b}[?2004l\u{1b}[0m\r\n")
        if !isStopping { onExit() }
    }

    /// Types at the cursor as a paste, so no part of it can be taken for a key, and never presses Return.
    func insert(_ text: String) {
        guard isRunning, canInsert else { return }
        view.pasteText(text + " ")
        view.lastInput = .now
    }

    var wasUsedLately: Bool { view.lastInput.timeIntervalSinceNow > -10 }

    /// The state Claude Code reports for this terminal's session; nil while there is nothing new to tell.
    func state(in sessions: [ClaudeSession], session: String, now: Date = .now) -> RunState? {
        guard isRunning, !isStopping else { return nil }
        let entry = sessions.first { $0.sessionId == session } ?? sessions.first { $0.pid == view.process.shellPid }
        let state = Self.state(entry, wasListed: wasListed, wasBusy: wasBusy, seconds: now.timeIntervalSince(startedAt))
        if entry != nil { wasListed = true }
        if entry?.status == "busy" || entry?.status == "waiting" { wasBusy = true }
        canInsert = entry?.status == "busy" || entry?.status == "idle"
        return state
    }

    nonisolated static func state(_ entry: ClaudeSession?, wasListed: Bool, wasBusy: Bool, seconds: Double) -> RunState? {
        guard let entry else {
            // Not listed yet: Claude Code asks whether to trust the folder, or to sign in.
            return !wasListed && seconds > 5 ? .needsInput : nil
        }
        switch entry.status {
        case "busy": return .working
        case "waiting": return .needsInput
        // It is idle as well before it takes the command it was started with.
        case "idle": return wasBusy || seconds > 20 ? .done : nil
        default: return nil
        }
    }
}

/// The terminal itself: the app's colours, Terminal's shortcuts and a text size that is remembered.
final class RunTerminalView: LocalProcessTerminalView {
    static let sizeKey = "agentRun.terminalTextSize"
    var onEnd: () -> Void = {}
    /// When the user last typed or pasted.
    var lastInput = Date.distantPast
    private let defaults: UserDefaults
    private let guardian = TerminalGuard()

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let size = defaults.object(forKey: Self.sizeKey) as? Double ?? 12.5
        super.init(frame: NSRect(x: 0, y: 0, width: 700, height: 560), font: .monospacedSystemFont(ofSize: size, weight: .regular), options: .default)
        terminalDelegate = guardian
        applyColors(notify: false)
        setAccessibilityLabel("Terminal")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        super.processTerminated(source, exitCode: exitCode)
        onEnd()
    }

    override func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        super.processFailedToStart(source, error: error)
        onEnd()
    }

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        lastInput = .now
        super.send(source: source, data: data)
    }

    // MARK: Colours

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors(notify: true)
    }

    /// The 16 colours programs pick by number: Terminal's light and dark sets, readable on our backgrounds.
    private static let light: [UInt32] = [0x1D1F23, 0xB8321F, 0x1E7A41, 0x8A5A00, 0x2459B8, 0x8E3A8E, 0x146C7A, 0x6B675F,
                                          0x5E5A53, 0xD0442F, 0x2A9152, 0xA36B00, 0x2F6FE4, 0xA64CA6, 0x1B8294, 0x1D1F23]
    private static let dark: [UInt32] = [0x22252A, 0xFF8A7A, 0x3DDC74, 0xFFC83D, 0x8FB8FF, 0xE39BE3, 0x6FD3E3, 0xD9D4CA,
                                         0x9C978E, 0xFFA396, 0x7BE8A1, 0xFFD975, 0xB4CFFF, 0xEDBBED, 0x9DE3EE, 0xFFFFFF]

    private func applyColors(notify: Bool) {
        let isDark = effectiveAppearance.isDark
        effectiveAppearance.performAsCurrentDrawingAppearance {
            nativeForegroundColor = NSColor(hex: isDark ? 0xE4DFD5 : 0x1D1F23)
            nativeBackgroundColor = NSColor(hex: isDark ? 0x0B0C0E : 0xFFFFFF)
            caretColor = NSColor(hex: isDark ? 0xF2EDE3 : 0x1D1F23)
            selectedTextBackgroundColor = NSColor(hex: isDark ? 0x34373E : 0xD9D6CF)
        }
        installColors((isDark ? Self.dark : Self.light).map {
            SwiftTerm.Color(red: UInt16($0 >> 16 & 0xFF) * 257, green: UInt16($0 >> 8 & 0xFF) * 257, blue: UInt16($0 & 0xFF) * 257)
        })
        updateColorScheme(isDark ? .dark : .light, notify: notify)
    }

    // MARK: Shortcuts

    /// ⌘F, ⌘+ and ⌘− anywhere in the terminal, its find bar included; ⌘C and ⌘V in the terminal itself. The main window
    /// asks before its own shortcuts, whose ⌘F is the sidebar's search.
    func handleShortcut(_ event: NSEvent, isFocused: Bool) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard event.type == .keyDown, flags == .command || flags == [.command, .shift], let key = event.charactersIgnoringModifiers else { return false }
        switch key {
        case "f" where flags == .command:
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.showFindInterface.rawValue
            performTextFinderAction(item)
        case "+", "=": zoom(1)
        case "-" where flags == .command: zoom(-1)
        case "c" where flags == .command && isFocused: copy(self)
        case "v" where flags == .command && isFocused:
            lastInput = .now
            paste(self)
        default: return false
        }
        return true
    }

    private func zoom(_ by: CGFloat) {
        let size = min(max(font.pointSize + by, 8), 32)
        defaults.set(Double(size), forKey: Self.sizeKey)
        font = .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// The terminal `responder` is in, if any.
    static func around(_ responder: NSResponder?) -> RunTerminalView? {
        var view = responder as? NSView
        // A text field being edited: its editor belongs to the window's hierarchy at the field's place.
        while let v = view {
            if let terminal = v as? RunTerminalView { return terminal }
            view = v.superview
        }
        return nil
    }
}

/// Stands between a terminal and its view, whose own answer to a program that asks for the clipboard (OSC 52) is to type it
/// in; anything printed can ask. That method can't be overridden, so everything else is passed on from here (B-061).
/// Kitty's clipboard requests (OSC 5522) aren't passed on either: SwiftTerm turns them down by default.
// ponytail: SwiftTerm has defaults for most of these, so a new one it adds is only missed by reading its protocol on an update.
private final class TerminalGuard: TerminalViewDelegate {
    private func view(_ source: TerminalView) -> LocalProcessTerminalView? { source as? LocalProcessTerminalView }

    func clipboardRead(source: TerminalView) -> Data? { nil }

    func clipboardCopy(source: TerminalView, content: Data) { view(source)?.clipboardCopy(source: source, content: content) }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { view(source)?.send(source: source, data: data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { view(source)?.sizeChanged(source: source, newCols: newCols, newRows: newRows) }
    func setTerminalTitle(source: TerminalView, title: String) { view(source)?.setTerminalTitle(source: source, title: title) }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) { view(source)?.hostCurrentDirectoryUpdate(source: source, directory: directory) }
    func scrolled(source: TerminalView, position: Double) { view(source)?.scrolled(source: source, position: position) }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) { view(source)?.rangeChanged(source: source, startY: startY, endY: endY) }
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) { view(source)?.requestOpenLink(source: source, request: request) }
    func bell(source: TerminalView, style: BellStyle) { view(source)?.bell(source: source, style: style) }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) { view(source)?.iTermContent(source: source, content: content) }
    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) { view(source)?.programStatusChanged(source: source, records: records) }
    func selectionFinished(source: TerminalView) { view(source)?.selectionFinished(source: source) }
    func progressReport(source: TerminalView, report: Terminal.ProgressReport) { view(source)?.progressReport(source: source, report: report) }
    func notification(source: TerminalView, title: String, body: String) { view(source)?.notification(source: source, title: title, body: body) }
}

/// Shows the run's terminal, which outlives the page. It never takes the focus by itself.
struct TerminalHost: NSViewRepresentable {
    let view: RunTerminalView

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ host: NSView, context: Context) {
        guard view.superview !== host else { return }
        host.subviews.forEach { $0.removeFromSuperview() }
        view.frame = host.bounds
        view.autoresizingMask = [.width, .height]
        host.addSubview(view)
    }
}
