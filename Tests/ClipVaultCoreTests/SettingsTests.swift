import Foundation
import AppKit
import Combine
import Testing
@testable import ClipVaultCore

@Suite("Key combos and shortcuts")
struct KeyComboTests {
    typealias K = KeyCombo.Key

    @Test func displayStrings() {
        #expect(KeyCombo(keyCode: K.v, modifiers: [.command, .shift]).displayString == "⇧⌘V")
        #expect(KeyCombo(keyCode: K.returnKey, modifiers: []).displayString == "↩")
        #expect(KeyCombo(keyCode: K.space, modifiers: [.control, .option, .shift, .command]).displayString == "⌃⌥⇧⌘Space")
        #expect(KeyCombo(keyCode: K.delete, modifiers: .command).displayString == "⌘⌫")
        #expect(KeyCombo(keyCode: 999, modifiers: .command).displayString == "⌘Key 999")
        #expect(KeyCombo(keyCode: K.v, modifiers: [.command, .shift]).accessibilityDescription == "Shift Command V")
    }

    @Test func digitKeysMapToOneThroughNine() {
        #expect(K.digits.count == 9)
        #expect(K.digits.map { KeyCombo.keyName($0) } == ["1", "2", "3", "4", "5", "6", "7", "8", "9"])
    }

    @Test func codableAndHashable() throws {
        let combo = KeyCombo(keyCode: K.k, modifiers: [.command, .option])
        let decoded = try JSONDecoder().decode(KeyCombo.self, from: JSONEncoder().encode(combo))
        #expect(decoded == combo)
        #expect(Set([combo, decoded, KeyCombo(keyCode: K.k, modifiers: .command)]).count == 2)
    }

    @Test func carbonModifierMapping() {
        // cmdKey = 0x100, shiftKey = 0x200, optionKey = 0x800, controlKey = 0x1000
        #expect(KeyCombo(keyCode: 0, modifiers: .command).carbonModifiers == 0x100)
        #expect(KeyCombo(keyCode: 0, modifiers: [.command, .shift]).carbonModifiers == 0x300)
        #expect(KeyCombo(keyCode: 0, modifiers: [.option, .control]).carbonModifiers == 0x1800)
        #expect(KeyCombo(keyCode: 0, modifiers: []).carbonModifiers == 0)
        let fromFlags = KeyCombo(keyCode: 9, eventFlags: [.command, .shift, .capsLock])
        #expect(fromFlags == KeyCombo(keyCode: 9, modifiers: [.command, .shift]))
    }

    @Test func popupCommandDefaultsAreDistinctAndMatchTheSpec() {
        let combos = PopupCommand.allCases.map(\.defaultCombo)
        #expect(Set(combos).count == combos.count, "two commands share a default shortcut")
        #expect(PopupCommand.copy.defaultCombo == KeyCombo(keyCode: K.returnKey, modifiers: []))
        #expect(PopupCommand.paste.defaultCombo == KeyCombo(keyCode: K.returnKey, modifiers: .command))
        #expect(PopupCommand.favorite.defaultCombo == KeyCombo(keyCode: K.d, modifiers: .command))
        #expect(PopupCommand.pin.defaultCombo == KeyCombo(keyCode: K.p, modifiers: .command))
        #expect(PopupCommand.focusSearch.defaultCombo == KeyCombo(keyCode: K.f, modifiers: .command))
        #expect(PopupCommand.openSettings.defaultCombo == KeyCombo(keyCode: K.comma, modifiers: .command))
        #expect(PopupCommand.allCases.allSatisfy { !$0.displayName.isEmpty })
        for combo in combos { #expect(KeyCombo.systemReserved[combo] == nil, "\(combo.displayString) is reserved by macOS") }
    }
}

@Suite("App settings")
struct AppSettingsTests {
    typealias K = KeyCombo.Key

