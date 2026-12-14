import Carbon.HIToolbox
import Foundation

/// Registers a global hotkey via Carbon RegisterEventHotKey.
/// Crucially, this does NOT require macOS Accessibility permission.
final class GlobalHotKeyManager {
    private static let signature: OSType = 0x4E52504C // 'NRPL'
    private static let hotKeyID: UInt32 = 1

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private var handler: (() -> Void)?

    deinit {
        unregister()
    }

    /// Registers default ⌃⌥R (Control + Option + R) or custom keyCode/Carbon modifiers.
    @discardableResult
    func register(
        keyCode: UInt32 = UInt32(kVK_ANSI_R),
        modifiers: UInt32 = UInt32(controlKey | optionKey),
        onTrigger: @escaping () -> Void
    ) -> Bool {
        unregister()
        self.handler = onTrigger

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return noErr }
                var incomingID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &incomingID
                )
                guard status == noErr,
                      incomingID.signature == GlobalHotKeyManager.signature,
                      incomingID.id == GlobalHotKeyManager.hotKeyID else {
                    return noErr
                }
                let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    manager.handler?()
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )

        guard installStatus == noErr else { return false }

        let hkID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        let registerStatus = RegisterEventHotKey(
            keyCode,
            modifiers,
            hkID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        if registerStatus != noErr {
            unregister()
            return false
        }
        return true
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        handler = nil
    }
}
