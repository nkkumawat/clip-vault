import AppKit
import Combine
import ClipVaultCore

/// Owns the long-lived services and connects capture, storage, shortcuts and windows.
/// Views call into it for anything with a side effect outside their own state.
@MainActor
final class AppCoordinator: ObservableObject {
    let settings: AppSettings
    let paths: AppPaths
    let store: ItemStore
    let history: HistoryViewModel
    let encryption: EncryptionManager
    let capture: CaptureService
    let popupState = PopupState()

    /// Why the most recent clipboard change was not saved, if it was not.
    @Published private(set) var lastSkip: String?
    /// Set when the history is encrypted but its key could not be loaded.
    @Published private(set) var encryptionLocked = false
    @Published private(set) var hotKeyProblem: String?
    @Published var isBusy = false

    private let pasteboard = SystemPasteboard()
    private var monitor: ClipboardMonitor!
    private let captureQueue = DispatchQueue(label: "com.clipvault.capture", qos: .utility)
    private var popup: PopupController!
    private var statusItem: StatusItemController!
    private var settingsWindow: SettingsWindowController?
    private let notifier = Notifier()
    private var subscriptions = Set<AnyCancellable>()
    private var maintenanceTimer: Timer?
    private var expiryTimer: Timer?
    private var accessibilityExplained = false

    init() throws {
        settings = AppSettings()
        Log.debugEnabled = settings.debugLogging
        paths = AppPaths.resolve()
        try paths.prepare()
        let db = try Database(path: paths.database.path)
        if let problems = db.integrityProblems() {
            Log.error("database integrity problems: \(problems.joined(separator: "; "))")
        }
        store = try ItemStore(db: db, blobs: BlobStore(root: paths.blobs))
        encryption = EncryptionManager(store: store)
        capture = CaptureService(store: store, settings: settings)
        history = HistoryViewModel(store: store, settings: settings)
    }

    static let showPopupNotification = Notification.Name("com.clipvault.app.showPopup")

    // MARK: Lifecycle