    @Test func defaults() {
        let scratch = Scratch()
        let s = scratch.settings
        #expect(s.openShortcut == KeyCombo(keyCode: K.v, modifiers: [.command, .shift]))
        #expect(s.toggleMonitoringShortcut == nil)
        #expect(s.historyLimit == 1000)
        #expect(s.retentionDays == 0)
        #expect(s.duplicateHandling == .moveToTop)
        #expect(s.theme == .system)
        #expect(s.defaultAction == .copy)
        #expect(!s.showDockIcon)
        #expect(!s.monitoringPaused)
        #expect(s.sensitiveDetection)
        #expect(s.sensitiveAction == .expire)
        #expect(!s.encryptionEnabled)
        #expect(s.fuzzySearch)
        #expect(s.pollInterval == 0.5)
        #expect(s.excludedBundleIdentifiers == SensitiveDataDetector.defaultExcludedBundleIdentifiers)
        #expect(s.excludedPatterns.isEmpty)
        #expect(AppSettings.historyLimitChoices == [100, 500, 1000, 5000, 10_000, 0])
        #expect(AppSettings.retentionChoices == [1, 7, 30, 90, 0])
    }

    @Test func valuesPersistAcrossInstances() {
        let scratch = Scratch()
        let a = scratch.settings
        a.historyLimit = 5000
        a.retentionDays = 30
        a.theme = .dark
        a.duplicateHandling = .allowDuplicates
        a.sensitiveAction = .skip
        a.density = .compact
        a.previewSize = .large
        a.dateStyle = .iso
        a.pollInterval = 1.0
        a.showDockIcon = true
        a.monitoringPaused = true
        a.excludedBundleIdentifiers = ["com.example.one"]
        a.excludedPatterns = ["^secret"]
        a.openShortcut = KeyCombo(keyCode: K.c, modifiers: [.control, .option])
        a.toggleMonitoringShortcut = KeyCombo(keyCode: K.p, modifiers: [.control, .command])
        a.setCombo(KeyCombo(keyCode: K.s, modifiers: .command), for: .favorite)

        let b = AppSettings(defaults: scratch.defaults)
        #expect(b.historyLimit == 5000)
        #expect(b.retentionDays == 30)
        #expect(b.theme == .dark)
        #expect(b.duplicateHandling == .allowDuplicates)
        #expect(b.sensitiveAction == .skip)
        #expect(b.density == .compact)
        #expect(b.previewSize == .large)
        #expect(b.dateStyle == .iso)
        #expect(b.pollInterval == 1.0)
        #expect(b.showDockIcon)
        #expect(b.monitoringPaused)
        #expect(b.excludedBundleIdentifiers == ["com.example.one"])
        #expect(b.excludedPatterns == ["^secret"])
        #expect(b.openShortcut == KeyCombo(keyCode: K.c, modifiers: [.control, .option]))
        #expect(b.toggleMonitoringShortcut == KeyCombo(keyCode: K.p, modifiers: [.control, .command]))
        #expect(b.combo(for: .favorite) == KeyCombo(keyCode: K.s, modifiers: .command))
        #expect(b.combo(for: .pin) == PopupCommand.pin.defaultCombo)
    }

    @Test func optionalShortcutCanBeCleared() {
        let scratch = Scratch()
        scratch.settings.toggleMonitoringShortcut = KeyCombo(keyCode: K.p, modifiers: [.control, .command])
        scratch.settings.toggleMonitoringShortcut = nil
        #expect(AppSettings(defaults: scratch.defaults).toggleMonitoringShortcut == nil)
        scratch.settings.setCombo(KeyCombo(keyCode: K.s, modifiers: .command), for: .pin)
        scratch.settings.setCombo(nil, for: .pin)
        #expect(scratch.settings.combo(for: .pin) == PopupCommand.pin.defaultCombo)
    }

