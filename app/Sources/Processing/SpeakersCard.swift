import SwiftUI

/// 044, design 01: Me and each other voice with colour, name and talk time; Rename turns a name into a field
/// (Return or leaving the field saves, Esc cancels, empty goes back to `Speaker N`).
/// Dark in the after-recording window, the system look in the Recordings window.
struct SpeakersCard: View {
    let manifest: MeetingManifest
    let transcript: [TranscriptSegment]
    let rename: (_ id: String, _ name: String) -> Void
    var dark = true

    @State private var editing: String? = SpeakersCard.editingAtStart?.id
    @State private var draft = SpeakersCard.editingAtStart?.draft ?? ""
    @FocusState private var focused: Bool

    /// Snapshot tests: the speaker whose name field is open, and its draft, when the card first shows.
    static var editingAtStart: (id: String, draft: String)?

    private var secondary: Color { dark ? Palette.secondary : .secondary }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Speakers").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("talk time").font(.system(size: 11)).foregroundStyle(secondary)
            }
            row(dot: Speaker.me, talk: Self.talk(transcript, "me")) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Me").font(.system(size: 13, weight: .semibold))
                    Text("your microphone").font(.system(size: 11)).foregroundStyle(secondary)
                }
            }
            ForEach(Array((manifest.speakers ?? []).enumerated()), id: \.element.id) { i, s in
                voice(s, n: i + 1)
            }
            Divider().overlay(dark ? Palette.line : .clear)
            Text("Names go to the agent with the meeting. Click a speaker's line to hear them.")
                .font(.system(size: 11)).foregroundStyle(secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .onAppear { if editing != nil { focused = true } }
        .background(dark ? Palette.card : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(dark ? Palette.line : Color(nsColor: .separatorColor)))
    }

    @ViewBuilder private func voice(_ s: MeetingManifest.Speaker, n: Int) -> some View {
        let name = manifest.speakerName(s.id)
        if editing == s.id {
            VStack(alignment: .leading, spacing: 4) {
                row(dot: Speaker.color(s.id), talk: s.talkSec) {
                    TextField(manifest.defaultSpeakerName(n - 1), text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13, weight: .semibold))
                        .focused($focused)
                        .accessibilityLabel("Name of \(manifest.defaultSpeakerName(n - 1))")
                        .onSubmit { save(s.id) }
                        .onExitCommand { editing = nil }
                        .onChange(of: focused) { _, isFocused in if !isFocused, editing == s.id { save(s.id) } }
                }
                Text("\(manifest.defaultSpeakerName(n - 1)) · Return to save, Esc to cancel").font(.system(size: 11)).foregroundStyle(secondary)
                    .padding(.leading, 18)
            }
        } else {
            row(dot: Speaker.color(s.id), talk: s.talkSec) {
                Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { edit(s.id, name) }
                renameButton { edit(s.id, name) }.accessibilityLabel("Rename \(name)")
            }
        }
    }

    @ViewBuilder private func renameButton(_ action: @escaping () -> Void) -> some View {
        if dark { Button("Rename", action: action).buttonStyle(DarkButton()) } else { Button("Rename", action: action).controlSize(.small) }
    }

    private func row(dot: Color, talk: Double, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 8) {
            Circle().fill(dot).frame(width: 10, height: 10).accessibilityHidden(true)
            content().frame(maxWidth: .infinity, alignment: .leading)
            Text(formatDuration(talk)).font(.system(size: 12)).monospacedDigit().foregroundStyle(secondary)
                .accessibilityLabel("talks \(formatDuration(talk))")
        }
        .frame(minHeight: 32)
    }

    private func edit(_ id: String, _ name: String) {
        draft = manifest.speakers?.first { $0.id == id }?.name ?? name
        editing = id
        focused = true
    }

    private func save(_ id: String) {
        editing = nil
        rename(id, draft)
    }

    /// Seconds of `speaker`'s lines: Me's talk time (the other voices have theirs from the diarizer).
    static func talk(_ transcript: [TranscriptSegment], _ speaker: String) -> Double {
        transcript.filter { $0.speaker == speaker }.reduce(0) { $0 + $1.end - $1.start }
    }
}