    func start() {
        do {
            try encryption.unlockIfNeeded()
        } catch {
            encryptionLocked = true
            Log.error("could not unlock encrypted history: \(error.localizedDescription)")
        }
        settings.encryptionEnabled = encryption.isEnabled

        capture.onNotification = { [weak self] title, body in
            DispatchQueue.main.async { self?.notifier.post(title: title, body: body) }
        }
        monitor = ClipboardMonitor(pasteboard: pasteboard, interval: settings.pollInterval) { [weak self] snapshot in
            self?.handle(snapshot)
        }
        monitor.maxBytesPerType = max(1, settings.maxItemMegabytes) << 20

        popup = PopupController(coordinator: self)
        statusItem = StatusItemController(coordinator: self)
        applyAppearance()
        applyDockIcon()
        registerHotKeys()
        updateMonitoring()
        observeSettings()
        runMaintenance()
        scheduleExpiry()

        let maintenance = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.runMaintenance() }
        }
        maintenance.tolerance = 600
        RunLoop.main.add(maintenance, forMode: .common)
        maintenanceTimer = maintenance

        store.didChange
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.scheduleExpiry() }
            .store(in: &subscriptions)

        DistributedNotificationCenter.default().publisher(for: AppCoordinator.showPopupNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.showPopup() }
            .store(in: &subscriptions)

        // Launch arguments, mainly for development: `ClipVault --show-popup`, `ClipVault --settings`.
        let arguments = CommandLine.arguments
        let firstLaunch = !settings.hasCompletedOnboarding
        settings.hasCompletedOnboarding = true
        if SnapshotTool.directory != nil {
            runSnapshots()
            return
        }

        if encryptionLocked {
            alert(title: "Encrypted history is locked",
                  message: "ClipVault could not find the encryption key for this history in your Keychain, so stored items cannot be shown and clipboard monitoring is off.\n\nNothing has been deleted. Restore the Keychain item, or restore a backup from Settings › Advanced.",
                  style: .warning)
        } else {
            // Windows are opened once launch has settled, so they reliably take key focus.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self else { return }
                if arguments.contains("--settings") {
                    self.openSettings(tab: arguments.drop { $0 != "--settings" }.dropFirst().first.flatMap(SettingsTab.init(rawValue:)))
                } else if arguments.contains("--show-popup") {
                    self.showPopup()
                } else if firstLaunch {
                    self.showPopup()
                    self.history.show(toast: "ClipVault is running — press \(self.settings.openShortcut.displayString) anytime")
                }
            }
        }
        Log.info("started; data at \(paths.root.path); \(store.count()) items")
    }

    func shutdown() {
        monitor?.stop()
        maintenanceTimer?.invalidate()
        expiryTimer?.invalidate()
        store.db.close()
    }

    private func observeSettings() {
        settings.didSet
            .receive(on: DispatchQueue.main)
            .sink { [weak self] key in
                guard let self else { return }
                switch key {
                case "showDockIcon": self.applyDockIcon()
                case "theme": self.applyAppearance()
                case "openShortcut", "toggleMonitoringShortcut": self.registerHotKeys()
                case "monitoringPaused": self.updateMonitoring()
                case "pollInterval": self.monitor.interval = self.settings.pollInterval
                case "maxItemMegabytes": self.monitor.maxBytesPerType = max(1, self.settings.maxItemMegabytes) << 20
                case "debugLogging": Log.debugEnabled = self.settings.debugLogging
                case "fuzzySearch", "density", "dateStyle": self.history.reload(keepingSelection: true)
                case "*":
                    self.applyDockIcon(); self.applyAppearance(); self.registerHotKeys(); self.updateMonitoring()
                    self.monitor.interval = self.settings.pollInterval
                    Log.debugEnabled = self.settings.debugLogging
                default: break
                }
            }
            .store(in: &subscriptions)
    }

    private func applyDockIcon() {
        NSApp.setActivationPolicy(settings.showDockIcon ? .regular : .accessory)
    }

    private func applyAppearance() {
        switch settings.theme {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func registerHotKeys() {
        var problems: [String] = []
        do {
            try HotKeyCenter.shared.register(name: "open", combo: settings.openShortcut) { [weak self] in
                Task { @MainActor in self?.togglePopup() }
            }
        } catch {
            problems.append("\(settings.openShortcut.displayString): \(error.localizedDescription)")
        }
        if let combo = settings.toggleMonitoringShortcut {
            do {
                try HotKeyCenter.shared.register(name: "toggleMonitoring", combo: combo) { [weak self] in
                    Task { @MainActor in self?.toggleMonitoring() }
                }
            } catch {
                problems.append("\(combo.displayString): \(error.localizedDescription)")
            }
        } else {
            HotKeyCenter.shared.unregister(name: "toggleMonitoring")
        }
        hotKeyProblem = problems.isEmpty ? nil : problems.joined(separator: "\n")
    }

    // MARK: Monitoring

    var isMonitoring: Bool { !settings.monitoringPaused && !encryptionLocked }

    private func updateMonitoring() {
        if isMonitoring {
            if !monitor.isRunning { monitor.start() }   // start() skips whatever was copied while paused
        } else {
            monitor.stop()
        }
        statusItem?.refreshIcon()
        objectWillChange.send()
    }

    func toggleMonitoring() {
        settings.monitoringPaused.toggle()
        history.show(toast: settings.monitoringPaused ? "Monitoring paused" : "Monitoring resumed")
    }

    private func handle(_ snapshot: PasteboardSnapshot) {
        let front = NSWorkspace.shared.frontmostApplication
        let isSelf = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        let source = isSelf ? nil : SourceApplication(name: front?.localizedName, bundleIdentifier: front?.bundleIdentifier)
        captureQueue.async { [weak self, capture] in
            let outcome = capture.process(snapshot, source: source)
            DispatchQueue.main.async { [weak self] in
                switch outcome {
                case .stored: self?.lastSkip = nil
                case .skipped(let reason):
                    if case .internalWrite = reason { return }
                    self?.lastSkip = reason.description
                    Log.debug("capture skipped: \(reason.description)")
                }
            }
        }
    }

    private func runMaintenance() {
        guard settings.automaticCleanup else { return }
        let limit = settings.historyLimit, days = settings.retentionDays
        captureQueue.async { [store] in
            do {
                let removed = try store.cleanup(maxItems: limit, retentionDays: days)
                if removed > 0 { Log.info("cleanup removed \(removed) items") }
            } catch {
                Log.error("cleanup failed: \(error)")
            }
        }
    }

    /// Sensitive items expire on time even if nothing else is copied meanwhile.
    private func scheduleExpiry() {
        expiryTimer?.invalidate()
        guard let next = store.nextExpiry() else { return }
        let timer = Timer(fire: max(next, Date().addingTimeInterval(1)), interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                _ = try? self.store.cleanup(maxItems: 0, retentionDays: 0)
                self.scheduleExpiry()
            }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        expiryTimer = timer
    }

    /// Renders the popup and every settings page to PNG files (see `SnapshotTool`).
    private func runSnapshots() {
        Task { @MainActor in
            func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            popup.staysOpen = true
            await pause(0.6)
            showPopup()
            await pause(0.9)
            SnapshotTool.capture(popup.snapshotView, name: "popup")
            for (index, item) in history.items.prefix(12).enumerated() {
                history.select(item.id)
                await pause(0.5)
                SnapshotTool.capture(popup.snapshotView, name: String(format: "popup-item-%02d-%@", index, item.contentType.rawValue))
            }
            history.query = "type:code"
            history.reload()
            await pause(0.5)
            SnapshotTool.capture(popup.snapshotView, name: "popup-search")
            history.query = ""
            history.reload()
            popupState.openActions(ActionCatalog.actions(for: self))
            await pause(0.5)
            SnapshotTool.capture(popup.snapshotView, name: "popup-actions")
            popupState.overlay = .help
            await pause(0.5)
            SnapshotTool.capture(popup.snapshotView, name: "popup-help")
            popupState.dismissOverlay()
            settings.density = .compact
            await pause(0.5)
            SnapshotTool.capture(popup.snapshotView, name: "popup-compact")
            settings.density = .comfortable
            popup.staysOpen = false
            popup.hide()
            for tab in SettingsTab.allCases {
                openSettings(tab: tab)
                await pause(0.7)
                SnapshotTool.capture(settingsWindow?.snapshotView, name: "settings-\(tab.rawValue)")
            }
            NSApp.terminate(nil)
        }
    }

    // MARK: Popup

    func togglePopup() { popup.toggle() }
    func showPopup() { popup.show() }
    func hidePopup() { popup.hide() }

    // MARK: Writing to the clipboard

    /// Every write goes through here so the monitor is told to ignore it.
    private func write(_ content: PasteboardContent) {
        monitor.ignore(changeCount: pasteboard.write(content))
    }

    private func content(for items: [ClipItem], plain: Bool, join: JoinStyle = .newline) -> PasteboardContent? {
        guard !items.isEmpty else { return nil }
        do {
            if items.count == 1 {
                return try PasteboardContentBuilder.content(for: items[0], store: store, plainTextOnly: plain)
            }
            // Several entries can only be combined as text.
            let texts = try items.compactMap { item -> String? in
                let text = try store.fullText(id: item.id)
                return text.isEmpty ? nil : text
            }
            guard !texts.isEmpty else { return nil }
            return PasteboardContent(string: join.join(texts))
        } catch {
            history.show(toast: error.localizedDescription)
            return nil
        }
    }

    private func markUsed(_ items: [ClipItem]) {
        history.commitSearch()
        guard settings.duplicateHandling == .moveToTop else { return }
        for item in items.reversed() { try? store.touch(id: item.id) }
    }

    func copy(_ items: [ClipItem], plain: Bool = false, join: JoinStyle = .newline, closePopup: Bool = true) {
        guard let content = content(for: items, plain: plain, join: join) else {
            history.show(toast: "Nothing to copy")
            return
        }
        write(content)
        markUsed(items)
        if closePopup { popup.hide() } else { history.show(toast: items.count == 1 ? "Copied" : "Copied \(items.count) items") }
    }

    func paste(_ items: [ClipItem], plain: Bool = false, join: JoinStyle = .newline) {
        guard let content = content(for: items, plain: plain, join: join) else {
            history.show(toast: "Nothing to paste")
            return
        }
        write(content)
        markUsed(items)
        returnFocusAndPaste()
    }

    /// Pastes entries one after another, each as its own paste.
    func pasteSequentially(_ items: [ClipItem]) {
        let contents = items.compactMap { try? PasteboardContentBuilder.content(for: $0, store: store) }
        guard !contents.isEmpty else { return }
        markUsed(items)
        let target = popup.previousApplication
        popup.hide()
        if NSApp.isActive { target?.activate(options: []) }
        guard PasteService.hasAccessibilityPermission else {
            write(contents[0])
            explainAccessibility()
            return
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            for content in contents {
                self.write(content)
                try? await Task.sleep(nanoseconds: 60_000_000)
                PasteService.sendPasteKeystroke()
                // Give the target app time to read the pasteboard before it changes again.
                try? await Task.sleep(nanoseconds: 280_000_000)
            }
        }
    }

    private func returnFocusAndPaste() {
        let target = popup.previousApplication
        popup.hide()
        if NSApp.isActive { target?.activate(options: []) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            if !PasteService.sendPasteKeystroke() { self?.explainAccessibility() }
        }
    }

    /// Explains the Accessibility requirement. The content is already on the clipboard,
    /// so the user can always finish with ⌘V. Shown at most once per launch.
    private func explainAccessibility() {
        guard !accessibilityExplained else { return }
        accessibilityExplained = true
        let alert = NSAlert()
        alert.messageText = "Copied — press ⌘V to paste"
        alert.informativeText = "To paste straight into the app you were using, ClipVault needs the Accessibility permission. It is used only to send the ⌘V keystroke.\n\nOpen System Settings › Privacy & Security › Accessibility and turn on ClipVault. You may need to reopen ClipVault afterwards."
        alert.addButton(withTitle: "Open Accessibility Settings")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            PasteService.requestAccessibilityPermission()
            PasteService.openAccessibilitySettings()
        }
    }

    /// The popup's ↩ action, honouring the "default action" setting.
    func activate(_ items: [ClipItem], alternate: Bool = false) {
        let wantsPaste = (settings.defaultAction == .paste) != alternate
        if wantsPaste { paste(items) } else { copy(items) }
    }

    // MARK: Derived content

    /// Stores `text` as a new history entry and puts it on the clipboard.
    /// The entry it came from is left untouched.
    @discardableResult
    func copyDerivedText(_ text: String, from item: ClipItem?, label: String, toast: String) -> ClipItem? {
        write(PasteboardContent(string: text))
        var stored: ClipItem?
        let snapshot = PasteboardSnapshot(types: [PasteboardTypes.string], string: text)
        if case .draft(var draft) = ContentClassifier().classify(snapshot, source: SourceApplication(name: "ClipVault", bundleIdentifier: Bundle.main.bundleIdentifier)) {
            draft.metadata.derivedFrom = item?.id
            draft.metadata.derivedBy = label
            draft.isSensitive = item?.isSensitive ?? false
            draft.expiresAt = item?.expiresAt
            stored = try? store.insert(draft, duplicateHandling: .moveToTop).item
        }
        history.show(toast: toast)
        return stored
    }

    func copyPlain(_ text: String, toast: String) {
        write(PasteboardContent(string: text))
        history.show(toast: toast)
    }

    func apply(_ transform: TextTransform, to item: ClipItem) {
        do {
            let text = try store.fullText(id: item.id)
            let result = try transform.apply(to: text, language: item.language)
            guard result != text else {
                history.show(toast: "No change")
                return
            }
            copyDerivedText(result, from: item, label: transform.rawValue, toast: "\(transform.displayName) — copied as a new entry")
        } catch {
            history.show(toast: error.localizedDescription)
        }
    }

    func perform(_ action: ContextAction, on item: ClipItem) {
        switch action.effect {
        case .copy(let value): copyPlain(value, toast: "Copied \(value.count > 40 ? action.title.replacingOccurrences(of: "Copy ", with: "") : value)")
        case .open(let url):
            popup.hide()
            NSWorkspace.shared.open(url)
        case .transform(let transform): apply(transform, to: item)
        case .validateJSON:
            let text = (try? store.fullText(id: item.id)) ?? item.text
            if let problem = JSONTool.validate(text) {
                history.show(toast: "Invalid JSON: \(problem)")
            } else {
                history.show(toast: "Valid JSON")
            }
        }
    }

    func generateUUID() {
        copyDerivedText(TextTransform.generateUUID(), from: nil, label: "uuid", toast: "New UUID copied")
    }

    // MARK: Images

    enum ImageOperation {
        case convert(ImageFormat), resize(Int), compress(Double)
    }

    /// Runs an image transformation and stores the result as a new entry.
    func apply(_ operation: ImageOperation, to item: ClipItem) {
        guard let data = store.primaryData(for: item) else {
            history.show(toast: "Image data is unavailable")
            return
        }
        Task { @MainActor in
            let result: Data? = await Task.detached(priority: .userInitiated) {
                switch operation {
                case .convert(let format): return ImageTools.convert(data, to: format)
                case .resize(let max): return ImageTools.resize(data, maxDimension: max)
                case .compress(let quality): return ImageTools.compress(data, quality: quality)
                }
            }.value
            guard let result, let size = ImageTools.dimensions(of: result) else {
                self.history.show(toast: "The image could not be processed")
                return
            }
            let type = ImageTools.format(of: result)?.pasteboardType ?? PasteboardTypes.png
            var metadata = ItemMetadata()
            metadata.width = size.width
            metadata.height = size.height
            metadata.imageFormat = type == PasteboardTypes.jpeg ? "JPEG" : "PNG"
            metadata.derivedFrom = item.id
            let draft = ItemDraft(contentType: .image, text: "", contentHash: Hashing.sha256Hex("image:" + Hashing.sha256Hex(result)),
                                  sourceApplication: "ClipVault", sourceBundleIdentifier: Bundle.main.bundleIdentifier,
                                  primaryType: type, representations: [PasteboardRepresentation(type: type, data: result)],
                                  metadata: metadata)
            do {
                let stored = try self.store.insert(draft, duplicateHandling: .moveToTop).item
                self.write(PasteboardContent(representations: [PasteboardRepresentation(type: type, data: result)]))
                let saved = data.count > 0 ? Int((1 - Double(result.count) / Double(data.count)) * 100) : 0
                self.history.show(toast: "New \(size.width)×\(size.height) image copied" + (saved > 0 ? " (\(saved)% smaller)" : ""))
                self.history.reload()
                self.history.select(stored.id)
            } catch {
                self.history.show(toast: error.localizedDescription)
            }
        }
    }

    func copyImageAsBase64(_ item: ClipItem, dataURI: Bool) {
        guard let data = store.primaryData(for: item) else { return }
        copyPlain(dataURI ? ImageTools.dataURI(data) : ImageTools.base64(data), toast: dataURI ? "Data URI copied" : "Base64 copied")
    }

    /// Saves an image or PDF entry to a file the user chooses.
    func saveToFile(_ item: ClipItem) {
        guard let data = store.primaryData(for: item) else { return }
        let ext = item.contentType == .pdf ? "pdf" : (ImageTools.format(of: data)?.fileExtension ?? "png")
        popup.hide()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "ClipVault \(item.contentType.displayName) \(item.id).\(ext)"
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            do { try data.write(to: url, options: .atomic) } catch { alert(title: "Could not save", message: error.localizedDescription) }
        }
    }

    func revealInFinder(_ item: ClipItem) {
        let urls = (item.metadata.filePaths ?? []).map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            history.show(toast: "The file no longer exists")
            return
        }
        popup.hide()
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    // MARK: History management

    /// Asks for confirmation, then clears history.
    func confirmClearHistory() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Clear clipboard history?"
        alert.informativeText = "This permanently deletes \(store.count()) saved items. This cannot be undone."
        alert.addButton(withTitle: "Clear History")
        alert.addButton(withTitle: "Cancel")
        let keep = NSButton(checkboxWithTitle: "Keep pinned, favorite and collection items", target: nil, action: nil)
        keep.state = .on
        alert.accessoryView = keep
        popup.hide()
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            let removed = try store.clearAll(includeProtected: keep.state == .off, secure: settings.secureDelete)
            try? store.db.vacuum()
            Log.info("cleared \(removed) items at the user's request")
        } catch {
            self.alert(title: "Could not clear history", message: error.localizedDescription)
        }
    }

    // MARK: Windows

    func openSettings(tab: SettingsTab? = nil) {
        popup.hide()
        if settingsWindow == nil { settingsWindow = SettingsWindowController(coordinator: self) }
        settingsWindow?.show(tab: tab)
    }

    func showAbout() {
        popup.hide()
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "ClipVault",
            .applicationVersion: AppInfo.version,
            .credits: NSAttributedString(string: "A free, offline clipboard manager.\nYour clipboard never leaves this Mac.",
                                         attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]),
        ])
    }

    func alert(title: String, message: String, style: NSAlert.Style = .informational) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    func confirm(title: String, message: String, action: String, destructive: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = destructive ? .warning : .informational
        alert.messageText = title
        alert.informativeText = message
        let button = alert.addButton(withTitle: action)
        button.hasDestructiveAction = destructive
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: Encryption

    func setEncryption(_ enabled: Bool) {
        guard enabled != encryption.isEnabled, !isBusy else { return }
        isBusy = true
        let wasMonitoring = monitor.isRunning
        monitor.stop()
        let encryption = encryption
        Task { @MainActor in
            let error: Error? = await Task.detached(priority: .userInitiated) {
                do {
                    if enabled { try encryption.enable() } else { try encryption.disable() }
                    return nil
                } catch { return error }
            }.value
            self.isBusy = false
            self.settings.encryptionEnabled = encryption.isEnabled
            self.encryptionLocked = false
            if wasMonitoring { self.updateMonitoring() }
            self.history.reload()
            if let error { self.alert(title: "Encryption could not be changed", message: error.localizedDescription, style: .warning) }
        }
    }

    // MARK: Import, export, backup

    func exportHistory(itemIDs: [Int64]? = nil, separateBinaryFiles: Bool = false, includeSensitive: Bool = false) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "ClipVault Export \(AppInfo.dateStamp()).json"
        panel.allowedContentTypes = [.json]
        panel.message = "Exports are plain, unencrypted JSON. Keep the file somewhere safe."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let options = ExportOptions(itemIDs: itemIDs, separateBinaryFiles: separateBinaryFiles, excludeSensitive: !includeSensitive)
            let count = try HistoryPorter(store: store).export(to: url, options: options)
            alert(title: "Export complete", message: "\(count) items were exported to \(url.lastPathComponent).")
        } catch {
            alert(title: "Export failed", message: error.localizedDescription, style: .warning)
        }
    }

    func exportImages() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Images Here"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let count = try HistoryPorter(store: store).exportImages(to: url)
            alert(title: "Images exported", message: "\(count) image\(count == 1 ? "" : "s") written to \(url.lastPathComponent).")
        } catch {
            alert(title: "Export failed", message: error.localizedDescription, style: .warning)
        }
    }

    func importHistory() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let porter = HistoryPorter(store: store)
            let document = try porter.read(url)
            guard confirm(title: "Import \(document.items.count) items?",
                          message: "Items are added to your history. Nothing existing is overwritten: entries you already have are skipped.",
                          action: "Import") else { return }
            let report = try porter.importDocument(document, baseURL: url.deletingLastPathComponent())
            history.reload()
            alert(title: "Import complete", message: report.summary + (report.problems.isEmpty ? "" : "\n\n" + report.problems.joined(separator: "\n")))
        } catch {
            alert(title: "Import failed", message: error.localizedDescription, style: .warning)
        }
    }

    func createBackup() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "ClipVault Backup \(AppInfo.dateStamp()).\(BackupManager.fileExtension)"
        panel.message = encryption.isEnabled
            ? "This history is encrypted. The backup can only be restored on a Mac whose Keychain holds the same key."
            : "The backup contains your clipboard history in readable form."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let manifest = try BackupManager(store: store).createBackup(at: url)
            alert(title: "Backup complete", message: "\(manifest.itemCount) items were backed up.")
        } catch {
            alert(title: "Backup failed", message: error.localizedDescription, style: .warning)
        }
    }

    func restoreBackup() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        panel.message = "Choose a ClipVault backup (.clipvaultbackup)"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let manifest = try BackupManager.validate(url)
            let date = DateFormatter.localizedString(from: manifest.createdAt, dateStyle: .medium, timeStyle: .short)
            guard confirm(title: "Replace your current history?",
                          message: "The backup from \(date) contains \(manifest.itemCount) items. Your current history (\(store.count()) items) will be replaced.\n\nA safety backup of the current history is saved first.",
                          action: "Restore", destructive: true) else { return }
            monitor.stop()
            let safety = try BackupManager(store: store).restore(from: url)
            do {
                try encryption.unlockIfNeeded()
                encryptionLocked = false
            } catch {
                encryptionLocked = true
            }
            settings.encryptionEnabled = encryption.isEnabled
            updateMonitoring()
            history.reload()
            alert(title: "Restore complete",
                  message: "Your previous history was saved as “\(safety.lastPathComponent)” in the ClipVault data folder."
                    + (encryptionLocked ? "\n\nThe restored history is encrypted and its key is not in your Keychain, so it cannot be read on this Mac." : ""))
        } catch {
            updateMonitoring()
            alert(title: "Restore failed", message: error.localizedDescription + "\n\nYour current history was not changed.", style: .warning)
        }
    }

    /// Copies the data to a new folder and switches to it on next launch.
    func chooseDataDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let target = AppPaths(root: folder.appendingPathComponent("ClipVault", isDirectory: true))
        guard !FileManager.default.fileExists(atPath: target.database.path) || confirm(
            title: "Use the existing ClipVault data in this folder?",
            message: "This folder already contains a ClipVault history. It will be used as is; your current history stays where it is and is not merged.",
            action: "Use Existing Data") else { return }
        do {
            if !FileManager.default.fileExists(atPath: target.database.path) {
                try target.prepare()
                try store.db.backup(to: target.database.path)
                for hash in store.blobs.allHashes() {
                    let destination = target.blobs.appendingPathComponent(String(hash.prefix(2)), isDirectory: true)
                    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: store.blobs.url(for: hash), to: destination.appendingPathComponent(hash))
                }
            }
            settings.defaults.set(target.root.path, forKey: AppPaths.dataDirectoryKey)
            alert(title: "Data location changed",
                  message: "ClipVault will use \(target.root.path) the next time it starts. The data in the old location was left in place; you can delete it once you have checked the new one.\n\nQuit and reopen ClipVault to finish.")
        } catch {
            alert(title: "Could not move the data", message: error.localizedDescription, style: .warning)
        }
    }

    func resetDataDirectory() {
        settings.defaults.removeObject(forKey: AppPaths.dataDirectoryKey)
        alert(title: "Data location reset", message: "ClipVault will use the default location the next time it starts.")
    }
}

enum AppInfo {
    static var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev"
    }

    static func dateStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        return formatter.string(from: Date())
    }
}
