import AppKit
import SwiftUI

func wordCount(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

/// Spec 017: one guide in the after-recording window. Saving (after Done) or already saved (opened from the menu or
/// the Recordings window). Edits to a mark's What to fix are kept here and written to `guide.json` as `fix`.
/// Spec 025: the selected still, and the full-screen view of it.
@Observable @MainActor
final class GuideJob {
    /// One mark as the window shows it, from the session while saving, from `guide.json` once ready.
    struct Item: Identifiable {
        let n: Int
        let kind: Guide.Mark.Kind
        let element: Guide.Mark.Element?
        /// Nil while the words are still being transcribed.
        let said: String?
        let typed: String?
        /// What the package says to fix (before this window's edits).
        let fix: String
        /// The mark as drawn on its still: exact point or strokes (025).
        let mark: StillMark
        let still: StillSource
        var id: Int { n }

        /// "Mark 2 · Drawing · legend" (no time range).
        var heading: String { (["Mark \(n)"] + [what]).joined(separator: " · ") }

        /// "Drawing · legend": the type and element.
        var what: String {
            let type = switch kind { case .click: "Point"; case .drawing: "Drawing"; case .label: "Label" }
            return ([type] + [element?.label ?? element?.role].compactMap { $0 }).joined(separator: " · ")
        }
    }

    let createdAt: Date
    private(set) var session: GuideSession?
    private(set) var step: GuideSession.Step?
    /// The guide package, once written.
    private(set) var url: URL?
    private(set) var guide: Guide?
    private(set) var error: String?
    /// What to fix as edited here, by mark number.
    private(set) var edits: [Int: String] = [:]
    /// Writing an edit to the ready package failed.
    private(set) var fixError: String?
    /// Strokes of the saved guide's drawings, by mark number, read once from `strokes/<n>.json`.
    private var strokes: [Int: [[CGPoint]]] = [:]
    /// The still selected in Ready, by mark number; the full-screen view shows and changes the same one.
    private(set) var selected = 1
    /// The full-screen still view is open (025).
    private(set) var fullScreen = false

    init(session: GuideSession) {
        self.session = session
        createdAt = session.start
    }

    init(item: GuideItem) {
        createdAt = item.package.manifest.createdAt
        url = item.url
        guide = item.package.guide
        strokes = Self.strokes(of: item.package.guide, in: item.url)
    }

    nonisolated static func strokes(of guide: Guide, in dir: URL) -> [Int: [[CGPoint]]] {
        var out: [Int: [[CGPoint]]] = [:]
        for m in guide.marks {
            guard let path = m.path, let data = try? Data(contentsOf: dir.appendingPathComponent(path)),
                  let s = try? JSONDecoder().decode([[Guide.Point]].self, from: data) else { continue }
            out[m.n] = s.map { $0.map { CGPoint(x: $0.x, y: $0.y) } }
        }
        return out
    }

    var id: String? { url?.lastPathComponent }
    var isReady: Bool { guide != nil && error == nil }

    var items: [Item] {
        if let guide, let url {
            let size = guide.target.size
            return guide.marks.map { m in
                let mark = StillMark(n: m.n, kind: m.type, point: m.point.map { CGPoint(x: $0.x, y: $0.y) }, strokes: strokes[m.n] ?? [],
                                     size: CGSize(width: size.width, height: size.height))
                return Item(n: m.n, kind: m.type, element: m.element, said: m.said, typed: m.typed, fix: m.desiredFix,
                            mark: mark, still: .file(url.appendingPathComponent(m.still)))
            }
        }
        return (session?.marks ?? []).enumerated().map { i, m in
            Item(n: i + 1, kind: m.kind, element: m.element, said: m.said, typed: m.typed, fix: m.fix,
                 mark: m.stillMark(i + 1), still: .capturing(m.still))
        }
    }

    // MARK: Selection and full screen (025)

    func select(_ n: Int) { selected = n }

    /// ⤢ on a still: that still, full screen.
    func openFullScreen(_ n: Int) {
        selected = n
        fullScreen = true
    }

    /// Esc or ✕. Ready keeps the still last shown selected.
    func closeFullScreen() { fullScreen = false }

    /// ›, →: the next still, wrapping at the end.
    func next() { step(1) }
    /// ‹, ←: the previous still, wrapping at the start.
    func previous() { step(-1) }

    private func step(_ by: Int) {
        let ns = items.map(\.n)
        guard !ns.isEmpty else { return }
        let i = ns.firstIndex(of: selected) ?? 0
        selected = ns[(i + by + ns.count) % ns.count]
    }

    func fix(of item: Item) -> String { edits[item.n] ?? item.fix }

    /// Words of every mark's fix: "2 marks · 28 words". Never durations (spec 017).
    var summary: String {
        let items = items
        let words = items.reduce(0) { $0 + wordCount(fix(of: $1)) }
        return "\(RecordingRow.date(createdAt)) · \(items.count) \(items.count == 1 ? "mark" : "marks") · \(words) \(words == 1 ? "word" : "words")"
    }

    /// What to fix edited. Before the package is ready it is kept and written once `run` has saved; after, it is
    /// written now: only the `fix` fields of `guide.json`, atomically (the one rewrite the contract allows).
    func setFix(_ text: String, of n: Int) {
        edits[n] = text
        guard isReady, let url else { return }
        do {
            guide = try Self.writeFixes([n: text], to: url)
            fixError = nil
        } catch {
            fixError = "Couldn't save: \(error.localizedDescription)"
        }
    }

    func run(root: URL) async {
        guard let session else { return }
        do {
            guard let dir = try await session.save(root: root, progress: { [weak self] in self?.step = $0 }) else {
                error = "The guide has no marks."
                return
            }
            url = dir
            let saved = edits.isEmpty ? try GuidePackage.load(from: dir).guide : try Self.writeFixes(edits, to: dir)
            strokes = Self.strokes(of: saved, in: dir)
            guide = saved
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Sets `fix` of the marks in `edits` (by number) in `<dir>/guide.json`; an empty fix is left out. Nothing else changes.
    nonisolated static func writeFixes(_ edits: [Int: String], to dir: URL) throws -> Guide {
        var guide = try JSONDecoder().decode(Guide.self, from: Data(contentsOf: dir.appendingPathComponent("guide.json")))
        for i in guide.marks.indices {
            guard let text = edits[guide.marks[i].n]?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            guide.marks[i].fix = text.isEmpty ? nil : text
        }
        try PackageWriter.writeJSON(guide, dir, "guide")
        return guide
    }

    // MARK: Steps

    /// Index of the running (or failed) step; 4 once ready.
    var current: Int { isReady ? 4 : step?.rawValue ?? 0 }

    var header: String { error != nil ? "Failed" : isReady ? "Ready" : "Step \(current + 1) of 4" }

    var rows: [StepsCard.Row] {
        let items = items
        let said = items.reduce(0) { $0 + wordCount($1.said ?? "") }
        let target = switch guide?.target.mode ?? session?.marks.last?.target.mode {
        case .window: "window only"
        case .area: "area only"
        default: "this screen"
        }
        return StepsCard.rows([
            ("Stills saved", "One per mark", "\(items.count) \(items.count == 1 ? "still" : "stills"), \(target)"),
            ("Transcribing voice", "On-device speech recognition", "\(said) \(said == 1 ? "word" : "words")"),
            ("Matching words to marks", "Each mark gets the words said with it", "\(items.count) \(items.count == 1 ? "mark" : "marks")"),
            ("Packaging for the agent", "Stills, marks and words", "Available to the recorder MCP server"),
        ], at: current, error: error)
    }
}

/// Design 10: 013's window for a guide. Stills in place of the video, What to fix for the selected one, the steps and
/// two prompts to paste in Claude Code. Nothing is sent to Claude from here.
struct GuideReadyView: View {
    let job: GuideJob
    let library: Library
    let showGuides: (String) -> Void

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 28) {
                left.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 16) {
                    StepsCard(rows: job.rows, header: job.header, failed: job.error != nil)
                    GuideHandOff(job: job, mark: selection?.n, prefix: prefix)
                }
                .frame(width: 340)
            }
            .padding(28)
        }
        .background(Palette.window)
        .foregroundStyle(Palette.cream)
        .environment(\.colorScheme, .dark)
        .onChange(of: job.fullScreen, initial: true) { _, open in
            if open { FullStillWindow.show(job, over: NSApp.windows.first { $0 is AfterRecordingWindow && $0.isVisible }) }
            else { FullStillWindow.hide() }
        }
        .onDisappear { job.closeFullScreen(); FullStillWindow.hide() }
    }

    private var selection: GuideJob.Item? {
        let items = job.items
        return items.first { $0.n == job.selected } ?? items.first
    }

    /// `last` for the newest guide; an older one, opened from the menu, is named by its id.
    private var prefix: String {
        guard let id = job.id, let newest = library.guides.first?.id, newest != id else { return "last" }
        return id
    }

    private var left: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Guide finished").font(.system(size: 22, weight: .bold))
                Spacer()
                Text(job.summary).font(.system(size: 13)).foregroundStyle(Palette.secondary)
            }
            Text("STILLS").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.tertiary)
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(job.items) { item in
                        Button { job.select(item.n) } label: { StillThumb(item: item) }
                            .buttonStyle(.plain)
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(GuideStyle.blue, lineWidth: 3).padding(-4)
                                .opacity(item.n == selection?.n ? 1 : 0))
                            .accessibilityLabel("Mark \(item.n) still")
                            .accessibilityAddTraits(item.n == selection?.n ? .isSelected : [])
                            .overlay(alignment: .bottomTrailing) {
                                Button { job.openFullScreen(item.n) } label: {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                                        .frame(width: 26, height: 26)
                                        .background(GuideStyle.ink.opacity(0.78), in: RoundedRectangle(cornerRadius: 6))
                                }
                                .buttonStyle(.plain)
                                .padding(6)
                                .accessibilityLabel("Open mark \(item.n) still full screen")
                                .help("Open full screen")
                            }
                    }
                }
                .padding(6)
            }
            Text("Click a still to see what was said with it; ⤢ opens it full screen.").font(.system(size: 12)).foregroundStyle(Palette.tertiary)
            if let item = selection { fixEditor(item).id(item.n) }
            HStack(spacing: 10) {
                Button("Show in Finder") { if let url = job.url { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                    .disabled(job.url == nil)
                Button("All guides") { if let id = job.id { showGuides(id) } }
                    .disabled(!job.isReady)
            }
            .buttonStyle(DarkButton())
        }
    }

    /// The selected mark's heading, its What to fix (saved as `fix`) and the words said with it.
    private func fixEditor(_ item: GuideJob.Item) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("WHAT TO FIX").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.tertiary)
            Text(item.heading).font(.system(size: 14, weight: .bold)).foregroundStyle(GuideStyle.orange)
            Text("Desired fix · edit to correct or add detail").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.secondary)
            TextField("What should change?", text: Binding(get: { job.fix(of: item) }, set: { job.setFix($0, of: item.n) }), axis: .vertical)
                .lineLimit(2...8)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .padding(10)
                .background(Palette.well, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.controlBorder))
                .accessibilityLabel("What to fix, mark \(item.n)")
            if let error = job.fixError { Text(error).font(.system(size: 12)).foregroundStyle(Palette.redText) }
            Group {
                if let said = item.said {
                    if !said.isEmpty { Text("Said: “\(said)”") }
                    else if let typed = item.typed, !typed.isEmpty { Text("Typed: “\(typed)”") }
                    else { Text("Nothing was said with this mark.") }
                } else {
                    Text("Transcribing what was said…")
                }
            }
            .font(.system(size: 12)).foregroundStyle(Palette.tertiary).textSelection(.enabled)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
    }
}

