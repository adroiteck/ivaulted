import AppKit
import Carbon.HIToolbox
import VaultKit

/// A system-wide keyboard shortcut via Carbon `RegisterEventHotKey`, which works in the App Sandbox
/// without Accessibility permission.
@MainActor
final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var action: (@MainActor () -> Void)?

    /// Registers `shortcut`, replacing any previous one. Returns an error message if macOS refused it.
    @discardableResult
    func register(_ shortcut: KeyShortcut, action: @escaping @MainActor () -> Void) -> String? {
        unregister()
        guard shortcut.hasModifier else { return "Use at least one of ⌘, ⌥ or ⌃." }
        self.action = action
        if handlerRef == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let context = Unmanaged.passUnretained(self).toOpaque()
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
                guard let userData else { return noErr }
                let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
                // Carbon delivers hot key events on the main thread.
                MainActor.assumeIsolated { hotKey.action?() }
                return noErr
            }, 1, &spec, context, &handlerRef)
            guard status == noErr else { return "Could not install the shortcut handler (\(status))." }
        }
        let id = EventHotKeyID(signature: OSType(0x6956_4C54), id: 1) // 'iVLT'
        let status = RegisterEventHotKey(shortcut.keyCode, Self.carbonModifiers(shortcut), id,
                                         GetApplicationEventTarget(), 0, &hotKeyRef)
        if status == OSStatus(eventHotKeyExistsErr) {
            return "\(shortcut.displayString) is already used by another app."
        }
        return status == noErr ? nil : "macOS refused \(shortcut.displayString) (\(status))."
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
    }

    static func carbonModifiers(_ shortcut: KeyShortcut) -> UInt32 {
        var modifiers: UInt32 = 0
        if shortcut.command { modifiers |= UInt32(cmdKey) }
        if shortcut.option { modifiers |= UInt32(optionKey) }
        if shortcut.control { modifiers |= UInt32(controlKey) }
        if shortcut.shift { modifiers |= UInt32(shiftKey) }
        return modifiers
    }

    /// Converts a key event (from the shortcut recorder) into a `KeyShortcut`.
    static func shortcut(from event: NSEvent) -> KeyShortcut {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return KeyShortcut(keyCode: UInt32(event.keyCode), command: flags.contains(.command),
                           option: flags.contains(.option), control: flags.contains(.control),
                           shift: flags.contains(.shift))
    }
}
