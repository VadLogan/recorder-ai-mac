import SwiftUI

/// Green (connected), blue (reading) or a hollow grey ring (no agent). Always shown next to `state.title`.
struct AgentDotView: View {
    let state: AgentState
    var size: CGFloat = 8

    var body: some View {
        Group {
            if let color = state.color {
                Circle().fill(Color(nsColor: color))
            } else {
                Circle().strokeBorder(Color.secondary, lineWidth: 1.5)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Design 010/02: status pill in the Recordings window's title bar.
struct AgentPill: View {
    let state: AgentState

    var body: some View {
        HStack(spacing: 6) {
            AgentDotView(state: state)
            Text(state.title)
        }
        .font(.caption)
        .padding(.leading, 8).padding(.trailing, 10).padding(.vertical, 3)
        .background(.background, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Design 010/02: "Read by Claude" on a list row; white on the selected row.
struct ReadBadge: View {
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let selected = prominence == .increased
        HStack(spacing: 3) {
            Image(systemName: "checkmark").font(.system(size: 8, weight: .bold))
            Text("Read by Claude")
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(selected ? Color.white : Color.green)
        .padding(.horizontal, 6).padding(.vertical, 1)
        .background(selected ? Color.white.opacity(0.2) : Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
        .fixedSize()
    }
}

/// "14:07" today, "5 Dec, 14:07" otherwise.
func readTime(_ date: Date) -> String {
    Calendar.current.isDateInToday(date)
        ? date.formatted(date: .omitted, time: .shortened)
        : date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
}
