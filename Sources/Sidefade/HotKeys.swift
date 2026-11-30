import Carbon
import SidefadeCore

@MainActor final class HotKeys {
    nonisolated private static let signature: OSType = 0x53464445 // SFDE
    private var references: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private(set) var warning: String?
    var onPress: (UInt32) -> Void = { _ in }

    init() {
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard result == noErr, key.signature == HotKeys.signature else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
            let id = key.id
            Task { @MainActor in manager.onPress(id) }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else {
            warning = L10n.text("Global shortcuts unavailable (%@). Use the menu.", String(status))
            return
        }
        for (id, keyCode) in [(UInt32(1), UInt32(kVK_ANSI_B)), (UInt32(2), UInt32(kVK_ANSI_R))] {
            var reference: EventHotKeyRef?
            let result = RegisterEventHotKey(keyCode, UInt32(controlKey | cmdKey),
                                            EventHotKeyID(signature: Self.signature, id: id),
                                            GetApplicationEventTarget(), 0, &reference)
            if result == noErr, let reference {
                references.append(reference)
            } else {
                warning = L10n.text("A shortcut is in use by another app. Use the menu.")
            }
        }
    }

    func invalidate() {
        for reference in references { UnregisterEventHotKey(reference) }
        references.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
