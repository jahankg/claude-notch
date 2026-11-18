import Carbon
import Foundation

/// System-wide ⌃⌥A (Allow) and ⌃⌥D (Deny), registered only while a permission
/// card is showing.
///
/// Carbon hot keys swallow exactly these two combos and nothing else, so all
/// other typing keeps going to the frontmost app. They need no Accessibility or
/// Input Monitoring permission.
@MainActor
final class PermissionHotKeys {
    var onAllow: () -> Void = {}
    var onDeny: () -> Void = {}

    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?

    private static let signature: OSType = 0x434E_6368 // "CNch"
    private enum ID: UInt32 { case allow = 1, deny = 2 }

    func register() {
        guard refs.isEmpty else { return }
        installHandlerIfNeeded()
        let mods = UInt32(controlKey | optionKey)
        for (key, id) in [(kVK_ANSI_A, ID.allow), (kVK_ANSI_D, ID.deny)] {
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: id.rawValue)
            let status = RegisterEventHotKey(UInt32(key), mods, hotKeyID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref) } else { print("⚠ couldn't register hot key \(id) (\(status))") }
        }
    }

    func unregister() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, hotKeyID.signature == PermissionHotKeys.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let keys = Unmanaged<PermissionHotKeys>.fromOpaque(userData).takeUnretainedValue()
            let isAllow = hotKeyID.id == ID.allow.rawValue
            Task { @MainActor in
                if isAllow { keys.onAllow() } else { keys.onDeny() }
            }
            return noErr
        }, 1, &spec, me, &handler)
    }
}
