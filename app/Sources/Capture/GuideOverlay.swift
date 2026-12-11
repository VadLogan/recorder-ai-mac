import SwiftUI

/// Design 015 colours.
enum GuideStyle {
    static let blue = Color(red: 0x24 / 255, green: 0x57 / 255, blue: 0xD6 / 255)
    static let orange = Color(red: 0xE8 / 255, green: 0x6A / 255, blue: 0x2C / 255)
}

/// Design 03–07: the target outlined in blue, a layer over it that catches clicks and strokes (nothing reaches the app
/// underneath while a tool is picked; with none, B-025, everything does), numbered pins, drawn strokes and the label box. All of it is in the picker panel, left out of every still.
struct GuideMarksLayer: View {
    @Bindable var model: PickerModel
    let guide: GuideSession
    /// Display-local.
    let target: CGRect
    @FocusState private var typing: Bool
    /// Spec 016: where the pointer is over the target, for the not-listening bot.
    @State private var pointer: CGPoint?
    /// The finished mark whose card shows: clicked (stays) or hovered.
    @State private var pinned: UUID?
    @State private var hovered: UUID?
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
                .onContinuousHover(coordinateSpace: .named("picker")) { phase in
                    if case .active(let p) = phase { pointer = p } else { pointer = nil }
                }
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

            ForEach(guide.marks) { mark in
                strokePath(mark.strokes.map { $0.map { offset($0, mark) } })
            }
            strokePath([model.stroke])
            ForEach(Array(guide.marks.enumerated()), id: \.element.id) { i, mark in
                pin(mark, i + 1)
            }
            if let id = model.editing, let mark = guide.marks.first(where: { $0.id == id }) {
                labelBox.id(id).offset(x: mark.displayPoint.x + 16, y: mark.displayPoint.y - 16)
            }
            if let id = model.retyping, let mark = guide.marks.first(where: { $0.id == id }) {
                retypeBox.id(id).offset(x: mark.displayPoint.x + 16, y: mark.displayPoint.y - 16)
            }
            if let id = guide.listening, let n = guide.number(of: id), let mark = guide.marks.first(where: { $0.id == id }) {
                // Below an open label or retype box, which sits at the pin.
                let below = model.editing == id || model.retyping == id
                ListeningBubble(n: n, voice: guide.voice, stop: model.stopListening)
                    .offset(x: mark.displayPoint.x + 16, y: mark.displayPoint.y + (below ? 30 : 16))
            } else if let pointer, card == nil, model.tool != nil, !model.reviewing, model.leaving == nil {
                NotListeningBot(firstMark: guide.marks.isEmpty)
                    .offset(x: pointer.x + 18, y: pointer.y + 18)
            }
            if let id = card, model.retyping != id, let n = guide.number(of: id), let mark = guide.marks.first(where: { $0.id == id }) {
                MarkCard(mark: mark, n: n,
                         edit: { close(); model.edit(id) },
                         delete: { close(); model.delete(id) })
                    .onHover { overCard = $0; if !$0 { hovered = nil } }
                    .offset(x: mark.displayPoint.x + 13, y: mark.displayPoint.y - 11)
            }
        }
        .onChange(of: guide.marks.count) { close() }
    }

    /// The card shown: a clicked pin's, else a hovered one's. Never for the listening mark.
    private var card: UUID? {
        let id = pinned ?? hovered
        return id == guide.listening ? nil : id
    }

    private func close() {
        pinned = nil
        hovered = nil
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

    private func strokePath(_ strokes: [[CGPoint]]) -> some View {
        Path { path in
            for stroke in strokes where !stroke.isEmpty { path.addLines(stroke) }
        }
        .stroke(GuideStyle.orange, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        .allowsHitTesting(false)
    }

    /// Numbered pin; a placed label shows its text beside it. A finished pin opens its card, hovered or clicked (016).
    private func pin(_ mark: GuideSession.Mark, _ n: Int) -> some View {
        let finished = guide.listening != mark.id
        return HStack(spacing: 6) {
            Text("\(n)")
                .font(.caption.weight(.bold)).foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(GuideStyle.orange, in: Circle())
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                .contentShape(Circle())
                .onHover { inside in
                    if inside { hovered = mark.id } else {
                        // Time to reach the card, which starts at the pin.
                        Task {
                            try? await Task.sleep(for: .milliseconds(250))
                            if !overCard, hovered == mark.id { hovered = nil }
                        }
                    }
                }
                .onTapGesture { pinned = pinned == mark.id ? nil : mark.id }
                .allowsHitTesting(finished && model.editing != mark.id && model.retyping != mark.id)
                .help(finished ? "Mark \(n) · Done" : "Mark \(n) · Listening")
            if let typed = mark.typed, !typed.isEmpty, model.editing != mark.id, model.retyping != mark.id {
                Text(typed).font(.caption).foregroundStyle(.white).lineLimit(2).frame(maxWidth: 220, alignment: .leading)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
                    .allowsHitTesting(false)
            }
        }
        .fixedSize()
        .offset(x: mark.displayPoint.x - 11, y: mark.displayPoint.y - 11)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mark.accessibilityLabel(n))
        .accessibilityValue(finished ? "Done. \(mark.fix)" : "Listening")
        .accessibilityAddTraits(finished ? .isButton : [])
        .accessibilityAction { if finished { pinned = mark.id } }
    }

    /// Edit (016): the mark's words to retype; meanwhile the mark listens, so saying it again works too.
    private var retypeBox: some View {
        box(TextField("What should change?", text: $model.retypeText)
            .onSubmit { model.commitRetype() }
            .onExitCommand { model.cancelRetype() }) { model.retypeText = "" }
    }

    /// Design 07: ↵ places the label, Esc removes the mark, × clears the text.
    private var labelBox: some View {
        box(TextField("What should change?", text: $model.labelText)
            .onSubmit { model.commitLabel() }
            .onExitCommand { model.cancelLabel() }) { model.labelText = "" }
    }

    private func box(_ field: some View, clear: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            field
                .textFieldStyle(.plain)
                .frame(width: 240)
                .focused($typing)
            Button(action: clear) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear text")
                .help("Clear text")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(.white, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(GuideStyle.orange, lineWidth: 1.5))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
        .environment(\.colorScheme, .light)
        .fixedSize()
        .onAppear { typing = true }
    }
}

