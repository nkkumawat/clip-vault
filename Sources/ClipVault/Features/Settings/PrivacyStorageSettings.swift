import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ClipVaultCore

// MARK: Privacy

struct PrivacySettings: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var settings: AppSettings
    @LocalState private var newPattern = ""
    @LocalState private var patternProblem: String?

    var body: some View {
        SettingsPage {
            Section("Monitoring") {
                Toggle("Pause clipboard monitoring", isOn: $settings.monitoringPaused)
                SettingsNote(text: "While paused nothing is recorded, including whatever is on the clipboard when you resume. The menu bar icon shows a slash while paused.")
            }
            Section("Sensitive content") {
                Toggle("Detect sensitive content", isOn: $settings.sensitiveDetection)
                Group {
                    Picker("When detected", selection: $settings.sensitiveAction) {
                        ForEach(SensitiveAction.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    if settings.sensitiveAction == .expire {
                        Stepper(value: $settings.sensitiveExpiryMinutes, in: 1...1440) {
                            LabeledContent("Delete after", value: "\(settings.sensitiveExpiryMinutes) minute\(settings.sensitiveExpiryMinutes == 1 ? "" : "s")")
                        }
                    }
                    Toggle("Also flag text that looks like a password", isOn: $settings.detectPasswords)
                }
                .disabled(!settings.sensitiveDetection)
                Toggle("Skip content that apps mark as private", isOn: $settings.ignoreConcealed)
                SettingsNote(text: "Detects private keys, JWTs, common API key and token formats, and card-like numbers. Password detection is a guess from the text’s shape, so those entries are only hidden in lists, never auto-deleted or dropped.\n\nDetection is best effort: it can miss secrets and flag harmless text. For anything critical, pause monitoring or exclude the app.")
            }
            Section("Encryption") {
                Toggle("Encrypt history on this Mac", isOn: Binding(get: { settings.encryptionEnabled }, set: { enabled in
                    let message = enabled
                        ? "Item text and stored files will be encrypted with a key kept in your macOS Keychain. Search becomes slower on very large histories because there is no plaintext index.\n\nIf the Keychain item is lost, the history cannot be recovered."
                        : "Item text and stored files will be written back in readable form and the key removed from your Keychain."
                    if coordinator.confirm(title: enabled ? "Turn on encryption?" : "Turn off encryption?", message: message, action: enabled ? "Encrypt" : "Decrypt") {
                        coordinator.setEncryption(enabled)
                    }
                }))
                .disabled(coordinator.isBusy || coordinator.encryptionLocked)
                if coordinator.isBusy {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Working…").foregroundStyle(Theme.secondaryText) }
                }
                SettingsNote(text: "AES-256-GCM, key in the Keychain. Encrypted: item text, images, rich text and other stored data. Not encrypted: dates, source app names, content types, sizes, and tag and collection names.")
            }
            Section("Excluded applications") {
                ForEach(settings.excludedBundleIdentifiers, id: \.self) { bundle in
                    HStack(spacing: 8) {
                        AppIconView(bundleIdentifier: bundle, size: 18)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(appName(bundle)).font(.system(size: 12.5))
                            Text(bundle).font(.system(size: 10.5)).foregroundStyle(Theme.tertiaryText)
                        }
                        Spacer()
                        Button { settings.excludedBundleIdentifiers.removeAll { $0 == bundle } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.secondaryText)
                            .accessibilityLabel("Stop excluding \(appName(bundle))")
                    }
                }
                HStack {
                    Menu("Add Running App") {
                        ForEach(runningApps, id: \.bundle) { app in
                            Button(app.name) { addExcluded(app.bundle) }
                        }
                    }
                    .fixedSize()
                    Button("Choose App…", action: chooseApp)
                    Spacer()
                    Button("Restore Defaults") { settings.excludedBundleIdentifiers = SensitiveDataDetector.defaultExcludedBundleIdentifiers }
                }
                SettingsNote(text: "Nothing copied while one of these apps is frontmost is saved. Password managers are excluded by default; add your banking apps here.")
            }
            Section("Excluded patterns") {
                ForEach(settings.excludedPatterns, id: \.self) { pattern in
                    HStack {
                        Text(pattern).font(Theme.mono(11.5)).lineLimit(1)
                        Spacer()
                        Button { settings.excludedPatterns.removeAll { $0 == pattern } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.secondaryText)
                            .accessibilityLabel("Remove pattern")
                    }
                }
                HStack {
                    TextField("Regular expression", text: $newPattern).font(Theme.mono(12)).onSubmit(addPattern)
                    Button("Add", action: addPattern).disabled(newPattern.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let patternProblem { Text(patternProblem).font(.system(size: 11)).foregroundStyle(.red) }
                SettingsNote(text: "Text matching any of these is never saved.")
            }
            Section("Network") {
                SettingsNote(text: "ClipVault makes no network connections. Your clipboard is stored only on this Mac and is never sent anywhere.")
            }
        }
    }

    private var runningApps: [(name: String, bundle: String)] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app in
                guard let bundle = app.bundleIdentifier, bundle != Bundle.main.bundleIdentifier,
                      !settings.excludedBundleIdentifiers.contains(bundle) else { return nil }
                return (app.localizedName ?? bundle, bundle)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func appName(_ bundle: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return bundle.components(separatedBy: ".").last ?? bundle }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private func addExcluded(_ bundle: String) {
        if !settings.excludedBundleIdentifiers.contains(bundle) { settings.excludedBundleIdentifiers.append(bundle) }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url {
            if let bundle = Bundle(url: url)?.bundleIdentifier {
                addExcluded(bundle)
            } else {
                coordinator.alert(title: "Not an application", message: "That item has no bundle identifier.", style: .warning)
            }
        }
    }

    private func addPattern() {
        let pattern = newPattern.trimmingCharacters(in: .whitespaces)
        guard !pattern.isEmpty else { return }
        do {
            _ = try NSRegularExpression(pattern: pattern)
            if !settings.excludedPatterns.contains(pattern) { settings.excludedPatterns.append(pattern) }
            newPattern = ""
            patternProblem = nil
        } catch {
            patternProblem = "That is not a valid regular expression."
        }
    }
}

// MARK: Storage

struct StorageSettings: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var settings: AppSettings
    @LocalState private var usage: StorageUsage?
    @LocalState private var separateFiles = false
    @LocalState private var includeSensitive = false

    var body: some View {
        SettingsPage {
            Section("Location") {
                LabeledContent("Data folder") {
                    Text(coordinator.paths.root.path).font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([coordinator.paths.root]) }
                    Button("Change…") { coordinator.chooseDataDirectory() }
                    if settings.defaults.string(forKey: AppPaths.dataDirectoryKey) != nil {
                        Button("Use Default") { coordinator.resetDataDirectory() }
                    }
                }
            }
            Section("Usage") {
                if let usage {
                    LabeledContent("Items", value: usage.itemCount.formatted())
                    LabeledContent("Database", value: Formatters.size(usage.databaseBytes))
                    LabeledContent("Images and other files", value: "\(Formatters.size(usage.blobBytes)) in \(usage.blobCount.formatted()) files")
                    LabeledContent("Total", value: Formatters.size(usage.totalBytes))
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            Section("Export and import") {
                Toggle("Write images and PDFs as separate files", isOn: $separateFiles)
                Toggle("Include items flagged as sensitive", isOn: $includeSensitive)
                HStack {
                    Button("Export History…") { coordinator.exportHistory(separateBinaryFiles: separateFiles, includeSensitive: includeSensitive) }
                    Button("Export Images…") { coordinator.exportImages() }
                    Button("Import…") { coordinator.importHistory(); refresh() }
                }
                SettingsNote(text: "Exports are readable JSON and include collections, tags and automation rules. Importing only adds: existing entries are never overwritten. To export selected entries, select them in the popup and choose Export from Actions.")
            }
            Section("Clear") {
                Button("Clear History…", role: .destructive) { coordinator.confirmClearHistory(); refresh() }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(coordinator.store.didChange.debounce(for: .seconds(1), scheduler: DispatchQueue.main)) { refresh() }
    }

    private func refresh() {
        let store = coordinator.store
        Task {
            let value = await Task.detached(priority: .utility) { store.storageUsage() }.value
            usage = value
        }
    }
}

// MARK: Advanced

struct AdvancedSettings: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        SettingsPage {
            Section("Backup") {
                HStack {
                    Button("Back Up…") { coordinator.createBackup() }
                    Button("Restore from Backup…") { coordinator.restoreBackup() }
                }
                SettingsNote(text: "A backup is a complete copy of the database and stored files. Restoring replaces the current history after asking, and first saves a safety backup of what you have now.")
            }
            Section("Database maintenance") {
                HStack {
                    Button("Check Integrity") {
                        if let problems = coordinator.store.db.integrityProblems() {
                            coordinator.alert(title: "Problems found", message: problems.prefix(8).joined(separator: "\n") + "\n\nRestore a backup or export your history.", style: .warning)
                        } else {
                            coordinator.alert(title: "Database is healthy", message: "The integrity and foreign-key checks passed.")
                        }
                    }
                    Button("Optimize") {
                        do {
                            let before = coordinator.store.storageUsage().totalBytes
                            try coordinator.store.optimize()
                            let after = coordinator.store.storageUsage().totalBytes
                            coordinator.alert(title: "Optimization complete", message: before > after ? "Reclaimed \(Formatters.size(before - after))." : "The database was already compact.")
                        } catch {
                            coordinator.alert(title: "Optimization failed", message: error.localizedDescription, style: .warning)
                        }
                    }
                }
                SettingsNote(text: "Optimize compacts the database, merges the search index and removes stored files that no entry refers to.")
            }
            Section("Deletion") {
                Toggle("Overwrite files when deleting", isOn: $settings.secureDelete)
                SettingsNote(text: "Deleted database content is always zeroed. With this on, stored files are also overwritten before removal. On SSDs and APFS the system may keep older copies of the blocks, so this is best effort, not a guarantee. Use encryption for stronger protection.")
            }
            Section("Diagnostics") {
                Toggle("Write debug logs", isOn: $settings.debugLogging)
                HStack {
                    Button("Show Log File") {
                        if FileManager.default.fileExists(atPath: Log.logFileURL.path) {
                            NSWorkspace.shared.activateFileViewerSelecting([Log.logFileURL])
                        } else {
                            coordinator.alert(title: "No log file yet", message: "Turn on debug logs, then copy something.")
                        }
                    }
                }
                SettingsNote(text: "Logs record content types, sizes and errors. They never contain clipboard content.")
            }
            Section("Reset") {
                Button("Reset All Preferences…") {
                    if coordinator.confirm(title: "Reset all preferences?", message: "Settings return to their defaults. Your clipboard history, collections, tags and rules are not affected.", action: "Reset", destructive: true) {
                        settings.resetToDefaults()
                    }
                }
            }
        }
    }
}
