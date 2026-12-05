import Carbon.HIToolbox

/// System-wide ⌃⌥R. Carbon hot keys need no Accessibility permission and fire while other apps are in front.
/// ponytail: one fixed key; add a recorder field in Settings if people ask to rebind it.
@MainActor
enum HotKey {
    static let key: Character = "r"
    private static var action: (() -> Void)?

    static func register(_ action: @escaping () -> Void) {
        guard self.action == nil else { return }
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            MainActor.assumeIsolated { HotKey.action?() }
            return noErr
        }, 1, &spec, nil, nil)
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(controlKey | optionKey),
                            EventHotKeyID(signature: OSType(0x52435244), id: 1), // 'RCRD'
                            GetApplicationEventTarget(), 0, &ref)
    }
}
