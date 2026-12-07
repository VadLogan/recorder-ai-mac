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

/// Design 010/02: status pill in the Recordings window's title bar. The toolbar draws the capsule around it.
struct AgentPill: View {
    let state: AgentState

    var body: some View {
        HStack(spacing: 6) {
            AgentDotView(state: state)
            Text(state.title)
        }
        .font(.caption)
        .padding(.leading, 8).padding(.trailing, 10)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Design 010/02: "Read by Claude" on a list row; white on the selected row.
struct ReadBadge: View {
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let selected = prominence == .increased
        // The tick is inline text so the sidebar doesn't restyle it like a row icon.
        Text("\(Image(systemName: "checkmark")) Read by Claude")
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

/// Design 010/03: Settings › General › Agent.
struct AgentSettings: View {
    let agent: AgentMonitor
    let library: Library
    @AppStorage(Prefs.notifyAgentConnect) private var notifyConnect = true
    @AppStorage(Prefs.notifyAgentRead) private var notifyRead = true

    var body: some View {
        let state = agent.state
        VStack(alignment: .leading, spacing: 8) {
            Text("Agent").font(.headline)
            HStack(spacing: 8) {
                AgentDotView(state: state, size: 9)
                Text(state.title).fontWeight(.semibold)
                Text(detail(state)).font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Toggle("Notify when an agent connects", isOn: $notifyConnect)
            Toggle("Notify when an agent reads a recording", isOn: $notifyRead)
        }
        .toggleStyle(.checkbox)
    }

    /// "since 13:58 · 2 recordings read today"; reads of deleted recordings don't count.
    private func detail(_ state: AgentState) -> String {
        let ids = Set(agent.snapshot.reads.filter { Calendar.current.isDateInToday($0.at) }.map(\.id))
        let n = library.recordings.filter { ids.contains($0.id) }.count
        let read = "\(n) \(n == 1 ? "recording" : "recordings") read today"
        guard let since = state.since else { return read }
        return "since \(since.formatted(date: .omitted, time: .shortened)) · \(read)"
    }
}
