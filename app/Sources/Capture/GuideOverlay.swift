import SwiftUI

/// Design 015 colours.
enum GuideStyle {
    static let blue = Color(red: 0x24 / 255, green: 0x57 / 255, blue: 0xD6 / 255)
    static let orange = Color(red: 0xE8 / 255, green: 0x6A / 255, blue: 0x2C / 255)
}

/// Design 03–07: the target outlined in blue, a layer over it that catches clicks and strokes (nothing reaches the app
/// underneath), numbered pins, drawn strokes and the label box. All of it is in the picker panel, left out of every still.
struct GuideMarksLayer: View {
    @Bindable var model: PickerModel
    let guide: GuideSession
    /// Display-local.
    let target: CGRect
    @FocusState private var typing: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .frame(width: target.width, height: target.height)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("picker"))
                    .onChanged { v in if model.tool == .draw { model.stroke.append(v.location) } }
                    .onEnded { v in if model.tool == .draw { model.finishStroke() } else { model.place(at: v.location) } })
                .pointerStyle(model.tool == .draw ? .rectSelection : .default)
                .accessibilityLabel("Target. \(model.tool.rawValue) tool: click\(model.tool == .draw ? " and drag" : "") to place a mark")
                .offset(x: target.minX, y: target.minY)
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
        }
    }

    private var targetTitle: String {
        switch model.mode {
        case .window: "Window · \(model.picked?.ids.first.flatMap(ElementProbe.appName) ?? "")"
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

    /// Numbered pin; a placed label shows its text beside it.
    private func pin(_ mark: GuideSession.Mark, _ n: Int) -> some View {
        HStack(spacing: 6) {
            Text("\(n)")
                .font(.caption.weight(.bold)).foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(GuideStyle.orange, in: Circle())
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
            if let typed = mark.typed, !typed.isEmpty, model.editing != mark.id {
                Text(typed).font(.caption).foregroundStyle(.white).lineLimit(2).frame(maxWidth: 220, alignment: .leading)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .fixedSize()
        .offset(x: mark.displayPoint.x - 11, y: mark.displayPoint.y - 11)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mark.accessibilityLabel(n))
        .accessibilityValue(mark.typed ?? "")
    }

    /// Design 07: ↵ places the label, Esc removes the mark, × clears the text.
    private var labelBox: some View {
        HStack(spacing: 6) {
            TextField("What should change?", text: $model.labelText)
                .textFieldStyle(.plain)
                .frame(width: 240)
                .focused($typing)
                .onSubmit { model.commitLabel() }
                .onExitCommand { model.cancelLabel() }
            Button { model.labelText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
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
