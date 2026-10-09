import Carbon.HIToolbox

/// System-wide shortcut through Carbon hot keys: no Accessibility permission needed,
/// and both press and release arrive, which is what hold-to-talk needs.
final class HotKey {
    struct Combo: Equatable {
        var keyCode: UInt32
        var modifiers: UInt32

        /// ⌃⌥Space: free on a stock Mac (⌥Space is often taken by chat apps).
        static let standard = Combo(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey))

        var display: String {
            var text = ""
            if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
            if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
            if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
            if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
            return text + (keyCode == UInt32(kVK_Space) ? "Space" : "Key \(keyCode)")
        }
    }

    private static var handlers: [UInt32: HotKey] = [:]
    private static var nextID: UInt32 = 1
    private static var eventHandler: EventHandlerRef?

    private var reference: EventHotKeyRef?
    private let onPress: () -> Void
    private let onRelease: () -> Void

    init?(_ combo: Combo, onPress: @escaping () -> Void, onRelease: @escaping () -> Void) {
        self.onPress = onPress
        self.onRelease = onRelease
        Self.installHandlerOnce()
        let id = Self.nextID
        Self.nextID += 1
        let hotKeyID = EventHotKeyID(signature: OSType(0x4B54_5553), id: id) // "KTUS"
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &reference)
        guard status == noErr else { return nil }
        Self.handlers[id] = self
    }

    isolated deinit {
        if let reference { UnregisterEventHotKey(reference) }
    }

    private static func installHandlerOnce() {
        guard eventHandler == nil else { return }
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let kind = GetEventKind(event)
            // Carbon delivers application-target events on the main thread.
            MainActor.assumeIsolated {
                guard let hotKey = HotKey.handlers[hotKeyID.id] else { return }
                if kind == UInt32(kEventHotKeyPressed) { hotKey.onPress() } else { hotKey.onRelease() }
            }
            return noErr
        }, types.count, &types, nil, &eventHandler)
    }
}