/// Design 11–13: the listening mark's bubble. 011's bot, coloured and animated by the voice check, and Stop.
/// No live words: they appear on the card after Stop.
struct ListeningBubble: View {
    let n: Int
    let voice: Set<VoiceProblem>
    let stop: () -> Void

    var body: some View {
        let status = RecordingStatus(length: .ok, voice: voice)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                HUDBot(status: status, size: 18, label: "Listening, mark \(n)")
                Text("Listening").fontWeight(.semibold).foregroundStyle(status.color.hud)
                Text("· Mark \(n)").foregroundStyle(.white.opacity(0.75))
                Spacer(minLength: 8)
                Button(action: stop) {
                    Label("Stop", systemImage: "stop.fill").labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black).controlSize(.small)
                .help("Finish this mark (Esc)")
            }
            .font(.caption)
            Text(status.poorVoice ? status.short : "Listening…").font(.callout).foregroundStyle(.white.opacity(0.9))
                .help(status.help)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(width: 250)
        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }
}

/// Design 12, 14: by the pointer while no mark listens. 011's idle bot: light off, eyes closed.
struct NotListeningBot: View {
    let firstMark: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Canvas { context, _ in
                context.withCGContext { Bot.draw($0, BotPose(eyes: .closed), ink: CGColor(gray: 0.62, alpha: 1), side: 20) }
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Not listening").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                Text(firstMark ? "I'm not listening yet. Click or draw on something first, then tell me what to change."
                               : "Waiting for your next mark.")
                    .font(.callout).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(width: firstMark ? 300 : 220, alignment: .leading)
        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Not listening")
    }
}

/// Design 06: a finished mark's card. Still, words, Edit and Delete.
struct MarkCard: View {
    let mark: GuideSession.Mark
    let n: Int
    let edit: () -> Void
    let delete: () -> Void
    @State private var still: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("MARK \(n) · \((mark.kind == .click ? "point" : mark.kind.rawValue).uppercased()) · DONE")
                .font(.caption2.weight(.bold)).foregroundStyle(GuideStyle.orange)
            thumbnail
            Group {
                if mark.said == nil, mark.fix.isEmpty {
                    Text("Transcribing…").foregroundStyle(.secondary)
                } else if mark.fix.isEmpty {
                    Text("No words").foregroundStyle(.secondary)
                } else {
                    Text("“\(mark.fix)”")
                    let words = mark.fix.split(whereSeparator: \.isWhitespace).count
                    Text("\(words) \(words == 1 ? "word" : "words")").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .font(.caption).lineLimit(5).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button(action: edit) { Text("Edit").frame(maxWidth: .infinity) }
                    .help("Retype the words, or say them again")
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
        .task(id: mark.id) { still = try? await mark.still.value }
    }

    /// The still with the mark's point on it.
    private var thumbnail: some View {
        let size = mark.target.rect.size
        let height = min(120, 210 * size.height / max(size.width, 1))
        return ZStack(alignment: .topLeading) {
            if let still { Image(decorative: still, scale: 1).resizable() } else { Color(white: 0.95) }
            if let p = mark.point ?? mark.bounds.map({ CGPoint(x: $0.midX, y: $0.midY) }) {
                Circle().fill(GuideStyle.orange).frame(width: 10, height: 10)
                    .offset(x: p.x / max(size.width, 1) * 210 - 5, y: p.y / max(size.height, 1) * height - 5)
            }
        }
        .frame(width: 210, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(white: 0.88)))
        .accessibilityElement()
        .accessibilityLabel("Still of mark \(n)")
    }
}

