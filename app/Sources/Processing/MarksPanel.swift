import AppKit
import SwiftUI

/// Spec 034: a ready recording's marks in the after-recording window: the selected mark, its What to fix (written to
/// `marks.json` as `fix`), done by hand (`progress.json`, `by: "user"`) and the full-screen still view (025).
@Observable @MainActor
final class MarksModel {
    /// One mark as the window shows it.
    struct Item: Identifiable {
        let n: Int
        let t: Double
        let kind: RecordingMark.Kind
        let element: RecordingMark.Element?
        let said: String
        let typed: String?
        let fix: String
        /// The mark as drawn on its still: exact point or stroke.
        let mark: StillMark
        let still: StillSource
        var id: Int { n }

        /// "Click on Storage" / "Drawing".
        var what: String {
            let name = element?.label ?? element?.role
            return (kind == .click ? "Click" : "Drawing") + (name.map { " on \($0)" } ?? "")
        }

        /// "Mark 1 · Click on Storage · 0:12".
        var heading: String { "Mark \(n) · \(what) · \(formatDuration(t))" }
    }

    let dir: URL
    private(set) var marks: [RecordingMark]
    private(set) var progress: MarkProgress
    /// The selected mark's number; the full-screen view shows and changes the same one.
    private(set) var selected: Int
    private(set) var fullScreen = false
    /// Writing a fix or a tick failed.
    private(set) var error: String?
    /// What to fix as typed here, so clearing the field doesn't put the fallback back while typing.
    private(set) var edits: [Int: String] = [:]
    private let size: CGSize
    private let strokes: [Int: [[CGPoint]]]

    /// Nil when the recording has no marks. `size` is the capture area in points, which mark coordinates count in.
    init?(dir: URL, size: CGSize) {
        guard let marks = try? RecordingMark.load(from: dir), let first = marks.first else { return nil }
        self.dir = dir
        self.marks = marks
        self.size = size
        progress = (try? MarkProgress.load(from: dir)) ?? .init(marks: [:])
        selected = first.n
        strokes = Self.strokes(of: marks, in: dir)
    }

    nonisolated static func strokes(of marks: [RecordingMark], in dir: URL) -> [Int: [[CGPoint]]] {
        var out: [Int: [[CGPoint]]] = [:]
        for m in marks {
            guard let path = m.path, let data = try? Data(contentsOf: dir.appendingPathComponent(path)),
                  let s = try? JSONDecoder().decode([[RecordingMark.Point]].self, from: data) else { continue }
            out[m.n] = s.map { $0.map { CGPoint(x: $0.x, y: $0.y) } }
        }
        return out
    }

    var items: [Item] {
        marks.map { m in
            Item(n: m.n, t: m.t, kind: m.type, element: m.element, said: m.said, typed: m.typed, fix: m.fix,
                 mark: StillMark(n: m.n, kind: m.type, point: m.point.map { CGPoint(x: $0.x, y: $0.y) },
                                 strokes: strokes[m.n] ?? [], size: size),
                 still: .file(dir.appendingPathComponent(m.still)))
        }
    }

    var selectedItem: Item? { items.first { $0.n == selected } ?? items.first }

    // MARK: Selection and full screen (025)

    func select(_ n: Int) { selected = n }

    /// ⤢ on a still: that still, full screen.
    func openFullScreen(_ n: Int) {
        selected = n
        fullScreen = true
    }

    /// Esc or ✕. The window keeps the still last shown selected.
    func closeFullScreen() { fullScreen = false }

    /// ›, →: the next still, wrapping at the end.
    func next() { step(1) }
    /// ‹, ←: the previous still, wrapping at the start.
    func previous() { step(-1) }

    private func step(_ by: Int) {
        let ns = marks.map(\.n)
        guard !ns.isEmpty else { return }
        let i = ns.firstIndex(of: selected) ?? 0
        selected = ns[(i + by + ns.count) % ns.count]
    }

    // MARK: Fix and done

    /// What to fix edited: written now, only this mark's `fix` in `marks.json`, atomically.
    func setFix(_ text: String, of n: Int) {
        edits[n] = text
        do {
            marks = try Self.writeFix(text, of: n, in: dir)
            error = nil
        } catch {
            self.error = "Couldn't save: \(error.localizedDescription)"
        }
    }

