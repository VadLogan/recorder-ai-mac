import SwiftUI

/// Design 015 colours; 025 adds the no-note grey and the input's greens.
enum GuideStyle {
    static let blue = Color(red: 0x24 / 255, green: 0x57 / 255, blue: 0xD6 / 255)
    static let orange = Color(red: 0xE8 / 255, green: 0x6A / 255, blue: 0x2C / 255)
    static let grey = Color(red: 0x6B / 255, green: 0x72 / 255, blue: 0x80 / 255)
    static let ink = Color(red: 0x16 / 255, green: 0x18 / 255, blue: 0x1D / 255)
    static let green = Color(red: 0x1E / 255, green: 0x7F / 255, blue: 0x45 / 255)
    static let lightGreen = Color(red: 0x3D / 255, green: 0xDC / 255, blue: 0x74 / 255)
    static let red = Color(red: 0xB4 / 255, green: 0x23 / 255, blue: 0x18 / 255)
}

/// Design 03–07: the target outlined in blue, a layer over it that catches clicks and strokes (nothing reaches the app
/// underneath while a tool is picked; with none, B-025, everything does), numbered pins, drawn strokes and the latest
/// mark's input (025). All of it is in the picker panel, left out of every still. Nothing follows the pointer.
struct GuideMarksLayer: View {
    @Bindable var model: PickerModel
    let guide: GuideSession
    /// Display-local.
    let target: CGRect
    /// The finished mark whose card shows when hovered or focused; a clicked one is `model.card`.
    @State private var hovered: UUID?
    @FocusState private var focused: UUID?
    @State private var overCard = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Not clear (B-024): the panel is non-opaque, and macOS sends a click on a fully transparent pixel to the
            // window below, so the dim's hole over the target let every click through to the app. 1% black is invisible.
            // No tool (B-025): clear and not hit-tested, so clicks reach the app again.
            Color.black.opacity(model.tool == nil ? 0 : 0.01)
                .contentShape(Rectangle())
                .frame(width: target.width, height: target.height)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("picker"))
                    .onChanged { v in if model.tool == .draw { model.stroke.append(v.location) } }
                    .onEnded { v in if model.tool == .draw { model.finishStroke() } else { model.place(at: v.location) } })
                .pointerStyle(model.tool == .draw ? .rectSelection : .default)
                .accessibilityLabel(model.tool.map { "Target. \($0.rawValue) tool: click\($0 == .draw ? " and drag" : "") to place a mark" }
                                    ?? "Target. No tool selected: clicks go to the app")
                .offset(x: target.minX, y: target.minY)
                .allowsHitTesting(model.tool != nil)
            Rectangle().strokeBorder(GuideStyle.blue, lineWidth: 3)
                .frame(width: target.width + 6, height: target.height + 6)
                .offset(x: target.minX - 3, y: target.minY - 3)
                .allowsHitTesting(false)
            Text(targetTitle)
                .font(.caption.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(GuideStyle.blue, in: UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6))
                .fixedSize()
                .offset(x: target.minX - 3, y: max(0, target.minY - 25))
                .allowsHitTesting(false)

            ForEach(shown) { mark in
                strokePath(mark.strokes.map { $0.map { offset($0, mark) } })
            }
            strokePath([model.stroke])
            ForEach(shown) { mark in
                if let n = guide.number(of: mark.id) { pin(mark, n) }
            }
            if let id = guide.input, let n = guide.number(of: id), let mark = shown.first(where: { $0.id == id }) {
                let f = Self.inputFrame(around: area(of: mark), size: MarkInput.size, in: target)
                MarkInput(n: n, listening: guide.listening == id, voice: guide.voice,
                          text: Binding(get: { mark.typed ?? "" }, set: { guide.type($0, of: id) }),
                          finish: model.finishMark, stopListening: model.stopListening, speak: { model.speak(id) })
                    .id(id)
                    .offset(x: f.minX, y: f.minY)
            }
            if let id = card, let n = guide.number(of: id), let mark = shown.first(where: { $0.id == id }) {
                Group {
                    if guide.noNote(mark), mark.kind == .drawing, focused != id {
                        // B-031: a Draw pin takes its description when clicked.
                        Text(Self.pinHelp(mark, n, noNote: true))
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(GuideStyle.ink)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.white, in: RoundedRectangle(cornerRadius: 8))
                            .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
                            .environment(\.colorScheme, .light)
                            .fixedSize()
                            .allowsHitTesting(false)
                    } else if guide.noNote(mark) {
                        NoNoteCard(n: n, addNote: { close(); model.edit(id) }, delete: { close(); model.delete(id) })
                    } else {
                        MarkCard(mark: mark, n: n, edit: { close(); model.edit(id) }, delete: { close(); model.delete(id) })
                    }
                }
                .onHover { overCard = $0; if !$0 { hovered = nil } }
                .offset(x: mark.displayPoint.x + 16, y: mark.displayPoint.y - 12)
            }
        }
        .onChange(of: guide.marks.count) { close() }
    }

    /// Marks made on the current target (B-028); numbers stay global to the guide.
    private var shown: [GuideSession.Mark] { guide.marks(on: model.target) }

    /// The card shown: a clicked pin's, else a hovered or focused one's. Never for the mark with its input open.
    private var card: UUID? {
        let id = model.card ?? hovered ?? focused
        return id == guide.input ? nil : id
    }

    private func close() {
        model.card = nil
        hovered = nil
        focused = nil
        overCard = false
    }

    private var targetTitle: String {
        switch model.mode {
        case .window: "Window · \(model.app?.localizedName ?? "")"
        case .area: "Area · \(Int(target.width)) × \(Int(target.height))"
        case .screen: "Screen"
        }
    }

    private func offset(_ p: CGPoint, _ mark: GuideSession.Mark) -> CGPoint {
        CGPoint(x: p.x + mark.target.rect.minX, y: p.y + mark.target.rect.minY)
    }

    /// What the input must not cover, display-local: the pin, and a drawing's stroke.
    private func area(of mark: GuideSession.Mark) -> CGRect {
        let p = mark.displayPoint
        let pin = CGRect(x: p.x - 14, y: p.y - 14, width: 28, height: 28)
        guard let b = mark.bounds else { return pin }
        return pin.union(b.offsetBy(dx: mark.target.rect.minX, dy: mark.target.rect.minY).insetBy(dx: -3, dy: -3))
    }

    /// The input's frame: right of the mark, else left, else below, else above; inside the target where it fits.
    nonisolated static func inputFrame(around mark: CGRect, size: CGSize, in target: CGRect, gap: CGFloat = 8) -> CGRect {
        let y = min(max(mark.midY - size.height / 2, target.minY + 4), target.maxY - 4 - size.height)
        let x = min(max(mark.midX - size.width / 2, target.minX + 4), target.maxX - 4 - size.width)
        let candidates = [
            CGRect(x: mark.maxX + gap, y: y, width: size.width, height: size.height),
            CGRect(x: mark.minX - gap - size.width, y: y, width: size.width, height: size.height),
            CGRect(x: x, y: mark.maxY + gap, width: size.width, height: size.height),
            CGRect(x: x, y: mark.minY - gap - size.height, width: size.width, height: size.height),
        ]
        return candidates.first { target.contains($0) } ?? candidates.first { !$0.intersects(mark) && $0.minX >= target.minX - size.width }
            ?? candidates[0]
    }

    private func strokePath(_ strokes: [[CGPoint]]) -> some View {
        Path { path in
            for stroke in strokes where !stroke.isEmpty { path.addLines(stroke) }
        }
        .stroke(GuideStyle.orange, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        .allowsHitTesting(false)
    }

    /// The pin's help: its number and tool (B-030); a Draw pin with no description asks for a click (B-031).
    nonisolated static func pinHelp(_ mark: GuideSession.Mark, _ n: Int, noNote: Bool) -> String {
        mark.kind == .drawing ? (noNote ? "Click on me to add description" : "Mark \(n) · Draw") : "Mark \(n) · Point"
    }

    /// Numbered pin: a circle for Point, a rounded square for Draw (B-030). Orange, or white with a grey dashed border when
    /// the mark has no note (025). A finished pin opens its card, hovered, focused or clicked (016); a Draw pin's click
    /// opens its input (B-031).
    private func pin(_ mark: GuideSession.Mark, _ n: Int) -> some View {
        let finished = guide.input != mark.id
        let noNote = guide.noNote(mark)
        let shape = mark.kind == .drawing ? AnyShape(RoundedRectangle(cornerRadius: 6)) : AnyShape(Circle())
        let halo = mark.kind == .drawing ? AnyShape(RoundedRectangle(cornerRadius: 9)) : AnyShape(Circle())
        return Text("\(n)")
            .font(.caption.weight(.bold)).foregroundStyle(noNote ? Color(white: 0.29) : .white)
            .frame(width: 24, height: 24)
            .background(noNote ? Color.white : GuideStyle.orange, in: shape)
            .overlay {
                if noNote {
                    shape.stroke(GuideStyle.grey, style: StrokeStyle(lineWidth: 2, dash: [3, 2])).padding(1)
                } else {
                    shape.stroke(.white, lineWidth: 2).padding(1)
                }
            }
            .background(halo.fill((noNote ? GuideStyle.grey : GuideStyle.orange).opacity(0.3)).padding(-4))
            .contentShape(shape)
            .onHover { inside in
                if inside { hovered = mark.id } else {
                    // Time to reach the card, which starts at the pin.
                    Task {
                        try? await Task.sleep(for: .milliseconds(250))
                        if !overCard, hovered == mark.id { hovered = nil }
                    }
                }
            }
            .onTapGesture { model.tapPin(mark.id) }
            .focusable(finished)
            .focused($focused, equals: mark.id)
            .focusEffectDisabled()
            .allowsHitTesting(finished)
            .help(Self.pinHelp(mark, n, noNote: noNote))
            .offset(x: mark.displayPoint.x - 12, y: mark.displayPoint.y - 12)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(noNote ? "Mark \(n), no note: Claude will skip it" : mark.accessibilityLabel(n))
            .accessibilityValue(noNote ? "" : finished ? "Done. \(mark.fix)" : guide.listening == mark.id ? "Listening" : "Open")
            .accessibilityAddTraits(finished ? .isButton : [])
            .accessibilityAction { if finished { if mark.kind == .drawing { model.tapPin(mark.id) } else { model.card = mark.id } } }
    }
}

