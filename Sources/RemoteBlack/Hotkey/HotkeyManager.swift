import AppKit
import Carbon

/// Registers global keyboard shortcuts via Carbon's `RegisterEventHotKey`.
///
/// We use Carbon (and not `NSEvent.addGlobalMonitor`) on purpose: Carbon
/// hot-keys *consume* the matched event before any other app sees it,
/// and they do not require Accessibility / Input Monitoring TCC grants.
/// That's important here — the primary purpose of these shortcuts is
/// emergency recovery when the screen is blanked, and we don't want
/// recovery gated on the user being able to grant a permission prompt
/// they cannot see.
final class HotkeyManager {
    var onBlank: (() -> Void)?
    var onRestore: (() -> Void)?

    private var refs: [EventHotKeyRef] = []
    private var handlerRef: EventHandlerRef?

    func install() {
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData in
                guard let userData, let eventRef else { return noErr }
                var hkID = EventHotKeyID()
                let err = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hkID
                )
                guard err == noErr else { return err }
                let me = Unmanaged<HotkeyManager>.fromOpaque(userData)
                    .takeUnretainedValue()
                DispatchQueue.main.async {
                    switch hkID.id {
                    case 1: me.onBlank?()
                    case 2: me.onRestore?()
                    default: break
                    }
                }
                return noErr
            },
            1,
            &spec,
            userData,
            &handlerRef
        )

        // ⌘⌃⌥B / ⌘⌃⌥R — four-modifier chords are vanishingly rare to
        // collide with anything else on the system.
        let modifiers = UInt32(cmdKey | optionKey | controlKey)
        register(keyCode: UInt32(kVK_ANSI_B), modifiers: modifiers, id: 1)
        register(keyCode: UInt32(kVK_ANSI_R), modifiers: modifiers, id: 2)
    }

    private func register(keyCode: UInt32, modifiers: UInt32, id: UInt32) {
        var ref: EventHotKeyRef?
        // Signature 'RBLK' identifies our hot-keys in case multiple apps
        // are using Carbon on the same event target.
        let hkID = EventHotKeyID(signature: 0x52424C4B, id: id)
        let err = RegisterEventHotKey(
            keyCode, modifiers, hkID,
            GetApplicationEventTarget(),
            0, &ref
        )
        if err == noErr, let ref { refs.append(ref) }
    }

    deinit {
        for ref in refs { UnregisterEventHotKey(ref) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}
