import Foundation
import Combine

public enum AppTheme: String, CaseIterable, Codable, Sendable {
    case system, light, dark
    public var displayName: String { rawValue.capitalized }
}

public enum DefaultAction: String, CaseIterable, Codable, Sendable {
    case copy, paste
    public var displayName: String { self == .copy ? "Copy to clipboard" : "Paste into the active app" }
}

public enum SensitiveAction: String, CaseIterable, Codable, Sendable {
    case expire, flagOnly, skip
    public var displayName: String {
        switch self {
        case .expire: return "Save, hide in lists, delete after a delay"
        case .flagOnly: return "Save and hide in lists"
        case .skip: return "Do not save"
        }
    }
}

public enum LayoutDensity: String, CaseIterable, Codable, Sendable {
    case compact, comfortable
    public var displayName: String { rawValue.capitalized }
}

public enum PreviewSize: String, CaseIterable, Codable, Sendable {
    case small, medium, large
    public var displayName: String { rawValue.capitalized }
    public var width: Double {
        switch self {
        case .small: return 260
        case .medium: return 340
        case .large: return 440
        }
    }
}

public enum DateStyle: String, CaseIterable, Codable, Sendable {
    case relative, absolute, iso
    public var displayName: String {
        switch self {
        case .relative: return "Relative (5 min ago)"
        case .absolute: return "Date and time"
        case .iso: return "ISO 8601"
        }
    }
}

/// A UserDefaults-backed setting that publishes changes through its owning `AppSettings`.
@propertyWrapper
public struct Setting<Value> {
    let key: String
    let defaultValue: Value
    let read: (UserDefaults, String) -> Value?
    let write: (UserDefaults, String, Value) -> Void

    @available(*, unavailable, message: "Setting can only be used inside AppSettings")
    public var wrappedValue: Value {
        get { fatalError() }
        set { fatalError() }
    }

    public static subscript(
        _enclosingInstance instance: AppSettings,
        wrapped wrappedKeyPath: ReferenceWritableKeyPath<AppSettings, Value>,
        storage storageKeyPath: ReferenceWritableKeyPath<AppSettings, Setting<Value>>
    ) -> Value {
        get {
            let s = instance[keyPath: storageKeyPath]
            return s.read(instance.defaults, s.key) ?? s.defaultValue
        }
        set {
            let s = instance[keyPath: storageKeyPath]
            instance.objectWillChange.send()
            s.write(instance.defaults, s.key, newValue)
            instance.didSet.send(s.key)
        }
    }
}

extension Setting where Value == Bool {
    init(_ key: String, _ value: Bool) {
        self.init(key: key, defaultValue: value, read: { $0.object(forKey: $1) as? Bool }, write: { $0.set($2, forKey: $1) })
    }
}
extension Setting where Value == Int {
    init(_ key: String, _ value: Int) {
        self.init(key: key, defaultValue: value, read: { $0.object(forKey: $1) as? Int }, write: { $0.set($2, forKey: $1) })
    }
}
extension Setting where Value == Double {
    init(_ key: String, _ value: Double) {
        self.init(key: key, defaultValue: value, read: { $0.object(forKey: $1) as? Double }, write: { $0.set($2, forKey: $1) })
    }
}
extension Setting where Value == [String] {
    init(_ key: String, _ value: [String]) {
        self.init(key: key, defaultValue: value, read: { $0.stringArray(forKey: $1) }, write: { $0.set($2, forKey: $1) })
    }
}
extension Setting where Value: RawRepresentable, Value.RawValue == String {
    init(_ key: String, _ value: Value) {
        self.init(key: key, defaultValue: value,
                  read: { $0.string(forKey: $1).flatMap(Value.init(rawValue:)) },
                  write: { $0.set($2.rawValue, forKey: $1) })
    }
}
extension Setting where Value: Codable {
    init(json key: String, _ value: Value) {
        self.init(key: key, defaultValue: value,
                  read: { $0.data(forKey: $1).flatMap { try? JSONDecoder().decode(Value.self, from: $0) } },
                  write: { $0.set(try? JSONEncoder().encode($2), forKey: $1) })
    }
}