/// Design Flow5, Flow6, FlowLabel (025): the latest mark's input. 011's bot head (green light while listening, voice
/// check colours, grey otherwise), the words, and the mic: Speak, or Stop listening (the input stays). It opens with the
/// mic off (B-031). ↵ and Esc finish the mark.
struct MarkInput: View {
    static let size = CGSize(width: 290, height: 42)
    let n: Int
    let listening: Bool
    let voice: Set<VoiceProblem>
    @Binding var text: String
    let finish: () -> Void
    let stopListening: () -> Void
    let speak: () -> Void
    @FocusState private var typing: Bool

    var body: some View {
        let status = RecordingStatus(length: .ok, voice: voice)
        HStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 7).fill(GuideStyle.ink)
                if listening {
                    HUDBot(status: status, size: 20, label: "Listening, mark \(n)")
                } else {
                    Canvas { context, _ in
                        context.withCGContext { Bot.draw($0, BotPose(eyes: .closed), ink: CGColor(gray: 0.62, alpha: 1), side: 20) }
                    }
                    .frame(width: 20, height: 20)
                    .accessibilityElement()
                    .accessibilityLabel("Not listening, mark \(n)")
                }
            }
            .frame(width: 30, height: 30)
            .help(listening ? (status.poorVoice ? status.help : "Listening") : "Not listening")
            // No live words while listening (016): "Listening…" until something is typed.
            TextField("", text: $text, prompt: Text(listening ? "Listening…" : "Type or say what to change").foregroundStyle(Color(white: 0.45)))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(GuideStyle.ink)
                .focused($typing)
                .onSubmit(finish)
                .onExitCommand(perform: finish)
                .accessibilityLabel("What to change at mark \(n)")
            Button(action: listening ? stopListening : speak) {
                Image(systemName: listening ? "mic.fill" : "mic")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(listening ? .white : Color(white: 0.3))
                    .frame(width: 30, height: 30)
                    .background(listening ? GuideStyle.green : Color(white: 0.9), in: Circle())
                    .background(Circle().fill(GuideStyle.lightGreen.opacity(listening ? 0.35 : 0)).padding(-3))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(listening ? "Stop listening" : "Speak")
            .help(listening ? "Stop listening (↵ or Esc finishes the mark)" : "Speak")
        }
        .padding(4)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(.white, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(GuideStyle.blue, lineWidth: 2))
        .shadow(color: .black.opacity(0.35), radius: 13, y: 10)
        .environment(\.colorScheme, .light)
        .onAppear { typing = true }
    }
}

