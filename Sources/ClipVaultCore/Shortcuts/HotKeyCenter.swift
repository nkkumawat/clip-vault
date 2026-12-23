import AppKit
import Carbon.HIToolbox

public extension KeyCombo {
    var carbonModifiers: UInt32 {
        var flags: UInt32 = 0
        if modifiers.contains(.command) { flags |= UInt32(cmdKey) }
        if modifiers.contains(.shift) { flags |= UInt32(shiftKey) }
        if modifiers.contains(.option) { flags |= UInt32(optionKey) }
        if modifiers.contains(.control) { flags |= UInt32(controlKey) }
        return flags
    }

    init(keyCode: UInt16, eventFlags: NSEvent.ModifierFlags) {
        var mods: Modifiers = []
        if eventFlags.contains(.command) { mods.insert(.command) }
        if eventFlags.contains(.shift) { mods.insert(.shift) }
        if eventFlags.contains(.option) { mods.insert(.option) }
        if eventFlags.contains(.control) { mods.insert(.control) }
        self.init(keyCode: keyCode, modifiers: mods)
    }

    init(event: NSEvent) {
        self.init(keyCode: event.keyCode, eventFlags: event.modifierFlags)
    }
}

public enum HotKeyError: Error, LocalizedError {
    case alreadyInUse
    case failed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .alreadyInUse: return "Another application has already registered this shortcut."
        case .failed(let status): return "The shortcut could not be registered (error \(status))."
        }
    }
}

/// System-wide hot keys via Carbon's `RegisterEventHotKey`.
///
/// This API needs no Accessibility or Input Monitoring permission, which is why
/// it is used instead of an event tap. Must be used from the main thread.
public final class HotKeyCenter {
    public static let shared = HotKeyCenter()

    private struct Registration {
        let ref: EventHotKeyRef
        let combo: KeyCombo
        let action: () -> Void
    }

    private var registrations: [String: Registration] = [:]
    private var identifiers: [UInt32: String] = [:]
    private var nextID: UInt32 = 1
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x434C5056   // 'CLPV'

    private init() {}

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr else { return status }
            HotKeyCenter.shared.fire(id.id)
            return noErr
        }, 1, &spec, nil, &handler)
    }

    private func fire(_ id: UInt32) {
        guard let name = identifiers[id], let registration = registrations[name] else { return }
        registration.action()
    }

    /// Registers (or replaces) the hot key called `name`.
    public func register(name: String, combo: KeyCombo, action: @escaping () -> Void) throws {
        unregister(name: name)
        installHandlerIfNeeded()
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(combo.keyCode), combo.carbonModifiers,
                                         EventHotKeyID(signature: HotKeyCenter.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            throw status == OSStatus(eventHotKeyExistsErr) ? HotKeyError.alreadyInUse : HotKeyError.failed(status)
        }
        registrations[name] = Registration(ref: ref, combo: combo, action: action)
        identifiers[id] = name
    }

    public func unregister(name: String) {
        guard let registration = registrations.removeValue(forKey: name) else { return }
        UnregisterEventHotKey(registration.ref)
        identifiers = identifiers.filter { $0.value != name }
    }

    public func combo(for name: String) -> KeyCombo? { registrations[name]?.combo }

    /// Temporarily releases all hot keys (while the user records a new shortcut).
    public func suspend() {
        for (_, registration) in registrations { UnregisterEventHotKey(registration.ref) }
    }

    public func resume() {
        let current = registrations
        registrations.removeAll()
        identifiers.removeAll()
        for (name, registration) in current {
            try? register(name: name, combo: registration.combo, action: registration.action)
        }
    }
}