    /// Sets `fix` of mark `n` in `<dir>/marks.json`, read fresh; nothing else changes. A cleared one falls back to what was
    /// typed (older packages), else said, which may be "" (042: a mark without words).
    nonisolated static func writeFix(_ text: String, of n: Int, in dir: URL) throws -> [RecordingMark] {
        try SecureFolder.assertUnlocked(dir)
        var marks = try RecordingMark.load(from: dir)
        guard let i = marks.firstIndex(where: { $0.n == n }) else { return marks }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        marks[i].fix = trimmed.isEmpty ? (marks[i].typed ?? marks[i].said) : text
        try PackageWriter.writeJSON(marks, dir, "marks")
        return marks
    }

    func fix(of item: Item) -> String { edits[item.n] ?? item.fix }

    func isDone(_ n: Int) -> Bool { progress.isDone(n) }

    /// To do ⇄ Done by hand.
    func toggleDone(_ n: Int) {
        do {
            progress = try MarkProgress.set([n], done: !progress.isDone(n), in: dir)
            error = nil
        } catch {
            self.error = "Couldn't save: \(error.localizedDescription)"
        }
    }

    /// Claude ticks marks through the MCP server; the window reads `progress.json` again every second.
    func reloadProgress() {
        if let p = try? MarkProgress.load(from: dir), p != progress { progress = p }
    }
}

// MARK: Views

/// Design 034/4: the Marks strip under the key frames, and the selected mark's What to fix and done toggle.
struct MarksSection: View {
    let model: MarksModel
    let player: PlayerModel
    /// 047: being secured, so neither What to fix nor done can change.
    var isLocked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("MARKS").font(.system(size: 11, weight: .bold)).tracking(0.5).foregroundStyle(Palette.tertiary)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(model.items) { item in thumb(item) }
                }
                .padding(6)
            }
            if let item = model.selectedItem { editor(item).id(item.n) }
        }
        .task {
            // Progress shown here updates within 2 s of progress.json changing.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                model.reloadProgress()
            }
        }
        .onChange(of: model.fullScreen, initial: true) { _, open in
            if open { FullStillWindow.show(model, over: NSApp.windows.first { $0 is MainWindow && $0.isVisible }) }
            else { FullStillWindow.hide() }
        }
        .onDisappear { model.closeFullScreen(); FullStillWindow.hide() }
    }

    private func thumb(_ item: MarksModel.Item) -> some View {
        let on = item.n == model.selectedItem?.n
        let done = model.isDone(item.n)
        return Button {
            model.select(item.n)
            player.seek(item.t)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                MarkedStill(still: item.still, mark: item.mark, background: Palette.control)
                    .frame(width: 150, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MarkStyle.blue, lineWidth: 3).padding(-4).opacity(on ? 1 : 0))
                HStack(spacing: 6) {
                    Text("Mark \(item.n)").fontWeight(.bold)
                    Text(model.progress.status(of: item.n)).foregroundStyle(done ? Palette.green : Palette.tertiary)
                }
                .font(.system(size: 11))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            Button { model.openFullScreen(item.n) } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(MarkStyle.ink.opacity(0.78), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .padding(5)
            .accessibilityLabel("Open mark \(item.n) still full screen")
            .help("Open full screen")
        }
        .accessibilityLabel("Mark \(item.n), \(item.what), \(model.progress.status(of: item.n))")
        .accessibilityHint("Selects it and plays the recording from there")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func editor(_ item: MarksModel.Item) -> some View {
        let done = model.isDone(item.n)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(item.heading).font(.system(size: 13, weight: .bold)).foregroundStyle(MarkStyle.accent)
                Spacer()
                Button { model.toggleDone(item.n) } label: {
                    Text(done ? "Done ✓" : "Mark as done").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(done ? Palette.green : Palette.cream)
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(done ? Color(dark: 0x183D27, light: 0xDDF0E3) : Palette.card, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isLocked).opacity(isLocked ? 0.4 : 1)
                .accessibilityLabel(done ? "Mark \(item.n) done. Mark as to do" : "Mark \(item.n) as done")
            }
            Text("What to fix").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.secondary)
            TextField("What should change here?", text: Binding(get: { model.fix(of: item) }, set: { model.setFix($0, of: item.n) }), axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(8)
                .background(Palette.well, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
                .disabled(isLocked).opacity(isLocked ? 0.6 : 1)
                .accessibilityLabel("What to fix, mark \(item.n)")
            if let error = model.error { Text(error).font(.system(size: 12)).foregroundStyle(Palette.redText) }
            Group {
                if !item.said.isEmpty { Text("Said: “\(item.said)”") }
                else if let typed = item.typed, !typed.isEmpty { Text("Typed: “\(typed)”") }
            }
            .font(.system(size: 12)).foregroundStyle(Palette.tertiary).textSelection(.enabled)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
    }
}

/// A prompt to paste in Claude Code, with Copy once ready.
struct PromptRow: View {
    /// What Copy copies.
    let prompt: String
    /// The item's id in it, shown shortened so that the command and the mark numbers both fit.
    let id: String
    let enabled: Bool
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            // Not selectable: a copied selection would hold the short id.
            Text(prompt.replacingOccurrences(of: id, with: "…\(id.suffix(3))"))
                .font(.system(size: 12.5, design: .monospaced)).lineLimit(1)
                .foregroundStyle(enabled ? Palette.cream : Palette.tertiary)
                .help(prompt)
            Spacer(minLength: 0)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(prompt, forType: .string)
                copied = true
                Task { try? await Task.sleep(for: .seconds(2)); copied = false }
            } label: {
                Text(copied ? "Copied" : "Copy").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.cream)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(Palette.control, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.controlBorder))
                    .opacity(enabled ? 1 : 0.45)
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .accessibilityLabel(copied ? "Copied" : "Copy \(prompt)")
        }
        .padding(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 5))
        .background(Palette.well, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
    }
}