/// Design Flow6: a finished mark's card. Its still with the mark drawn on it, words, Edit and Delete.
struct MarkCard: View {
    let mark: GuideSession.Mark
    let n: Int
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("MARK \(n) · \((mark.kind == .click ? "point" : mark.kind.rawValue).uppercased()) · DONE")
                .font(.caption2.weight(.bold)).foregroundStyle(GuideStyle.orange)
            let size = mark.target.rect.size
            MarkedStill(still: .capturing(mark.still), mark: mark.stillMark(n))
                .frame(width: 210, height: min(120, 210 * size.height / max(size.width, 1)))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(white: 0.88)))
            Group {
                if mark.said == nil, mark.fix.isEmpty {
                    Text("Transcribing…").foregroundStyle(.secondary)
                } else {
                    Text("“\(mark.fix)”")
                    let words = wordCount(mark.fix)
                    Text("\(words) \(words == 1 ? "word" : "words")").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .font(.caption).lineLimit(5).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button(action: edit) { Text("Edit").frame(maxWidth: .infinity) }
                    .help("Type the words again, or say them again")
                Button(role: .destructive, action: delete) { Text("Delete").frame(maxWidth: .infinity) }
                    .foregroundStyle(.red)
                    .help("Remove this mark and its still")
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(width: 230)
        .background(.white, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.35), radius: 13, y: 10)
        .environment(\.colorScheme, .light)
        .fixedSize()
    }
}

