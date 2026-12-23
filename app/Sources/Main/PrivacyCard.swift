import SwiftUI

/// Settings › Privacy (design 047, 05): what Make Secure looks for and how it hides it. Read when Make Secure is pressed.
struct PrivacyCard: View {
    @AppStorage private var settings: PrivacySettings
    /// The form for a new pattern is open.
    @State private var adding = false
    @State private var pattern = ""
    @State private var name = ""
    @State private var problem: String?
    @FocusState private var focus: Field?

    private enum Field { case pattern, name }

    init(store: UserDefaults = .standard) {
        _settings = AppStorage(wrappedValue: PrivacySettings(), Prefs.privacy, store: store)
    }

    var body: some View {
        PageCard(spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Privacy: what Make Secure looks for").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Note("Used when you press Make Secure on a recording or meeting. Runs on this Mac.")
            }
            VStack(spacing: 0) {
                line
                ForEach(PrivacySettings.switches, id: \.self) { type in
                    row(type).padding(.vertical, 10)
                    line
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                heading("Your own patterns")
                ForEach(settings.patterns, id: \.pattern) { row($0) }
                if adding { form } else { Button("Add pattern…") { open() }.buttonStyle(DarkButton()) }
            }
            VStack(alignment: .leading, spacing: 8) {
                heading("Hide with")
                Picker("Hide with", selection: $settings.cover) {
                    Text("Blur").tag(SecureOptions.Cover.blur)
                    Text("Solid box").tag(SecureOptions.Cover.solid)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Note("It can miss text that scrolls past quickly, handwriting and text in photos. Look through the review before you finish. "
                + "In a meeting, others’ voices that your microphone picks up aren’t silenced on your track, and speaker names aren’t checked.")
        }
    }

    private var line: some View { Palette.line.frame(height: 1) }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }

    // MARK: Types

    private func row(_ type: SensitiveType) -> some View {
        let (title, hint) = Self.text(type)
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .medium))
                Text(hint).font(.system(size: 12)).foregroundStyle(Palette.tertiary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityHidden(true) // the switch says both
            Spacer(minLength: 0)
            Toggle(title, isOn: Binding(get: { !settings.off.contains(type) },
                                        set: { on in if on { settings.off.remove(type) } else { settings.off.insert(type) } }))
                .toggleStyle(.switch).labelsHidden().tint(Color(hex: 0x1E7A41))
                .accessibilityHint(hint)
        }
    }

    static func text(_ type: SensitiveType) -> (title: String, hint: String) {
        switch type {
        case .key: ("API keys and tokens", "Known prefixes (sk-, ghp_, AKIA, xoxb-), private keys and long random strings")
        case .env: (".env values and export lines", "The value after = when the name looks secret (KEY, TOKEN, SECRET, PASSWORD)")
        case .password: ("Passwords in URLs", "user:password@host in connection strings")
        case .email: ("Email addresses", "On screen and in the transcript")
        case .phone: ("Phone numbers", "On screen and in the transcript")
        case .card: ("Card numbers", "Numbers that pass the card checksum")
        case .custom, .area: ("", "") // no switch
        }
    }

    // MARK: Patterns

    private func row(_ item: PrivacySettings.Pattern) -> some View {
        HStack(spacing: 12) {
            Text(item.pattern).font(.system(size: 13, design: .monospaced)).foregroundStyle(Palette.yellow)
                .lineLimit(1).truncationMode(.middle).help(item.pattern)
            Text(item.name).font(.system(size: 13)).foregroundStyle(Palette.secondary).lineLimit(1)
            Spacer(minLength: 0)
            Button { settings.patterns.removeAll { $0.pattern == item.pattern } } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.tertiary)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove")
            .accessibilityLabel("Remove pattern \(item.name.isEmpty ? item.pattern : item.name)")
        }
        .padding(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 6))
        .background(Palette.well, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                field("Pattern", "Regular expression, like ACME-[0-9]{6}", $pattern, .pattern, .monospaced)
                field("Name", "Name (optional)", $name, .name, .default).frame(width: 180)
            }
            if let problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(Palette.redText).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Add", action: add).buttonStyle(DarkButton())
                Button("Cancel", action: close).buttonStyle(DarkButton())
            }
        }
        .onChange(of: pattern) { problem = nil }
        .onExitCommand(perform: close)
    }

    private func field(_ label: String, _ prompt: String, _ text: Binding<String>, _ field: Field, _ design: Font.Design) -> some View {
        TextField(label, text: text, prompt: Text(prompt).foregroundStyle(Palette.tertiary))
            .textFieldStyle(.plain).labelsHidden()
            .font(.system(size: 13, design: design))
            .padding(.horizontal, 12).frame(height: 32)
            .background(Palette.field, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(field == .pattern && problem != nil ? Palette.redText : Palette.controlBorder))
            .focused($focus, equals: field)
            .onSubmit(add)
            .accessibilityLabel(label)
    }

    private func open() {
        (pattern, name, problem, adding) = ("", "", nil, true)
        focus = .pattern
    }

    private func close() { adding = false }

    private func add() {
        problem = settings.problem(with: pattern)
        if let problem {
            focus = .pattern
            return AccessibilityNotification.Announcement(problem).post()
        }
        settings.patterns.append(.init(pattern: pattern, name: name.trimmingCharacters(in: .whitespaces)))
        close()
    }
}
