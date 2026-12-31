import Carbon.HIToolbox
import Foundation

/// A keyboard shortcut that works in every app. macOS hands it straight to Vitals, so it needs no permission and it
/// still arrives when the app in front has stopped answering.
final class HotKey {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    /// Control, Option, Command and V.
    static let panel = (key: kVK_ANSI_V, modifiers: controlKey | optionKey | cmdKey)

    init?(_ combination: (key: Int, modifiers: Int), action: @escaping () -> Void) {
        self.action = action
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
            guard let me else { return OSStatus(eventNotHandledErr) }
            Unmanaged<HotKey>.fromOpaque(me).takeUnretainedValue().action()
            return noErr
        }, 1, &event, me, &handler) == noErr else { return nil }
        let id = EventHotKeyID(signature: OSType(0x5649_544C), id: 1)      // "VITL"
        guard RegisterEventHotKey(UInt32(combination.key), UInt32(combination.modifiers), id, GetApplicationEventTarget(), 0, &key) == noErr else {
            if let handler { RemoveEventHandler(handler) }
            return nil                                                       // another app already has it
        }
    }

    deinit {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
    }
}
