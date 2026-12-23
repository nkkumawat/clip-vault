import AppKit
import SwiftUI
import ClipVaultCore

/// One entry in the ⌘K action palette (and the "More" menu).
struct PaletteAction: Identifiable {
    let id = UUID()
    let title: String
    let symbol: String
    let group: String
    var shortcut: String?
    var isDestructive = false
    /// Keep the popup's overlay open after running (for actions that open a prompt).
    var keepsOverlay = false
    let run: () -> Void
}

struct PromptRequest: Identifiable {
    let id = UUID()
    let title: String
    let placeholder: String
    var initialText = ""
    var confirmTitle = "Done"
    /// Offer existing tag names as completions.
    var suggestsTags = false
    let onSubmit: (String) -> Void
}

/// Transient UI state of the popup that is not part of the history model.
@MainActor
final class PopupState: ObservableObject {
    enum Overlay { case none, help, actions, prompt }

    @Published var overlay: Overlay = .none
    @Published var prompt: PromptRequest?
    @Published var promptText = ""
    @Published var paletteQuery = "" { didSet { paletteIndex = 0 } }
    @Published var paletteIndex = 0
    @Published var paletteActions: [PaletteAction] = []
    /// Sensitive items the user has chosen to reveal during this presentation.
    @Published var revealed: Set<Int64> = []
    /// Bumped to move keyboard focus back to the search field.
    @Published var searchFocusToken = 0

    var filteredActions: [PaletteAction] {
        let q = paletteQuery.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return paletteActions }
        return paletteActions
            .compactMap { action -> (PaletteAction, Int)? in
                if action.title.range(of: q, options: .caseInsensitive) != nil { return (action, 1000) }
                return Fuzzy.score(pattern: q, in: action.title).map { (action, $0) }
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    func openActions(_ actions: [PaletteAction]) {
        paletteActions = actions
        paletteQuery = ""
        paletteIndex = 0
        overlay = .actions
    }

    func ask(_ request: PromptRequest) {
        prompt = request
        promptText = request.initialText
        overlay = .prompt
    }

    func dismissOverlay() {
        overlay = .none
        prompt = nil
        searchFocusToken += 1
    }

    func submitPrompt() {
        guard let prompt else { return }
        let text = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        dismissOverlay()
        if !text.isEmpty { prompt.onSubmit(text) }
    }

    func runSelectedAction() {
        let actions = filteredActions
        guard actions.indices.contains(paletteIndex) else { return }
        run(actions[paletteIndex])
    }

    func run(_ action: PaletteAction) {
        if !action.keepsOverlay { dismissOverlay() }
        action.run()
    }

    func reset() {
        overlay = .none
        prompt = nil
        revealed = []
        searchFocusToken += 1
    }
}

/// A borderless-looking panel that can take keyboard focus without activating the app,
/// so the app the user was working in stays frontmost (and receives the paste).
final class PopupPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PopupController: NSObject, NSWindowDelegate {
    private let panel: PopupPanel
    private unowned let coordinator: AppCoordinator
    private var keyMonitor: Any?
    private(set) var previousApplication: NSRunningApplication?
    private static let sizeKey = "popupSize"
    private static let defaultSize = NSSize(width: 900, height: 560)