/// A mark's still, 160 × 100, with its mark drawn as made (025).
private struct StillThumb: View {
    let item: GuideJob.Item

    var body: some View {
        MarkedStill(still: item.still, mark: item.mark, background: Palette.control)
            .frame(width: 160, height: 100)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
    }
}

/// Design 10: "Paste in Claude Code", the selected still's prompt and all marks', each with Copy once ready.
private struct GuideHandOff: View {
    let job: GuideJob
    let mark: Int?
    let prefix: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste in Claude Code").font(.system(size: 15, weight: .semibold))
            Text(job.isReady ? "The app doesn't send anything to Claude. Paste one of these in Claude Code."
                 : job.error != nil ? "Saving failed, so there is nothing to hand over."
                 : "Available when the guide is ready.")
                .font(.system(size: 13)).lineSpacing(3).foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let mark {
                PromptRow(title: "Only the selected still · mark \(mark)", prompt: "/recorder:guide \(prefix) \(mark)", enabled: job.isReady)
            }
            PromptRow(title: "All marks", prompt: "/recorder:guide \(prefix)", enabled: job.isReady)
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(job.isReady ? Palette.green : Palette.line))
    }
}

private struct PromptRow: View {
    let title: String
    let prompt: String
    let enabled: Bool
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 11)).foregroundStyle(Palette.tertiary)
                Text(prompt).font(.system(size: 14, design: .monospaced))
                    .foregroundStyle(enabled ? Palette.cream : Palette.tertiary)
                    .textSelection(.enabled)
            }
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(prompt, forType: .string)
                copied = true
                Task { try? await Task.sleep(for: .seconds(2)); copied = false }
            } label: {
                Text(copied ? "Copied" : "Copy").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.titleBar)
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(Palette.cream, in: RoundedRectangle(cornerRadius: 6))
                    .opacity(enabled ? 1 : 0.35)
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .accessibilityLabel(copied ? "Copied" : "Copy \(prompt)")
        }
        .padding(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 8))
        .background(Palette.well, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
    }
}