/// Design 08: after Done, over the target. A row per mark (still, type, words to edit, remove), Save, Add more, Discard.
struct ReviewPanel: View {
    @Bindable var model: PickerModel
    let guide: GuideSession
    @State private var confirmDiscard = false

    var body: some View {
        let marks = guide.marks
        let words = marks.reduce(0) { $0 + wordCount(model.reviewText(of: $1)) }
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Review your guide").font(.headline)
                Text(([("\(marks.count) \(marks.count == 1 ? "mark" : "marks") · \(words) \(words == 1 ? "word" : "words")")]
                      + [marks.last?.app].compactMap { $0 }).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 8) {
                    if marks.isEmpty {
                        Text("No marks. Add more marks, or discard the guide.").font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(Array(marks.enumerated()), id: \.element.id) { i, mark in row(mark, i + 1) }
                }
            }
            VStack(spacing: 8) {
                Button { model.saveReview() } label: { Text("Save guide").fontWeight(.semibold).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(GuideStyle.blue).controlSize(.large)
                    .disabled(marks.isEmpty)
                if confirmDiscard {
                    Text("Discard this guide? Its marks and words are deleted.").font(.caption)
                    HStack(spacing: 8) {
                        Button { confirmDiscard = false } label: { Text("Keep").frame(maxWidth: .infinity) }
                        Button(role: .destructive) { model.discardReview() } label: { Text("Discard").frame(maxWidth: .infinity) }
                            .foregroundStyle(.red)
                    }
                } else {
                    HStack(spacing: 8) {
                        Button { model.addMoreMarks() } label: { Text("Add more marks").frame(maxWidth: .infinity) }
                            .help("Back to the target (Esc)")
                        Button(role: .destructive) { confirmDiscard = true } label: { Text("Discard").frame(maxWidth: .infinity) }
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .padding(14)
        .background(.white, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.3), radius: 17, y: 14)
        .environment(\.colorScheme, .light)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Review your guide")
    }

    private func row(_ mark: GuideSession.Mark, _ n: Int) -> some View {
        let type = mark.kind == .click ? "Point" : mark.kind == .drawing ? "Drawing" : "Label"
        let element = mark.element?.label ?? mark.element?.role
        return HStack(alignment: .top, spacing: 10) {
            ReviewStill(mark: mark)
            VStack(alignment: .leading, spacing: 4) {
                Text(([String(n), type] + [element].compactMap { $0 }).joined(separator: " · "))
                    .font(.caption.weight(.bold)).lineLimit(1)
                TextField(mark.said == nil && mark.fix.isEmpty ? "Transcribing…" : "What should change?",
                          text: Binding(get: { model.reviewText(of: mark) }, set: { model.reviewText[mark.id] = $0 }), axis: .vertical)
                    .lineLimit(1...5)
                    .font(.caption)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Words of mark \(n)")
            }
            Button { model.delete(mark.id) } label: { Image(systemName: "xmark").foregroundStyle(.secondary) }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove mark \(n)")
                .help("Remove mark \(n)")
        }
        .padding(10)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(white: 0.89)))
    }
}

/// A mark's still in the review row, 84 × 56, with its point.
private struct ReviewStill: View {
    let mark: GuideSession.Mark
    @State private var still: CGImage?

    var body: some View {
        let size = mark.target.rect.size
        ZStack(alignment: .topLeading) {
            Color(white: 0.95)
            if let still { Image(decorative: still, scale: 1).resizable().aspectRatio(contentMode: .fit) }
            if let p = mark.point ?? mark.bounds.map({ CGPoint(x: $0.midX, y: $0.midY) }) {
                Circle().fill(GuideStyle.orange).frame(width: 9, height: 9)
                    .position(x: p.x / max(size.width, 1) * 84, y: p.y / max(size.height, 1) * 56)
            }
        }
        .frame(width: 84, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: mark.id) { still = try? await mark.still.value }
        .accessibilityHidden(true)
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
