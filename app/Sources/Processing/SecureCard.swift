import SwiftUI

/// Design 047: the Sensitive data card above the hand-off, from Make Secure to Secured.
struct SecureCard: View {
    let job: ProcessingJob
    let player: PlayerModel
    let queue: SecureQueue
    /// Where the items stand in the transcript, during a review.
    let texts: SecureReview.Texts?
    /// The video is smaller than the screen was.
    let isSmall: Bool
    /// 021: Claude works on the item, so its files stay as they are.
    var isInUse = false
    /// The page's visible height: a long list scrolls inside the card, so its buttons stay in view.
    let viewport: CGFloat
    @Binding var drawing: Bool

    private var run: SecureJob? { queue.job(job.folder.lastPathComponent) }

    var body: some View {
        Group {
            switch run?.state {
            case .waiting?, .checking?, .checkingTexts?, .blurring?: card(Palette.yellow) { SecureProgress(job: run!, isAudioOnly: job.isAudioOnly) }
            case .review?: card(Palette.yellow) { review(run!) }
            case .failed(let reason)?: card { failed(run!, reason) }
            case nil, .secured?, .cancelled?: card { idle }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sensitive data")
        // The results are announced; the progress between them isn't.
        .onChange(of: run?.state) { _, state in
            switch state {
            case .review?: announce(run!.items.isEmpty ? "Check finished. Nothing found" : "Check finished. \(run!.items.count) found, review needed")
            case .secured(let n)?: announce(n == 0 ? "Checked, nothing hidden" : "Secured, \(n) hidden")
            case .failed(let reason)?: announce(reason)
            default: break
            }
        }
    }

    private func announce(_ text: String) { AccessibilityNotification.Announcement(text).post() }

    private func card(_ border: Color = Palette.line, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(border))
    }

    private func text(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).lineSpacing(3).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var smallText: some View {
        if isSmall {
            Text("Small text may be missed: this recording was saved smaller than the screen.")
                .font(.system(size: 12)).foregroundStyle(Palette.yellow).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Before and after

    @ViewBuilder private var idle: some View {
        // The manifest, not the last run: it also knows what was hidden before the app was opened, or before this check.
        if let hidden = queue.redactions(job.folder)?.reduce(0, { $0 + $1.count }) {
            let checked = run?.state != .cancelled && run.map { $0.total > 0 } == true ? "\(run!.total) frames checked" : ""
            // Beside the longer title there is no room for the count.
            SecureHeader(title: hidden == 0 ? "Checked · nothing hidden" : "Secured · \(hidden) hidden", note: hidden == 0 ? "" : checked)
            // `found` is what the review listed; the manifest alone doesn't tell whether there was anything to leave (B-055).
            let left = run?.state == .secured(hidden: 0) && run!.found > 0
            text(hidden == 0 ? (checked.isEmpty ? "" : "\(checked). ")
                + (left ? "You left everything visible." : "Nothing is hidden in this \(job.isMeeting ? "meeting" : "recording").")
                : "Hidden for good in the \(job.isAudioOnly ? "sound" : "video, frames") and transcript.")
            Button("Check Again") { queue.secure(job.folder, options: .saved()) }.buttonStyle(DarkButton(fill: true)).disabled(isInUse)
        } else {
            SecureHeader(title: "Sensitive data", note: "Not checked")
            text("Check \(job.isAudioOnly ? "" : "every frame and ")the transcript for keys, passwords and personal data before you hand it over.")
            smallText
            Button("Make Secure") { queue.secure(job.folder, options: .saved()) }.buttonStyle(DarkButton(fill: true)).disabled(isInUse)
                .help(isInUse ? "Claude is working on it" : "")
        }
    }

    @ViewBuilder private func failed(_ run: SecureJob, _ reason: String) -> some View {
        SecureHeader(title: "Sensitive data", note: "Stopped", noteColor: Palette.redText)
        text(reason).textSelection(.enabled)
        Button("Try Again") { run.retry() }.buttonStyle(DarkButton(fill: true))
        Button("Cancel") { run.cancel() }.buttonStyle(DarkButton(fill: true))
    }

    // MARK: Review

    @State private var listHeight: CGFloat = 0
    /// The card without its list, at its tallest, and the page's margins.
    private static let around: CGFloat = 350

    @ViewBuilder private func review(_ run: SecureJob) -> some View {
        let n = run.selected, all = run.items.count + run.areas.count
        VStack(alignment: .leading, spacing: 4) {
            SecureHeader(title: "Sensitive data", note: all == 0 ? "Nothing found" : "\(n) of \(all) hidden")
            text((job.isAudioOnly ? "The transcript is checked." : "\(run.total) frames and the transcript checked.")
                + (all == 0 ? "" : job.isAudioOnly ? " Ticked items are removed for good, from the sound too." : " Ticked items are \(SecureReview.isBlur(run) ? "blurred" : "hidden") for good, in the video too."))
            smallText
        }
        if all > 0 {
            ScrollViewReader { proxy in
                ScrollView {
                    list(run).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                .frame(height: min(listHeight, max(120, viewport - Self.around)))
                .onChange(of: run.areas.map(\.id)) { old, new in
                    if new.count > old.count, let id = new.last { DispatchQueue.main.async { proxy.scrollTo(id, anchor: .bottom) } }
                }
            }
        }
        VStack(spacing: 6) {
            if !job.isAudioOnly {
                Button(drawing ? "Cancel Drawing" : "Draw Blur Area") {
                    drawing.toggle()
                    if drawing { player.pause() }
                }
                .buttonStyle(DarkButton(fill: true))
                .keyboardShortcut(drawing ? .cancelAction : nil)
                .help(drawing ? "Drag over the video, or press Esc" : "Hide a part of the picture that the check missed")
            }
            Button(n == 0 ? "Finish, Hide Nothing" : "\(SecureReview.isBlur(run) ? "Blur" : "Hide") \(n) and Finish") { finish(run) }
                .buttonStyle(CreamButton())
                // Not the default button: it can't be undone, so Return needs the focus on it.
                .onKeyPress(.return) { finish(run); return .handled }
            Button("Cancel") { drawing = false; run.cancel() }.buttonStyle(DarkButton(fill: true))
        }
        .padding(.top, 4)
    }

    private func finish(_ run: SecureJob) {
        drawing = false
        run.finish()
    }

    private func list(_ run: SecureJob) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(SecureReview.groups(run.items), id: \.title) { group in
                section(group.title) { ForEach(group.items) { row(run, $0) } }
            }
            if !run.areas.isEmpty {
                section("Drawn by you") {
                    ForEach(Array(run.areas.enumerated()), id: \.element.id) { n, area in
                        AreaRow(name: "Area \(n + 1)", area: area, duration: job.durationSec, seek: { player.seek(area.start) },
                                update: run.update, delete: { run.removeArea(area.id) })
                            .id(area.id)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section(_ title: String, @ViewBuilder _ rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.tertiary).accessibilityAddTraits(.isHeader)
            rows()
        }
    }

    private func row(_ run: SecureJob, _ item: SecureItem) -> some View {
        let label = SecureReview.label(item.type), meta = SecureReview.meta(item, said: texts?.said[item.id] ?? [], duration: job.durationSec)
        return HStack(alignment: .top, spacing: 10) {
            Toggle("Hide \(label), \(item.masked)", isOn: Binding(get: { item.isTicked }, set: { run.tick(item.id, $0) }))
                .toggleStyle(.checkbox).labelsHidden().tint(Palette.yellow)
            Button { if let t = item.times.first { player.seek(t) } } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.system(size: 13)).foregroundStyle(Palette.cream)
                    Text(meta).font(.system(size: 12)).foregroundStyle(item.isTicked ? Palette.tertiary : Palette.redText)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show it in the video")
            .accessibilityLabel("\(label), \(meta)")
            .accessibilityHint("Moves the player there")
        }
    }
}

/// A card's title with a note at its right.
private struct SecureHeader: View {
    let title: String
    let note: String
    var noteColor = Palette.tertiary

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Text(note).font(.system(size: 12)).monospacedDigit().foregroundStyle(noteColor)
        }
    }
}

/// Waiting, checking and blurring. Apart from the card, because it is drawn again for every frame.
private struct SecureProgress: View {
    let job: SecureJob
    let isAudioOnly: Bool

    var body: some View {
        let title = job.state == .blurring ? (SecureReview.isBlur(job) ? "Blurring for good" : "Hiding for good") : "Checking for sensitive data"
        if job.state == .waiting {
            SecureHeader(title: "Sensitive data", note: "")
            Text("Waiting for the other check to finish").font(.system(size: 13)).foregroundStyle(Palette.secondary)
        } else {
            let percent = "\(Int((SecureReview.fraction(job) * 100).rounded(.down)))%"
            SecureHeader(title: title, note: percent)
            Capsule().fill(Palette.line).frame(height: 6)
                .overlay(alignment: .leading) {
                    GeometryReader { geo in Capsule().fill(Palette.yellow).frame(width: geo.size.width * SecureReview.fraction(job)) }
                }
                .clipShape(Capsule())
                .accessibilityElement()
                .accessibilityLabel(title)
                .accessibilityValue(percent)
                .accessibilityAddTraits(.updatesFrequently)
            HStack {
                Text(SecureReview.line(job)).monospacedDigit()
                Spacer()
                if !isAudioOnly { Text(formatDuration(job.time)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.tertiary) }
            }
            .font(.system(size: 13))
            Text(SecureReview.found(job)).font(.system(size: 13)).monospacedDigit().foregroundStyle(Palette.yellow)
        }
        Button("Cancel") { job.cancel() }.buttonStyle(DarkButton(fill: true))
    }
}

/// An area the user drew: its times to edit, and Delete.
private struct AreaRow: View {
    let name: String
    let area: SecureArea
    let duration: Double
    let seek: () -> Void
    let update: (SecureArea) -> Void
    let delete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button(action: seek) {
                    Text(name).font(.system(size: 13)).foregroundStyle(Palette.cream)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show it in the video")
                .accessibilityHint("Moves the player there")
                Button("Delete", action: delete).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Palette.redText)
                    .accessibilityLabel("Delete \(name)")
            }
            HStack(spacing: 6) {
                TimeField(name: "\(name), start", value: SecureReview.clock(area.start),
                          parse: { SecureReview.edited(area, start: $0, end: nil, duration: duration) }, apply: update)
                Text("–").foregroundStyle(Palette.tertiary)
                TimeField(name: "\(name), end", value: SecureReview.clock(min(area.end, duration)),
                          parse: { SecureReview.edited(area, start: nil, end: $0, duration: duration) }, apply: update)
            }
        }
    }
}

