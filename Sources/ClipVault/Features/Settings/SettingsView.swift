import SwiftUI
import AppKit
import ClipVaultCore

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, history, privacy, appearance, search, shortcuts, automation, storage, advanced

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .history: return "clock.arrow.circlepath"
        case .privacy: return "hand.raised"
        case .appearance: return "paintbrush"
        case .search: return "magnifyingglass"
        case .shortcuts: return "keyboard"
        case .automation: return "wand.and.stars"
        case .storage: return "internaldrive"
        case .advanced: return "wrench.and.screwdriver"
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var tab: SettingsTab = .general
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let navigation = SettingsNavigation()

    init(coordinator: AppCoordinator) {
        let root = SettingsView()
            .environmentObject(coordinator)
            .environmentObject(coordinator.settings)
            .environmentObject(coordinator.history)
            .environmentObject(navigation)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: true)
        super.init()
        window.title = "ClipVault Settings"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: root)
        window.setContentSize(NSSize(width: 760, height: 560))
        window.minSize = NSSize(width: 700, height: 460)
        window.center()
        window.delegate = self
    }

    var snapshotView: NSView? { window.contentView }

    func show(tab: SettingsTab?) {
        if let tab { navigation.tab = tab }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var navigation: SettingsNavigation

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsTab.allCases) { tab in
                    Button { navigation.tab = tab } label: {
                        HStack(spacing: 8) {
                            Image(systemName: tab.symbol).frame(width: 18).foregroundStyle(navigation.tab == tab ? Color.white : Color.accentColor)
                            Text(tab.title).font(.system(size: 13))
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .foregroundStyle(navigation.tab == tab ? Color.white : Color.primary)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(navigation.tab == tab ? Color.accentColor : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(navigation.tab == tab ? [.isButton, .isSelected] : .isButton)
                }
                Spacer()
                Text("ClipVault \(AppInfo.version)").font(.system(size: 10.5)).foregroundStyle(Theme.tertiaryText).padding(.horizontal, 8)
            }
            .padding(.horizontal, 10)
            .padding(.top, 40)
            .padding(.bottom, 12)
            .frame(width: 180)
            .background(Color.primary.opacity(0.035))
            Divider()
            Group {
                switch navigation.tab {
                case .general: GeneralSettings()
                case .history: HistorySettings()
                case .privacy: PrivacySettings()
                case .appearance: AppearanceSettings()
                case .search: SearchSettings()
                case .shortcuts: ShortcutSettings()
                case .automation: AutomationSettings()
                case .storage: StorageSettings()
                case .advanced: AdvancedSettings()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 700, minHeight: 460)
    }
}

/// A grouped form page with the standard padding.
struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .padding(.top, 18)
    }
}

struct SettingsNote: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: General