/// All user preferences. Reads go straight to `UserDefaults`, so values persist immediately.
public final class AppSettings: ObservableObject {
    public let defaults: UserDefaults
    /// Emits the key of each setting after it changes.
    public let didSet = PassthroughSubject<String, Never>()

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    // General
    @Setting("showDockIcon", false) public var showDockIcon: Bool
    @Setting("theme", AppTheme.system) public var theme: AppTheme
    @Setting(json: "openShortcut", KeyCombo(keyCode: KeyCombo.Key.v, modifiers: [.command, .shift])) public var openShortcut: KeyCombo
    @Setting(json: "toggleMonitoringShortcut", nil) public var toggleMonitoringShortcut: KeyCombo?
    @Setting("defaultAction", DefaultAction.copy) public var defaultAction: DefaultAction
    @Setting(json: "popupShortcuts", [:]) public var popupShortcutOverrides: [String: KeyCombo]
    @Setting("hasCompletedOnboarding", false) public var hasCompletedOnboarding: Bool

    // History
    /// 0 means unlimited.
    @Setting("historyLimit", 1000) public var historyLimit: Int
    /// 0 means forever.
    @Setting("retentionDays", 0) public var retentionDays: Int
    @Setting("duplicateHandling", DuplicateHandling.moveToTop) public var duplicateHandling: DuplicateHandling
    @Setting("automaticCleanup", true) public var automaticCleanup: Bool
    /// Clipboard payloads larger than this many megabytes are not stored.
    @Setting("maxItemMegabytes", 64) public var maxItemMegabytes: Int

    // Capture
    @Setting("monitoringPaused", false) public var monitoringPaused: Bool
    @Setting("pollInterval", 0.5) public var pollInterval: Double
    @Setting("captureImages", true) public var captureImages: Bool
    @Setting("captureFiles", true) public var captureFiles: Bool
    @Setting("captureRichText", true) public var captureRichText: Bool

    // Privacy
    @Setting("excludedBundleIdentifiers", SensitiveDataDetector.defaultExcludedBundleIdentifiers) public var excludedBundleIdentifiers: [String]
    @Setting("excludedPatterns", []) public var excludedPatterns: [String]
    @Setting("sensitiveDetection", true) public var sensitiveDetection: Bool
    @Setting("detectPasswords", true) public var detectPasswords: Bool
    @Setting("sensitiveAction", SensitiveAction.expire) public var sensitiveAction: SensitiveAction
    @Setting("sensitiveExpiryMinutes", 10) public var sensitiveExpiryMinutes: Int
    /// Honour the nspasteboard.org "concealed"/"transient" markers set by password managers.
    @Setting("ignoreConcealed", true) public var ignoreConcealed: Bool
    @Setting("encryptionEnabled", false) public var encryptionEnabled: Bool

    // Appearance
    @Setting("density", LayoutDensity.comfortable) public var density: LayoutDensity
    @Setting("previewSize", PreviewSize.medium) public var previewSize: PreviewSize
    @Setting("showPreviewPane", true) public var showPreviewPane: Bool
    @Setting("animationsEnabled", true) public var animationsEnabled: Bool
    @Setting("dateStyle", DateStyle.relative) public var dateStyle: DateStyle
    @Setting("showSourceIcons", true) public var showSourceIcons: Bool

    // Search
    @Setting("fuzzySearch", true) public var fuzzySearch: Bool
    @Setting("saveSearchHistory", true) public var saveSearchHistory: Bool
    @Setting("searchDebounceMilliseconds", 60) public var searchDebounceMilliseconds: Int

    // Automation
    @Setting("rulesEnabled", true) public var rulesEnabled: Bool
    @Setting("notificationsEnabled", true) public var notificationsEnabled: Bool