    @Test func changesArePublished() {
        let scratch = Scratch()
        let s = scratch.settings
        var willChange = 0
        var keys: [String] = []
        let a = s.objectWillChange.sink { willChange += 1 }
        let b = s.didSet.sink { keys.append($0) }
        s.historyLimit = 100
        s.theme = .light
        #expect(willChange == 2)
        #expect(keys == ["historyLimit", "theme"])
        a.cancel(); b.cancel()
    }

    @Test func corruptStoredValuesFallBackToDefaults() {
        let scratch = Scratch()
        scratch.defaults.set("not-a-theme", forKey: "theme")
        scratch.defaults.set("oops", forKey: "historyLimit")
        scratch.defaults.set(Data("garbage".utf8), forKey: "openShortcut")
        #expect(scratch.settings.theme == .system)
        #expect(scratch.settings.historyLimit == 1000)
        #expect(scratch.settings.openShortcut == KeyCombo(keyCode: K.v, modifiers: [.command, .shift]))
    }

    @Test func conflictDetection() {
        let scratch = Scratch()
        let s = scratch.settings
        // Global shortcuts need a real modifier.
        #expect(s.conflict(for: KeyCombo(keyCode: K.v, modifiers: .shift), global: true, ignoring: "openShortcut") == .missingModifier)
        #expect(s.conflict(for: KeyCombo(keyCode: K.v, modifiers: []), global: true, ignoring: "openShortcut") == .missingModifier)
        #expect(s.conflict(for: KeyCombo(keyCode: K.returnKey, modifiers: []), global: false, ignoring: "copy") == nil)
        // macOS-reserved.
        #expect(s.conflict(for: KeyCombo(keyCode: K.space, modifiers: .command), global: true, ignoring: "openShortcut") == .systemReserved("Spotlight"))
        #expect(s.conflict(for: KeyCombo(keyCode: K.v, modifiers: .command), global: false, ignoring: "paste") == .systemReserved("Paste"))
        // The shortcut being edited does not conflict with itself.
        #expect(s.conflict(for: s.openShortcut, global: true, ignoring: "openShortcut") == nil)
        #expect(s.conflict(for: PopupCommand.pin.defaultCombo, global: false, ignoring: "pin") == nil)
        // …but it does conflict with the others.
        #expect(s.conflict(for: s.openShortcut, global: true, ignoring: "toggleMonitoringShortcut") == .usedBy("Open ClipVault"))
        #expect(s.conflict(for: s.openShortcut, global: false, ignoring: "favorite") == .usedBy("Open ClipVault"))
        #expect(s.conflict(for: PopupCommand.pin.defaultCombo, global: false, ignoring: "favorite") == .usedBy(PopupCommand.pin.displayName))
        #expect(s.conflict(for: PopupCommand.pin.defaultCombo, global: true, ignoring: "openShortcut") == .usedBy(PopupCommand.pin.displayName))
        s.toggleMonitoringShortcut = KeyCombo(keyCode: K.p, modifiers: [.control, .option])
        #expect(s.conflict(for: KeyCombo(keyCode: K.p, modifiers: [.control, .option]), global: true, ignoring: "openShortcut") == .usedBy("Pause/resume monitoring"))
        // Overrides are honoured: the old default becomes free, the new one is taken.
        s.setCombo(KeyCombo(keyCode: K.s, modifiers: [.command, .option]), for: .pin)
        #expect(s.conflict(for: PopupCommand.pin.defaultCombo, global: false, ignoring: "favorite") == nil)
        #expect(s.conflict(for: KeyCombo(keyCode: K.s, modifiers: [.command, .option]), global: false, ignoring: "favorite") == .usedBy(PopupCommand.pin.displayName))
        // A free combination.
        #expect(s.conflict(for: KeyCombo(keyCode: K.k, modifiers: [.control, .option, .command]), global: true, ignoring: "openShortcut") == nil)
        #expect(ShortcutConflict.missingModifier.message.isEmpty == false)
    }