/// Design FlowFullStill (025): one still over the whole display of the after-recording window. ← → and the strip
/// switch marks (wrapping), Esc or ✕ closes; the window's selection follows.
final class FullStillWindow: NSWindow {
    private static var shown: FullStillWindow?
    private let model: MarksModel

    static func show(_ model: MarksModel, over window: NSWindow?) {
        guard shown?.model !== model else { shown?.makeKeyAndOrderFront(nil); return }
        hide()
        guard let screen = window?.screen ?? NSScreen.main else { return }
        let w = FullStillWindow(model: model, frame: screen.frame)
        shown = w
        w.makeKeyAndOrderFront(nil)
    }

    static func hide() {
        shown?.orderOut(nil)
        shown = nil
    }

    private init(model: MarksModel, frame: CGRect) {
        self.model = model
        super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .modalPanel
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        backgroundColor = NSColor(red: 0x0E / 255, green: 0x10 / 255, blue: 0x14 / 255, alpha: 1)
        appearance = NSAppearance(named: .darkAqua)
        contentView = NSHostingView(rootView: FullStillView(model: model))
        setAccessibilityLabel("Mark still, full screen")
    }

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: model.closeFullScreen()
        case 123: model.previous()
        case 124: model.next()
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { model.closeFullScreen() }
}

struct FullStillView: View {
    let model: MarksModel

    var body: some View {
        let items = model.items
        let item = model.selectedItem
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if let item {
                    Text("Mark \(item.n) of \(items.count)").fontWeight(.bold)
                    Text(item.what).foregroundStyle(Color(white: 0.8))
                }
                Spacer()
                Text("← → switch marks · Esc closes").font(.system(size: 11)).foregroundStyle(Color(white: 0.56))
                Button { model.closeFullScreen() } label: {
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
                arrow("‹", "Previous mark", model.previous)
                if let item {
                    MarkedStill(still: item.still, mark: item.mark, background: Color(white: 0.06))
                        .id(item.n)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                arrow("›", "Next mark", model.next)
            }
            .padding(.horizontal, 14)
            if let item {
                (Text("Fix: ").foregroundStyle(Color(white: 0.8)) + Text(model.fix(of: item).isEmpty ? "—" : model.fix(of: item)).foregroundStyle(.white))
                    .font(.system(size: 13)).lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 68).padding(.top, 8)
            }
            HStack(spacing: 14) {
                ForEach(items) { i in
                    let on = i.n == item?.n
                    Button { model.select(i.n) } label: {
                        VStack(spacing: 4) {
                            MarkedStill(still: i.still, mark: i.mark)
                                .frame(width: 120, height: 75)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MarkStyle.blue, lineWidth: 3).padding(-4).opacity(on ? 1 : 0))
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
            .accessibilityLabel("Marks")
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
