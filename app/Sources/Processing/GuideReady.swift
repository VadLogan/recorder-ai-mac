import AppKit
import SwiftUI

func wordCount(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

/// Spec 017: one guide in the after-recording window. Saving (from Review) or already saved (opened from the menu or
/// the Recordings window). Edits to a mark's What to fix are kept here and written to `guide.json` as `fix`.
@Observable @MainActor
final class GuideJob {
    /// One mark as the window shows it, from the session while saving, from `guide.json` once ready.
    struct Item: Identifiable {
        enum Still { case capturing(Task<CGImage, Error>), file(URL) }
        let n: Int
        let kind: Guide.Mark.Kind
        let element: Guide.Mark.Element?
        /// Nil while the words are still being transcribed.
        let said: String?
        let typed: String?
        /// What the package says to fix (before this window's edits).
        let fix: String
        /// The mark's point as a fraction of the still.
        let pin: CGPoint?
        let still: Still
        var id: Int { n }

        /// "Mark 2 · Drawing · legend" (no time range).
        var heading: String {
            let type = switch kind { case .click: "Point"; case .drawing: "Drawing"; case .label: "Label" }
            return (["Mark \(n)", type] + [element?.label ?? element?.role].compactMap { $0 }).joined(separator: " · ")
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

    init(session: GuideSession) {
        self.session = session
        createdAt = session.start
    }

    init(item: GuideItem) {
        createdAt = item.package.manifest.createdAt
        url = item.url
        guide = item.package.guide
    }

    var id: String? { url?.lastPathComponent }
    var isReady: Bool { guide != nil && error == nil }

    var items: [Item] {
        if let guide, let url {
            let size = guide.target.size
            return guide.marks.map { m in
                let p = m.point.map { CGPoint(x: $0.x, y: $0.y) } ?? m.bounds.map { CGPoint(x: $0.x + $0.width / 2, y: $0.y + $0.height / 2) }
                return Item(n: m.n, kind: m.type, element: m.element, said: m.said, typed: m.typed, fix: m.desiredFix,
                            pin: p.map { CGPoint(x: $0.x / max(size.width, 1), y: $0.y / max(size.height, 1)) },
                            still: .file(url.appendingPathComponent(m.still)))
            }
        }
        return (session?.marks ?? []).enumerated().map { i, m in
            let size = m.target.rect.size
            let p = m.point ?? m.bounds.map { CGPoint(x: $0.midX, y: $0.midY) }
            return Item(n: i + 1, kind: m.kind, element: m.element, said: m.said, typed: m.typed, fix: m.fix,
                        pin: p.map { CGPoint(x: $0.x / max(size.width, 1), y: $0.y / max(size.height, 1)) },
                        still: .capturing(m.still))
        }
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
            guide = edits.isEmpty ? try GuidePackage.load(from: dir).guide : try Self.writeFixes(edits, to: dir)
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
    @State private var selected = 1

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
    }

    private var selection: GuideJob.Item? {
        let items = job.items
        return items.first { $0.n == selected } ?? items.first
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
                        Button { selected = item.n } label: { StillThumb(item: item) }
                            .buttonStyle(.plain)
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(GuideStyle.blue, lineWidth: 3).padding(-4)
                                .opacity(item.n == selection?.n ? 1 : 0))
                            .accessibilityLabel("Mark \(item.n) still")
                            .accessibilityAddTraits(item.n == selection?.n ? .isSelected : [])
                    }
                }
                .padding(6)
            }
            Text("Click a still to see what was said with it.").font(.system(size: 12)).foregroundStyle(Palette.tertiary)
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

/// A mark's still, 160 × 100, with its numbered pin.
private struct StillThumb: View {
    let item: GuideJob.Item
    @State private var image: NSImage?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Palette.control
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fit) }
            if let p = item.pin {
                Text("\(item.n)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 18, height: 18).background(GuideStyle.orange, in: Circle())
                    .position(x: p.x * 160, y: p.y * 100)
            }
        }
        .frame(width: 160, height: 100)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
        .task(id: item.n) {
            switch item.still {
            case .file(let url): image = NSImage(contentsOf: url)
            case .capturing(let task):
                if let cg = try? await task.value { image = NSImage(cgImage: cg, size: .zero) }
            }
        }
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