    @Test func resetToDefaults() {
        let scratch = Scratch()
        let s = scratch.settings
        s.historyLimit = 100
        s.theme = .dark
        s.monitoringPaused = true
        s.excludedPatterns = ["x"]
        s.openShortcut = KeyCombo(keyCode: K.c, modifiers: [.control, .option])
        s.setCombo(KeyCombo(keyCode: K.s, modifiers: .command), for: .favorite)
        s.encryptionEnabled = true
        var notified: [String] = []
        let sub = s.didSet.sink { notified.append($0) }
        s.resetToDefaults()
        sub.cancel()
        #expect(s.historyLimit == 1000)
        #expect(s.theme == .system)
        #expect(!s.monitoringPaused)
        #expect(s.excludedPatterns.isEmpty)
        #expect(s.openShortcut == KeyCombo(keyCode: K.v, modifiers: [.command, .shift]))
        #expect(s.combo(for: .favorite) == PopupCommand.favorite.defaultCombo)
        #expect(s.encryptionEnabled, "encryption describes the data on disk and is not reset")
        #expect(notified == ["*"])
    }

    @Test func everyResettableKeyIsARealSetting() {
        // Guards against a setting being added without being added to `allKeys`.
        let scratch = Scratch()
        let s = scratch.settings
        s.showDockIcon = true; s.theme = .dark; s.openShortcut = KeyCombo(keyCode: 1, modifiers: .control)
        s.toggleMonitoringShortcut = KeyCombo(keyCode: 2, modifiers: .control); s.defaultAction = .paste
        s.setCombo(KeyCombo(keyCode: 3, modifiers: .control), for: .copy); s.hasCompletedOnboarding = true
        s.historyLimit = 1; s.retentionDays = 1; s.duplicateHandling = .keepPosition; s.automaticCleanup = false
        s.maxItemMegabytes = 1; s.monitoringPaused = true; s.pollInterval = 2; s.captureImages = false
        s.captureFiles = false; s.captureRichText = false; s.excludedBundleIdentifiers = []; s.excludedPatterns = ["x"]
        s.sensitiveDetection = false; s.detectPasswords = false; s.sensitiveAction = .skip; s.sensitiveExpiryMinutes = 1
        s.ignoreConcealed = false; s.density = .compact; s.previewSize = .small; s.showPreviewPane = false
        s.animationsEnabled = false; s.dateStyle = .iso; s.showSourceIcons = false; s.fuzzySearch = false
        s.saveSearchHistory = false; s.searchDebounceMilliseconds = 1; s.rulesEnabled = false
        s.notificationsEnabled = false; s.debugLogging = true; s.secureDelete = true
        let stored = Set(scratch.defaults.persistentDomain(forName: scratch.suite)?.keys.map { $0 } ?? [])
        #expect(stored == Set(AppSettings.allKeys), "allKeys is out of sync with the declared settings")
    }

    @Test func pathsResolution() throws {
        let scratch = Scratch()
        // CLIPVAULT_HOME may be set by a developer; only assert the UserDefaults branch when it is not.
        if (ProcessInfo.processInfo.environment["CLIPVAULT_HOME"] ?? "").isEmpty {
            #expect(AppPaths.resolve(defaults: scratch.defaults).root == AppPaths.defaultRoot)
            scratch.defaults.set(scratch.dir.path, forKey: AppPaths.dataDirectoryKey)
            #expect(AppPaths.resolve(defaults: scratch.defaults).root.path == scratch.dir.path)
        }
        let paths = AppPaths(root: scratch.dir.appendingPathComponent("vault"))
        try paths.prepare()
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: paths.blobs.path, isDirectory: &isDir) && isDir.boolValue)
        #expect(paths.database.lastPathComponent == "clipvault.sqlite")
        let perms = try FileManager.default.attributesOfItem(atPath: paths.root.path)[.posixPermissions] as? Int
        #expect(perms == 0o700)
    }
}