/// Design FlowFullStill (025): one still over the whole display of the Ready window. ← → and the strip switch stills
/// (wrapping), Esc or ✕ closes; Ready's selection follows.
final class FullStillWindow: NSWindow {
    private static var shown: FullStillWindow?
    private let job: GuideJob

    static func show(_ job: GuideJob, over window: NSWindow?) {
        guard shown?.job !== job else { shown?.makeKeyAndOrderFront(nil); return }
        hide()
        guard let screen = window?.screen ?? NSScreen.main else { return }
        let w = FullStillWindow(job: job, frame: screen.frame)
        shown = w
        w.makeKeyAndOrderFront(nil)
    }

    static func hide() {
        shown?.orderOut(nil)
        shown = nil
    }

    private init(job: GuideJob, frame: CGRect) {
        self.job = job
        super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .modalPanel
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        backgroundColor = NSColor(red: 0x0E / 255, green: 0x10 / 255, blue: 0x14 / 255, alpha: 1)
        contentView = NSHostingView(rootView: FullStillView(job: job))
        setAccessibilityLabel("Mark still, full screen")
    }

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: job.closeFullScreen()
        case 123: job.previous()
        case 124: job.next()
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { job.closeFullScreen() }
}

struct FullStillView: View {
    let job: GuideJob