/// A time to edit. A valid one counts while it is typed, so Finish never misses it; another is red, and gone when the field is left.
private struct TimeField: View {
    let name: String
    let value: String
    let parse: (String) -> SecureArea?
    let apply: (SecureArea) -> Void
    @State private var draft: String?
    @FocusState private var focused: Bool

    init(name: String, value: String, parse: @escaping (String) -> SecureArea?, apply: @escaping (SecureArea) -> Void) {
        (self.name, self.value, self.parse, self.apply) = (name, value, parse, apply)
    }

    var body: some View {
        TextField(name, text: Binding(get: { draft ?? value }, set: { text in
            guard text != draft ?? value else { return }
            draft = text
            if let area = parse(text) { apply(area) }
        }))
        .textFieldStyle(.plain).labelsHidden()
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(draft.map { parse($0) == nil } == true ? Palette.redText : Palette.cream)
        .padding(.horizontal, 8).frame(width: 78, height: 26)
        .background(Palette.field, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.controlBorder))
        .focused($focused)
        .onSubmit { draft = nil }
        .onChange(of: focused) { _, on in if !on { draft = nil } }
        .accessibilityLabel(name)
    }
}

/// The card's main button, in the look of the hand-off's Copy.
struct CreamButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.titleBar)
            .frame(maxWidth: .infinity).frame(height: 34)
            .background(Palette.cream, in: RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

/// Over the picture: dashed boxes where something will be hidden, and Draw Blur Area.
struct SecureOverlay: View {
    let job: SecureJob
    let player: PlayerModel
    /// The video's size in pixels.
    let video: CGSize
    let frames: [KeyFrame]
    @Binding var drawing: Bool
    @State private var drag: CGRect?

    static let yellow = Color(hex: 0xFFC83D)

    var body: some View {
        GeometryReader { geo in
            let space = PictureSpace(video: video, view: geo.size)
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(Array(SecureReview.boxes(job.items, job.areas, at: player.time).enumerated()), id: \.offset) { _, unit in box(space.view(unit)) }
                if let drag, let unit = space.unit(drag) { box(space.view(unit)) }
                if drawing {
                    DragArea { drag = $0 } done: { rect in
                        drag = nil
                        // A click isn't an area.
                        guard let unit = space.unit(rect), space.view(unit).width >= 4, space.view(unit).height >= 4 else { return }
                        job.add(SecureReview.area(unit, at: player.time, frames: frames))
                        drawing = false
                    }
                }
            }
        }
        .allowsHitTesting(drawing)
        .onChange(of: drawing) { drag = nil }
        .accessibilityHidden(true)
    }

    private func box(_ rect: CGRect) -> some View {
        Rectangle().strokeBorder(Self.yellow, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            .frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
    }
}

/// A crosshair, and the rectangle dragged under it, in this view's points from its top left. AppKit's own events: they come
/// for the whole drag, outside the view too, and a test can send them.
private struct DragArea: NSViewRepresentable {
    let changed: (CGRect) -> Void
    let done: (CGRect) -> Void

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) { (view.changed, view.done) = (changed, done) }

    final class DragView: NSView {
        var changed: (CGRect) -> Void = { _ in }, done: (CGRect) -> Void = { _ in }
        private var start: CGPoint?

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

        private func rect(_ event: NSEvent) -> CGRect? {
            let p = convert(event.locationInWindow, from: nil)
            return start.map { CGRect(x: $0.x, y: $0.y, width: p.x - $0.x, height: p.y - $0.y).standardized }
        }

        override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil) }
        override func mouseDragged(with event: NSEvent) { rect(event).map(changed) }
        override func mouseUp(with event: NSEvent) {
            rect(event).map(done)
            start = nil
        }
    }
}

/// A key frame's result: a green tick, or how many things were found in it.
struct FrameResult: View {
    let count: Int

    var body: some View {
        Group {
            if count == 0 {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy))
                    .frame(width: 16, height: 16).background(Color(hex: 0x3DDC74), in: Circle())
            } else {
                Text("\(count)").font(.system(size: 11, weight: .bold)).padding(.horizontal, 4)
                    .frame(minWidth: 16, minHeight: 16).background(SecureOverlay.yellow, in: Capsule())
            }
        }
        .foregroundStyle(Color(hex: 0x15171A))
        .padding(4)
    }
}
