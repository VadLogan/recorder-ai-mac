import Carbon.HIToolbox

/// System-wide ⌃⌥R, plus ⌃⌥P / ⌃⌥D for Point / Draw while a video records (B-048).
/// Carbon hot keys need no Accessibility permission and fire while other apps are in front.
/// ponytail: fixed keys; add a recorder field in Settings if people ask to rebind them.
@MainActor
enum HotKey {
    static let key: Character = "r"
    /// `EventHotKeyID.id` of each key.
    static let toggleID: UInt32 = 1, pointID: UInt32 = 2, drawID: UInt32 = 3
    private static var toggle: (() -> Void)?
    private static var select: ((MarkTool) -> Void)?
    private static var toolRefs: [EventHotKeyRef] = []
    private static var installed = false

    static var toolsRegistered: Bool { !toolRefs.isEmpty }

    static func register(_ action: @escaping () -> Void) {
        guard toggle == nil else { return }
        toggle = action
        add(kVK_ANSI_R, toggleID)
    }

    /// While a video records: ⌃⌥P / ⌃⌥D go through `select`, the HUD buttons' path.
    static func registerTools(_ select: @escaping (MarkTool) -> Void) {
        self.select = select
        guard toolRefs.isEmpty else { return }
        toolRefs = [add(kVK_ANSI_P, pointID), add(kVK_ANSI_D, drawID)].compactMap { $0 }
    }

    /// At Stop or cancel, so ⌃⌥P / ⌃⌥D are free outside recording.
    static func unregisterTools() {
        toolRefs.forEach { UnregisterEventHotKey($0) }
        toolRefs = []
        select = nil
    }

    static func fire(_ id: UInt32) {
        switch id {
        case toggleID: toggle?()
        case pointID: select?(.point)
        case drawID: select?(.draw)
        default: break
        }
    }

    @discardableResult
    private static func add(_ code: Int, _ id: UInt32) -> EventHotKeyRef? {
        installHandler()
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(code), UInt32(controlKey | optionKey),
                            EventHotKeyID(signature: OSType(0x52435244), id: id), // 'RCRD'
                            GetApplicationEventTarget(), 0, &ref)
        return ref
    }

    private static func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKey = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            MainActor.assumeIsolated { HotKey.fire(hotKey.id) }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