    var body: some View {
        let items = job.items
        let item = items.first { $0.n == job.selected } ?? items.first
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if let item {
                    Text("Mark \(item.n) of \(items.count)").fontWeight(.bold)
                    Text(item.what).foregroundStyle(Color(white: 0.8))
                }
                Spacer()
                Text("← → switch stills · Esc closes").font(.system(size: 11)).foregroundStyle(Color(white: 0.56))
                Button { job.closeFullScreen() } label: {
                    Text("✕").font(.system(size: 14)).frame(width: 32, height: 32)
                        .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close full screen")
                .help("Close (Esc)")
            }
            .font(.system(size: 13))
            .padding(.horizontal, 16).frame(height: 52)
            HStack(spacing: 14) {
                arrow("‹", "Previous still", job.previous)
                if let item {
                    MarkedStill(still: item.still, mark: item.mark, background: Color(white: 0.06))
                        .id(item.n)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                arrow("›", "Next still", job.next)
            }
            .padding(.horizontal, 14)
            if let item {
                let fix = job.fix(of: item)
                (Text("Fix: ").foregroundStyle(Color(white: 0.8)) + Text(fix.isEmpty ? "—" : fix).foregroundStyle(.white))
                    .font(.system(size: 13)).lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 68).padding(.top, 8)
            }
            HStack(spacing: 14) {
                ForEach(items) { i in
                    let on = i.n == item?.n
                    Button { job.select(i.n) } label: {
                        VStack(spacing: 4) {
                            MarkedStill(still: i.still, mark: i.mark)
                                .frame(width: 120, height: 75)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(GuideStyle.blue, lineWidth: 3).padding(-4).opacity(on ? 1 : 0))
                            Text("Mark \(i.n)").font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(on ? .white : Color(white: 0.56))
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Mark \(i.n) still")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.top, 12).padding(.bottom, 14)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Stills")
        }
        .foregroundStyle(.white)
        .background(Color(red: 0x0E / 255, green: 0x10 / 255, blue: 0x14 / 255))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(item.map { "Mark \($0.n) still, full screen" } ?? "Still, full screen")
    }

    private func arrow(_ glyph: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(glyph).font(.system(size: 20)).frame(width: 40, height: 40).background(Color(white: 0.16), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