    // Advanced
    @Setting("debugLogging", false) public var debugLogging: Bool
    @Setting("secureDelete", false) public var secureDelete: Bool

    // MARK: Shortcuts

    public func combo(for command: PopupCommand) -> KeyCombo {
        popupShortcutOverrides[command.rawValue] ?? command.defaultCombo
    }

    public func setCombo(_ combo: KeyCombo?, for command: PopupCommand) {
        var overrides = popupShortcutOverrides
        overrides[command.rawValue] = combo
        popupShortcutOverrides = overrides
    }

    /// Checks `combo` against macOS-reserved shortcuts and ClipVault's own.
    /// `ignoring` names the shortcut being edited, so it does not conflict with itself.
    public func conflict(for combo: KeyCombo, global: Bool, ignoring: String) -> ShortcutConflict? {
        if global, combo.modifiers.isDisjoint(with: [.command, .control, .option]) { return .missingModifier }
        if let reserved = KeyCombo.systemReserved[combo] { return .systemReserved(reserved) }
        if ignoring != "openShortcut", openShortcut == combo { return .usedBy("Open ClipVault") }
        if ignoring != "toggleMonitoringShortcut", toggleMonitoringShortcut == combo { return .usedBy("Pause/resume monitoring") }
        for command in PopupCommand.allCases where command.rawValue != ignoring && self.combo(for: command) == combo {
            // A global shortcut wins over a popup shortcut everywhere, so both directions conflict.
            return .usedBy(command.displayName)
        }
        return nil
    }

    // MARK: Reset

    public static let allKeys = [
        "showDockIcon", "theme", "openShortcut", "toggleMonitoringShortcut", "defaultAction", "popupShortcuts",
        "hasCompletedOnboarding", "historyLimit", "retentionDays", "duplicateHandling", "automaticCleanup",
        "maxItemMegabytes", "monitoringPaused", "pollInterval", "captureImages", "captureFiles", "captureRichText",
        "excludedBundleIdentifiers", "excludedPatterns", "sensitiveDetection", "detectPasswords", "sensitiveAction",
        "sensitiveExpiryMinutes", "ignoreConcealed", "density", "previewSize", "showPreviewPane", "animationsEnabled",
        "dateStyle", "showSourceIcons", "fuzzySearch", "saveSearchHistory", "searchDebounceMilliseconds",
        "rulesEnabled", "notificationsEnabled", "debugLogging", "secureDelete",
    ]

    /// Restores defaults. Encryption state is kept, because it describes the data on disk.
    public func resetToDefaults() {
        objectWillChange.send()
        for key in AppSettings.allKeys { defaults.removeObject(forKey: key) }
        didSet.send("*")
    }

    public static let historyLimitChoices = [100, 500, 1000, 5000, 10_000, 0]
    public static let retentionChoices = [1, 7, 30, 90, 0]
}

/// Where ClipVault keeps its data on disk.
public struct AppPaths: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public var database: URL { root.appendingPathComponent("clipvault.sqlite") }
    public var blobs: URL { root.appendingPathComponent("blobs", isDirectory: true) }

    public static let dataDirectoryKey = "dataDirectory"

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ClipVault", isDirectory: true)
    }

    /// Resolution order: `CLIPVAULT_HOME` (development/testing), the user's chosen folder, the default.
    public static func resolve(defaults: UserDefaults = .standard) -> AppPaths {
        if let override = ProcessInfo.processInfo.environment["CLIPVAULT_HOME"], !override.isEmpty {
            return AppPaths(root: URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true))
        }
        if let custom = defaults.string(forKey: dataDirectoryKey), !custom.isEmpty {
            return AppPaths(root: URL(fileURLWithPath: custom, isDirectory: true))
        }
        return AppPaths(root: defaultRoot)
    }

    public func prepare() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
    }
}