    var isVisible: Bool { panel.isVisible }
    var snapshotView: NSView? { panel.contentView }
    /// While set, losing key focus does not dismiss the popup (used by UI snapshots).
    var staysOpen = false

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        panel = PopupPanel(contentRect: NSRect(origin: .zero, size: PopupController.defaultSize),
                           styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView, .resizable],
                           backing: .buffered, defer: true)
        super.init()

        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.animationBehavior = .none
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.minSize = NSSize(width: 620, height: 380)
        panel.delegate = self
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.setAccessibilityLabel("ClipVault clipboard history")

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        let root = PopupView()
            .environmentObject(coordinator)
            .environmentObject(coordinator.history)
            .environmentObject(coordinator.settings)
            .environmentObject(coordinator.popupState)
        let host = NSHostingView(rootView: root)
        host.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            host.topAnchor.constraint(equalTo: effect.topAnchor),
            host.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        panel.contentView = effect
    }

    func toggle() { isVisible ? hide() : show() }

    func show() {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApplication = front }

        coordinator.popupState.reset()
        coordinator.history.prepareForPresentation()

        // Open on the screen the pointer is on, a little above centre like Spotlight.
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        var size = PopupController.defaultSize
        if let saved = UserDefaults.standard.string(forKey: PopupController.sizeKey) {
            let parsed = NSSizeFromString(saved)
            if parsed.width >= panel.minSize.width, parsed.height >= panel.minSize.height { size = parsed }
        }
        if let visible = screen?.visibleFrame {
            size.width = min(size.width, visible.width - 40)
            size.height = min(size.height, visible.height - 40)
            let origin = NSPoint(x: visible.midX - size.width / 2,
                                 y: visible.minY + (visible.height - size.height) * 0.58)
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
        }

        if coordinator.settings.animationsEnabled {
            panel.alphaValue = 0
            panel.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.11
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.makeKeyAndOrderFront(nil)
        }
        installKeyMonitor()
    }

    func hide() {
        guard panel.isVisible else { return }
        removeKeyMonitor()
        panel.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicking elsewhere dismisses the popup, like Spotlight.
        if !staysOpen { hide() }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        UserDefaults.standard.set(NSStringFromSize(panel.frame.size), forKey: PopupController.sizeKey)
    }

    // MARK: Keyboard

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            return self.handle(event) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Returns `true` when the event was consumed. Unhandled keys reach the search field.
    private func handle(_ event: NSEvent) -> Bool {
        typealias K = KeyCombo.Key
        let state = coordinator.popupState
        let history = coordinator.history
        let settings = coordinator.settings
        let combo = KeyCombo(event: event)
        let key = event.keyCode
        let mods = combo.modifiers

        switch state.overlay {
        case .help:
            state.dismissOverlay()
            return true
        case .actions:
            switch key {
            case K.escape: state.dismissOverlay(); return true
            case K.up: state.paletteIndex = max(0, state.paletteIndex - 1); return true
            case K.down: state.paletteIndex = min(max(0, state.filteredActions.count - 1), state.paletteIndex + 1); return true
            case K.returnKey, K.keypadEnter: state.runSelectedAction(); return true
            default: return false
            }
        case .prompt:
            switch key {
            case K.escape: state.dismissOverlay(); return true
            case K.returnKey, K.keypadEnter: state.submitPrompt(); return true
            case K.tab:
                if state.prompt?.suggestsTags == true,
                   let first = try? coordinator.store.suggestTags(prefix: state.promptText, limit: 1).first {
                    state.promptText = first
                }
                return true
            default: return false
            }
        case .none: break
        }

        // Navigation.
        if key == K.escape {
            if !history.clearSearch() { hide() }
            return true
        }
        let controlOnly = mods == .control
        if key == K.up || (controlOnly && key == K.p) {
            if mods.contains(.command) { history.selectFirst() } else { history.moveSelection(by: -1, extend: mods.contains(.shift)) }
            return true
        }
        if key == K.down || (controlOnly && key == 45) {
            if mods.contains(.command) { history.selectLast() } else { history.moveSelection(by: 1, extend: mods.contains(.shift)) }
            return true
        }
        // Tab / Shift-Tab step through the sidebar sections.
        if key == K.tab, mods.isEmpty || mods == .shift {
            let scopes = SidebarView.orderedScopes(history)
            if let index = scopes.firstIndex(of: history.scope) {
                history.scope = scopes[(index + (mods == .shift ? scopes.count - 1 : 1)) % scopes.count]
            } else {
                history.scope = .all
            }
            return true
        }
        if key == K.pageUp { history.moveSelection(by: -8); return true }
        if key == K.pageDown { history.moveSelection(by: 8); return true }

        // ⌘1…⌘9: act on the item at that position.
        if mods == .command, let position = K.digits.firstIndex(of: key), let item = history.item(atPosition: position + 1) {
            coordinator.activate([item])
            return true
        }

        // ⌘C with no text selected copies the highlighted item.
        if mods == .command, key == K.c, let editor = panel.firstResponder as? NSTextView, editor.selectedRange().length == 0 {
            coordinator.copy(history.selectedItems)
            return true
        }

        // Plain Delete removes the selected item only while the search field is empty,
        // so it never competes with editing the query.
        if mods.isEmpty, key == K.delete || key == K.forwardDelete, history.query.isEmpty {
            history.deleteSelected()
            return true
        }

        let effective = key == K.keypadEnter ? KeyCombo(keyCode: K.returnKey, modifiers: mods) : combo
        guard let command = PopupCommand.allCases.first(where: { settings.combo(for: $0) == effective }) else { return false }
        perform(command)
        return true
    }

    func perform(_ command: PopupCommand) {
        let history = coordinator.history
        let selected = history.selectedItems
        switch command {
        case .copy: if !selected.isEmpty { coordinator.activate(selected) }
        case .paste: if !selected.isEmpty { coordinator.activate(selected, alternate: true) }
        case .pastePlainText: if !selected.isEmpty { coordinator.paste(selected, plain: true) }
        case .favorite: history.toggleFavorite()
        case .pin: history.togglePin()
        case .delete: history.deleteSelected()
        case .focusSearch: coordinator.popupState.searchFocusToken += 1
        case .showActions: coordinator.popupState.openActions(ActionCatalog.actions(for: coordinator))
        case .selectAll: history.selectAll()
        case .openSettings: coordinator.openSettings()
        case .showHelp: coordinator.popupState.overlay = .help
        }
    }
}