struct GeneralSettings: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var settings: AppSettings
    @LocalState private var launchAtLogin = LaunchAtLogin.isEnabled
    @LocalState private var accessibilityGranted = PasteService.hasAccessibilityPermission

    var body: some View {
        SettingsPage {
            Section("Startup") {
                Toggle("Launch at login", isOn: Binding(get: { launchAtLogin }, set: { value in
                    do {
                        try LaunchAtLogin.set(value)
                        launchAtLogin = LaunchAtLogin.isEnabled
                    } catch {
                        coordinator.alert(title: "Could not change the login item", message: error.localizedDescription, style: .warning)
                    }
                }))
                .disabled(!LaunchAtLogin.isAvailable)
                if !LaunchAtLogin.isAvailable {
                    SettingsNote(text: "Available when ClipVault runs from an app bundle (build it with scripts/build.sh).")
                }
                Toggle("Show Dock icon", isOn: $settings.showDockIcon)
            }
            Section("Shortcut") {
                LabeledContent("Open ClipVault") {
                    ShortcutRecorder(combo: settings.openShortcut,
                                     validate: { settings.conflict(for: $0, global: true, ignoring: "openShortcut") },
                                     onChange: { if let combo = $0 { settings.openShortcut = combo } })
                }
                if let problem = coordinator.hotKeyProblem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 11.5)).foregroundStyle(.orange)
                }
            }
            Section("Behavior") {
                Picker("Pressing ↩ on an item", selection: $settings.defaultAction) {
                    ForEach(DefaultAction.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                SettingsNote(text: "\(settings.combo(for: .paste).displayString) always does the other one.")
                Picker("Theme", selection: $settings.theme) {
                    ForEach(AppTheme.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            }
            Section("Pasting into other apps") {
                LabeledContent("Accessibility permission") {
                    HStack(spacing: 8) {
                        Label(accessibilityGranted ? "Granted" : "Not granted",
                              systemImage: accessibilityGranted ? "checkmark.circle.fill" : "xmark.circle")
                            .foregroundStyle(accessibilityGranted ? .green : Theme.secondaryText)
                        if !accessibilityGranted {
                            Button("Grant…") {
                                PasteService.requestAccessibilityPermission()
                                PasteService.openAccessibilitySettings()
                            }
                        }
                    }
                }
                SettingsNote(text: "Needed only for “Paste”, which sends ⌘V to the app you were using. Copying works without it. ClipVault never asks for this on its own: turn it on in System Settings › Privacy & Security › Accessibility.")
            }
        }
        .onReceive(Timer.publish(every: 2, tolerance: 1, on: .main, in: .common).autoconnect()) { _ in
            accessibilityGranted = PasteService.hasAccessibilityPermission
        }
    }
}

// MARK: History

struct HistorySettings: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        SettingsPage {
            Section("Limits") {
                Picker("Maximum entries", selection: $settings.historyLimit) {
                    ForEach(AppSettings.historyLimitChoices, id: \.self) { n in
                        Text(n == 0 ? "Unlimited" : n.formatted()).tag(n)
                    }
                }
                Picker("Keep entries for", selection: $settings.retentionDays) {
                    ForEach(AppSettings.retentionChoices, id: \.self) { d in
                        Text(d == 0 ? "Forever" : (d == 1 ? "1 day" : "\(d) days")).tag(d)
                    }
                }
                Toggle("Clean up automatically", isOn: $settings.automaticCleanup)
                SettingsNote(text: "Pinned items, favorites and items in a collection are never removed by these limits. With automatic cleanup off, nothing is removed until you choose Clean Up Now.")
                Button("Clean Up Now") {
                    let removed = (try? coordinator.store.cleanup(maxItems: settings.historyLimit, retentionDays: settings.retentionDays)) ?? 0
                    coordinator.alert(title: "Cleanup complete", message: removed == 0 ? "Nothing needed to be removed." : "\(removed) item\(removed == 1 ? " was" : "s were") removed.")
                }
            }
            Section("Duplicates") {
                Picker("When you copy something again", selection: $settings.duplicateHandling) {
                    ForEach(DuplicateHandling.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            }
            Section("What to capture") {
                Toggle("Images", isOn: $settings.captureImages)
                Toggle("Files and folders", isOn: $settings.captureFiles)
                Toggle("Rich text and HTML formatting", isOn: $settings.captureRichText)
                Stepper(value: $settings.maxItemMegabytes, in: 1...512, step: settings.maxItemMegabytes >= 64 ? 32 : 8) {
                    LabeledContent("Largest item to save", value: "\(settings.maxItemMegabytes) MB")
                }
                Picker("Check the clipboard every", selection: $settings.pollInterval) {
                    Text("0.25 seconds").tag(0.25)
                    Text("0.5 seconds").tag(0.5)
                    Text("1 second").tag(1.0)
                    Text("2 seconds").tag(2.0)
                }
                SettingsNote(text: "macOS does not notify apps of clipboard changes, so ClipVault checks a change counter. Longer intervals use slightly less energy but can miss a copy that is replaced quickly.")
            }
        }
    }
}

// MARK: Appearance

struct AppearanceSettings: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        SettingsPage {
            Section("Theme") {
                Picker("Appearance", selection: $settings.theme) {
                    ForEach(AppTheme.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section("Layout") {
                Picker("Density", selection: $settings.density) {
                    ForEach(LayoutDensity.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Show preview pane", isOn: $settings.showPreviewPane)
                Picker("Preview size", selection: $settings.previewSize) {
                    ForEach(PreviewSize.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .disabled(!settings.showPreviewPane)
                Toggle("Show source app icons", isOn: $settings.showSourceIcons)
            }
            Section("Details") {
                Picker("Date format", selection: $settings.dateStyle) {
                    ForEach(DateStyle.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                Toggle("Animations", isOn: $settings.animationsEnabled)
            }
        }
    }
}

// MARK: Search

struct SearchSettings: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var history: HistoryViewModel

    var body: some View {
        SettingsPage {
            Section("Behavior") {
                Picker("Search", selection: $settings.searchDebounceMilliseconds) {
                    Text("Instantly while typing").tag(0)
                    Text("After a brief pause (default)").tag(60)
                    Text("After a longer pause").tag(200)
                }
                Toggle("Fuzzy matching", isOn: $settings.fuzzySearch)
                SettingsNote(text: "When few exact matches are found, also show entries that contain your letters in order (“gtst” finds “git status”).")
            }
            Section("History") {
                Toggle("Remember recent searches", isOn: $settings.saveSearchHistory)
                Button("Clear Recent Searches") { history.clearSearchHistory() }
            }
            Section("Index") {
                LabeledContent("Indexed entries", value: coordinator.store.cipher == nil ? coordinator.store.count().formatted() : "None (encrypted)")
                Button("Rebuild Search Index") {
                    do {
                        try coordinator.store.rebuildSearchIndex()
                        coordinator.alert(title: "Search index rebuilt", message: "The index now matches your history.")
                    } catch {
                        coordinator.alert(title: "Could not rebuild the index", message: error.localizedDescription, style: .warning)
                    }
                }
                .disabled(coordinator.store.cipher != nil)
                SettingsNote(text: coordinator.store.cipher == nil
                    ? "Search uses an SQLite FTS5 trigram index that is updated as items are added and removed."
                    : "Encrypted history has no plaintext index. Search decrypts and scans entries instead, which is slower on very large histories.")
            }
            Section("Filters") {
                SettingsNote(text: "type:image · app:Terminal · is:pinned · is:favorite · tag:work · collection:dev · lang:swift · before:2026-12-01 · after:7d · on:today\nCombine them with words, and prefix with a minus to exclude: type:text -app:Slack error")
            }
        }
    }
}

// MARK: Shortcuts

struct ShortcutSettings: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        SettingsPage {
            Section("Global") {
                LabeledContent("Open ClipVault") {
                    ShortcutRecorder(combo: settings.openShortcut,
                                     validate: { settings.conflict(for: $0, global: true, ignoring: "openShortcut") },
                                     onChange: { if let combo = $0 { settings.openShortcut = combo } })
                }
                LabeledContent("Pause / resume monitoring") {
                    ShortcutRecorder(combo: settings.toggleMonitoringShortcut, allowsClearing: true,
                                     validate: { settings.conflict(for: $0, global: true, ignoring: "toggleMonitoringShortcut") },
                                     onChange: { settings.toggleMonitoringShortcut = $0 })
                }
                if let problem = coordinator.hotKeyProblem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 11.5)).foregroundStyle(.orange)
                }
                SettingsNote(text: "Click a shortcut, then press the new combination. Esc cancels; ⌫ clears an optional shortcut.")
            }
            Section("In the clipboard popup") {
                ForEach(PopupCommand.allCases, id: \.self) { command in
                    LabeledContent(label(for: command)) {
                        ShortcutRecorder(combo: settings.combo(for: command),
                                         validate: { settings.conflict(for: $0, global: false, ignoring: command.rawValue) },
                                         onChange: { settings.setCombo($0, for: command) })
                    }
                }
                Button("Restore Default Shortcuts") { settings.popupShortcutOverrides = [:] }
                    .disabled(settings.popupShortcutOverrides.isEmpty)
            }
            Section("Always available") {
                SettingsNote(text: "↑ ↓ move · ⇧↑ ⇧↓ extend the selection · ⇥ switch section · ⌘1–⌘9 use an item by position · ⌫ delete when the search is empty · ⎋ clear the search, then close")
            }
        }
    }

    private func label(for command: PopupCommand) -> String {
        switch command {
        case .copy: return settings.defaultAction == .paste ? "Paste selected (default action)" : "Copy selected (default action)"
        case .paste: return settings.defaultAction == .paste ? "Copy selected" : "Paste selected"
        default: return command.displayName
        }
    }
}