/// Design Listen4 (025): a finished mark with nothing said or typed.
struct NoNoteCard: View {
    let n: Int
    let addNote: () -> Void
    let delete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().strokeBorder(GuideStyle.grey, style: StrokeStyle(lineWidth: 2, dash: [2, 1.5])).frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                Text("MARK \(n) · NO NOTE")
            }
            .font(.system(size: 11, weight: .bold)).foregroundStyle(Color(white: 0.3))
            (Text("Claude will skip this mark.").bold() + Text(" Nothing was said or typed for it."))
                .font(.system(size: 12)).foregroundStyle(GuideStyle.ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button(action: addNote) {
                    Text("Add a note").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 7)
                        .background(GuideStyle.blue, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("Open its input to type or speak")
                Button(action: delete) {
                    Text("Delete").font(.system(size: 12, weight: .semibold)).foregroundStyle(GuideStyle.red)
                        .padding(.vertical, 7).padding(.horizontal, 10)
                        .background(.white, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(white: 0.79)))
                }
                .buttonStyle(.plain)
                .help("Remove this mark and its still")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(width: 262)
        .background(.white, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.35), radius: 15, y: 12)
        .environment(\.colorScheme, .light)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mark \(n), no note")
    }
}

/// Design 09: leaving with a draft. Keep guiding is the default (↵, Esc: the picker's key monitor).
struct LeaveAlert: View {
    @Bindable var model: PickerModel
    let guide: GuideSession
    let how: GuideLeave

    var body: some View {
        let n = guide.marks.count
        let words = guide.marks.reduce(0) { $0 + wordCount($1.fix) }
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 30)).foregroundStyle(GuideStyle.orange)
                .accessibilityHidden(true)
            Text("Leave this guide?").font(.headline)
            Text("You have a draft guide: \(n) \(n == 1 ? "mark" : "marks") · \(words) \(words == 1 ? "word" : "words"). \(how.reason)")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                Button { model.keepGuiding() } label: { Text("Keep guiding").fontWeight(.semibold).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(GuideStyle.blue)
                    .help("Keep guiding (↵ or Esc)")
                Button { model.saveAndLeave() } label: { Text("Save guide, then switch").frame(maxWidth: .infinity) }
                Button(role: .destructive) { model.discardAndLeave() } label: { Text("Discard and switch").frame(maxWidth: .infinity) }
                    .foregroundStyle(.red)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 300)
        .background(.white, in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 24)
        .environment(\.colorScheme, .light)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Leave this guide?")
        .accessibilityAddTraits(.isModal)
    }
}
