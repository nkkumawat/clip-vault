import Foundation

/// A key plus modifiers, independent of AppKit/Carbon representations.
public struct KeyCombo: Codable, Equatable, Hashable, Sendable {
    public struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1 << 0)
        public static let shift = Modifiers(rawValue: 1 << 1)
        public static let option = Modifiers(rawValue: 1 << 2)
        public static let control = Modifiers(rawValue: 1 << 3)
    }

    public var keyCode: UInt16
    public var modifiers: Modifiers

    public init(keyCode: UInt16, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var displayString: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s + KeyCombo.keyName(keyCode)
    }

    /// Spoken form for VoiceOver.
    public var accessibilityDescription: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("Control") }
        if modifiers.contains(.option) { parts.append("Option") }
        if modifiers.contains(.shift) { parts.append("Shift") }
        if modifiers.contains(.command) { parts.append("Command") }
        parts.append(KeyCombo.keyName(keyCode))
        return parts.joined(separator: " ")
    }

    // Virtual key codes (ANSI layout positions).
    public enum Key {
        public static let a: UInt16 = 0, s: UInt16 = 1, d: UInt16 = 2, f: UInt16 = 3, c: UInt16 = 8, v: UInt16 = 9
        public static let p: UInt16 = 35, k: UInt16 = 40, comma: UInt16 = 43, slash: UInt16 = 44
        public static let returnKey: UInt16 = 36, tab: UInt16 = 48, space: UInt16 = 49, delete: UInt16 = 51
        public static let escape: UInt16 = 53, forwardDelete: UInt16 = 117
        public static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
        public static let keypadEnter: UInt16 = 76, home: UInt16 = 115, end: UInt16 = 119, pageUp: UInt16 = 116, pageDown: UInt16 = 121
        public static let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]   // 1…9
    }

    private static let names: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W",
        14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩", 37: "L",
        38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space",
        50: "`", 51: "⌫", 53: "⎋", 76: "⌤", 96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11",
        105: "F13", 107: "F14", 109: "F10", 111: "F12", 113: "F15", 115: "↖", 116: "⇞", 117: "⌦", 118: "F4", 119: "↘",
        120: "F2", 121: "⇟", 122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑",
    ]

    public static func keyName(_ keyCode: UInt16) -> String { names[keyCode] ?? "Key \(keyCode)" }

    /// Shortcuts macOS reserves system-wide. Registering these would be unreliable or hostile.
    public static let systemReserved: [KeyCombo: String] = [
        KeyCombo(keyCode: Key.space, modifiers: .command): "Spotlight",
        KeyCombo(keyCode: Key.tab, modifiers: .command): "App Switcher",
        KeyCombo(keyCode: 12, modifiers: .command): "Quit",
        KeyCombo(keyCode: 13, modifiers: .command): "Close Window",
        KeyCombo(keyCode: 4, modifiers: .command): "Hide App",
        KeyCombo(keyCode: Key.c, modifiers: .command): "Copy",
        KeyCombo(keyCode: Key.v, modifiers: .command): "Paste",
        KeyCombo(keyCode: 7, modifiers: .command): "Cut",
        KeyCombo(keyCode: 6, modifiers: .command): "Undo",
        KeyCombo(keyCode: Key.a, modifiers: .command): "Select All",
        KeyCombo(keyCode: 20, modifiers: [.command, .shift]): "Screenshot",
        KeyCombo(keyCode: 21, modifiers: [.command, .shift]): "Screenshot",
        KeyCombo(keyCode: 23, modifiers: [.command, .shift]): "Screenshot",
        KeyCombo(keyCode: Key.space, modifiers: [.command, .control]): "Emoji & Symbols",
        KeyCombo(keyCode: 12, modifiers: [.command, .control]): "Lock Screen",
        KeyCombo(keyCode: Key.escape, modifiers: [.command, .option]): "Force Quit",
    ]
}

/// Commands available inside the clipboard popup. Each has a customizable shortcut.
public enum PopupCommand: String, CaseIterable, Codable, Sendable {
    case copy, paste, pastePlainText, favorite, pin, delete, focusSearch, showActions, selectAll, openSettings, showHelp

    public var displayName: String {
        switch self {
        case .copy: return "Copy selected"
        case .paste: return "Paste selected"
        case .pastePlainText: return "Paste as plain text"
        case .favorite: return "Toggle favorite"
        case .pin: return "Toggle pin"
        case .delete: return "Delete selected"
        case .focusSearch: return "Search"
        case .showActions: return "Show actions"
        case .selectAll: return "Select all"
        case .openSettings: return "Open settings"
        case .showHelp: return "Shortcut help"
        }
    }

    public var defaultCombo: KeyCombo {
        typealias K = KeyCombo.Key
        switch self {
        case .copy: return KeyCombo(keyCode: K.returnKey, modifiers: [])
        case .paste: return KeyCombo(keyCode: K.returnKey, modifiers: .command)
        case .pastePlainText: return KeyCombo(keyCode: K.returnKey, modifiers: [.command, .shift])
        case .favorite: return KeyCombo(keyCode: K.d, modifiers: .command)
        case .pin: return KeyCombo(keyCode: K.p, modifiers: .command)
        case .delete: return KeyCombo(keyCode: K.delete, modifiers: .command)
        case .focusSearch: return KeyCombo(keyCode: K.f, modifiers: .command)
        case .showActions: return KeyCombo(keyCode: K.k, modifiers: .command)
        case .selectAll: return KeyCombo(keyCode: K.a, modifiers: [.command, .shift])
        case .openSettings: return KeyCombo(keyCode: K.comma, modifiers: .command)
        case .showHelp: return KeyCombo(keyCode: K.slash, modifiers: .command)
        }
    }
}

public enum ShortcutConflict: Equatable, Sendable {
    case systemReserved(String)
    case usedBy(String)
    case missingModifier

    public var message: String {
        switch self {
        case .systemReserved(let name): return "Reserved by macOS for \(name)."
        case .usedBy(let name): return "Already used for “\(name)”."
        case .missingModifier: return "A global shortcut needs ⌘, ⌃ or ⌥."
        }
    }
}
