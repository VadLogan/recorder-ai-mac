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
    /// What the header shows; the last of it stays when the run ends.
    private(set) var facts: RunFacts?
    @ObservationIgnored private var factsFile: URL?

    init(defaults: UserDefaults = .standard) {
        view = RunTerminalView(defaults: defaults)
        view.onEnd = { [weak self] in self?.processEnded() }
    }

    static func arguments(resuming: Bool, session: String, mode: RunMode, message: String?) -> [String] {
        [resuming ? "--resume" : "--session-id", session, "--permission-mode", mode.rawValue]
            + ClaudeLook.arguments(session: session) + (message.map { [$0] } ?? [])
    }

    func start(_ claude: ClaudeCode, resuming: Bool, session: String, mode: RunMode, message: String?, in project: String) {
        guard !isRunning else { return }
        isRunning = true
        isStopping = false
        canInsert = false
        wasListed = false
        wasBusy = false
        startedAt = .now
        factsFile = RunFacts.file(of: session)
        ClaudeLook.write()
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
        readFacts()
        if let factsFile { try? FileManager.default.removeItem(at: factsFile) }
        // What a killed program leaves behind: the other screen, a hidden cursor, mouse and paste modes.
        view.feed(text: "\u{1b}[?1049l\u{1b}[?25h\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l\u{1b}[?1006l\u{1b}[?2004l\u{1b}[0m\r\n")
        if !isStopping { onExit() }
    }

    func readFacts() {
        if let read = factsFile.flatMap(RunFacts.read), read != facts { facts = read }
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

/// The terminal itself: `Satai`'s colours, Terminal's shortcuts and a text size that is remembered.
final class RunTerminalView: LocalProcessTerminalView {
    static let sizeKey = "agentRun.terminalTextSize"
    var onEnd: () -> Void = {}
    /// When the user last typed or pasted.
    var lastInput = Date.distantPast
    /// Glass: the ground is clear, and `strips` stand under the text.
    var isGlass = false {
        didSet {
            guard isGlass != oldValue else { return }
            applyColors(notify: false) // a new ground also takes the colours of Claude Code's theme away
            strips.isHidden = !isGlass
        }
    }
    let strips = TerminalStrips()
    private let defaults: UserDefaults
    private let guardian = TerminalGuard()

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let size = defaults.object(forKey: Self.sizeKey) as? Double ?? 14
        super.init(frame: NSRect(x: 0, y: 0, width: 700, height: 560), font: Satai.font(size), options: .default)
        terminalDelegate = guardian
        // Colours a program fixes for a dark terminal can be read in light mode too, as Claude Code's first question has.
        minimumContrastRatio = 4.5
        spaceLines()
        applyColors(notify: false)
        strips.terminal = self
        strips.isHidden = true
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

    // Whatever draws the text again (output, scrolling, zoom, size, colours) draws the strips with it.
    override var needsDisplay: Bool { didSet { if needsDisplay, isGlass { strips.needsDisplay = true } } }
    override func setNeedsDisplay(_ rect: NSRect) {
        super.setNeedsDisplay(rect)
        if isGlass { strips.needsDisplay = true }
    }

    // MARK: Colours

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors(notify: true)
    }

    private func applyColors(notify: Bool) {
        let isDark = effectiveAppearance.isDark
        func hex(_ pair: Satai.Pair) -> UInt32 { isDark ? pair.dark : pair.light }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            nativeForegroundColor = NSColor(hex: hex(Satai.text))
            nativeBackgroundColor = NSColor(hex: hex(Satai.ground)).withAlphaComponent(isGlass ? 0 : 1)
            caretColor = NSColor(hex: hex(Satai.caret))
            selectedTextBackgroundColor = NSColor(hex: hex(Satai.selection))
        }
        installColors(Satai.ansi.map(hex).map {
            SwiftTerm.Color(red: UInt16($0 >> 16 & 0xFF) * 257, green: UInt16($0 >> 8 & 0xFF) * 257, blue: UInt16($0 & 0xFF) * 257)
        })
        // Those of Claude Code's theme. The view only installs 16, so these are set as a program would (OSC 4).
        // ponytail: a sequence the program is in the middle of right then is cut; it draws again on the next change.
        feed(text: Satai.theme.enumerated().map { "\u{1b}]4;\(Satai.first + $0.offset);#\(String(format: "%06x", hex($0.element.color)))\u{1b}\\" }.joined())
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
        font = Satai.font(size)
        spaceLines()
    }

    /// 1.6 of the text size, whatever the font's own height.
    private func spaceLines() {
        lineSpacing = 1.6 * font.pointSize / (font.ascender - font.descender + font.leading)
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

/// Stands behind a terminal in Glass: a strip of its ground under each stretch of text, like a subtitle's, and nothing between.
final class TerminalStrips: NSView {
    /// How far a strip goes past its text on both sides.
    static let margin: CGFloat = 10
    fileprivate(set) weak var terminal: RunTerminalView?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // ponytail: copies the whole screen for each drawing; ask only for the rows that changed if a fast program slows it.
    override func draw(_ dirtyRect: NSRect) {
        guard let terminal, let screen = terminal.terminalContentSnapshot(region: .viewport), let columns = screen.rows.first?.cells.count, columns > 0 else { return }
        let size = terminal.getOptimalFrameSize().size
        let cell = NSSize(width: size.width / CGFloat(columns), height: size.height / CGFloat(screen.rows.count))
        NSColor(hex: effectiveAppearance.isDark ? Satai.ground.dark : Satai.ground.light).withAlphaComponent(Satai.strip).setFill()
        for (i, row) in screen.rows.enumerated() {
            for text in Self.stretches(row.cells.map(\.text)) {
                NSRect(x: CGFloat(text.lowerBound) * cell.width, y: CGFloat(i) * cell.height,
                       width: CGFloat(text.count) * cell.width + 2 * Self.margin, height: cell.height).fill()
            }
        }
    }

    /// The columns of a row to put a strip under. A gap of 24 and more stays clear, as before a hint on the right; a shorter
    /// one is code's indent. Nor is there one under a rule: it is only a line.
    nonisolated static func stretches(_ cells: [String]) -> [Range<Int>] {
        // The second half of a wide character is empty too; it only counts at the end of a row, where the margin covers it.
        let written = cells.indices.filter { !["", " ", "\0", "\u{A0}"].contains(cells[$0]) }
        if written.allSatisfy({ cells[$0].unicodeScalars.allSatisfy { (0x2500...0x257F).contains($0.value) } }) { return [] }
        return written.reduce(into: []) { out, i in
            let end = out.last?.upperBound ?? 0
            if i - end < 24 { out = out.dropLast() + [(out.last?.lowerBound ?? 0)..<(i + 1)] } else { out.append(i..<(i + 1)) }
        }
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
    let isGlass: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ host: NSView, context: Context) {
        view.isGlass = isGlass
        guard view.superview !== host else { return }
        host.subviews.forEach { $0.removeFromSuperview() }
        view.frame = host.bounds
        view.strips.frame = host.bounds.insetBy(dx: -TerminalStrips.margin, dy: 0)
        for part in [view.strips, view] {
            part.autoresizingMask = [.width, .height]
            host.addSubview(part)
        }
    }
}
