import AppKit
import ClipVaultCore

/// The custom menu bar glyph: a clipboard with a vault dial. Drawn in code so it is
/// crisp at any scale and adapts to the menu bar as a template image.
enum MenuBarIcon {
    static func image(paused: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let alpha: CGFloat = paused ? 0.45 : 1
            NSColor.black.withAlphaComponent(alpha).set()

            let body = NSBezierPath(roundedRect: NSRect(x: 3.2, y: 1.6, width: 11.6, height: 13.4), xRadius: 2.6, yRadius: 2.6)
            body.lineWidth = 1.35
            body.stroke()

            NSBezierPath(roundedRect: NSRect(x: 6.4, y: 13.4, width: 5.2, height: 3.1), xRadius: 1.3, yRadius: 1.3).fill()

            let dial = NSBezierPath(ovalIn: NSRect(x: 5.9, y: 4.5, width: 6.2, height: 6.2))
            dial.lineWidth = 1.25
            dial.stroke()
            NSBezierPath(ovalIn: NSRect(x: 8.1, y: 6.7, width: 1.8, height: 1.8)).fill()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: 9, y: 9.4))
            tick.line(to: NSPoint(x: 9, y: 10.7))
            tick.lineWidth = 1.2
            tick.lineCapStyle = .round
            tick.stroke()

            if paused {
                NSColor.black.set()
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: 2.2, y: 2.2))
                slash.line(to: NSPoint(x: 15.8, y: 15.8))
                slash.lineWidth = 1.5
                slash.lineCapStyle = .round
                slash.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// The menu bar item: the always-visible monitoring indicator plus quick actions.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private unowned let coordinator: AppCoordinator
    private static let recentCount = 10

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        refreshIcon()
    }

    /// Updates the glyph so the monitoring state is visible at a glance.
    func refreshIcon() {
        let paused = !coordinator.isMonitoring
        item.button?.image = MenuBarIcon.image(paused: paused)
        item.button?.toolTip = paused ? "ClipVault — monitoring paused" : "ClipVault — monitoring the clipboard"
        item.button?.setAccessibilityLabel(paused ? "ClipVault, monitoring paused" : "ClipVault, monitoring the clipboard")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        add(menu, "Open ClipVault  \(coordinator.settings.openShortcut.displayString)", #selector(openPopup))
        menu.addItem(.separator())

        let status: String
        if coordinator.encryptionLocked {
            status = "Locked — encryption key unavailable"
        } else if coordinator.settings.monitoringPaused {
            status = "Monitoring paused"
        } else {
            status = "Monitoring the clipboard"
        }
        let statusItem = NSMenuItem(title: status, action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        statusItem.image = NSImage(systemSymbolName: coordinator.isMonitoring ? "circle.fill" : "pause.circle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .regular))
        menu.addItem(statusItem)
        if let skip = coordinator.lastSkip {
            let info = NSMenuItem(title: "Last copy not saved: \(skip)", action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
        }

        let recent = (try? coordinator.store.recent(limit: StatusItemController.recentCount)) ?? []
        if !recent.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(title: "Recent", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for (index, entry) in recent.enumerated() {
                var title = entry.isSensitive ? SensitiveDataDetector.mask(entry.title) : entry.title
                title = title.replacingOccurrences(of: "\t", with: " ")
                if title.count > 48 { title = String(title.prefix(48)) + "…" }
                let menuItem = NSMenuItem(title: title, action: #selector(copyRecent(_:)), keyEquivalent: index < 9 ? "\(index + 1)" : "")
                menuItem.keyEquivalentModifierMask = [.command]
                menuItem.target = self
                menuItem.representedObject = entry.id
                menuItem.image = NSImage(systemSymbolName: entry.contentType.symbolName, accessibilityDescription: entry.contentType.displayName)
                menu.addItem(menuItem)
            }
        }

        menu.addItem(.separator())
        add(menu, coordinator.settings.monitoringPaused ? "Resume Monitoring" : "Pause Monitoring", #selector(toggleMonitoring))
            .isEnabled = !coordinator.encryptionLocked
        add(menu, "Clear History…", #selector(clearHistory)).isEnabled = coordinator.store.count() > 0
        menu.addItem(.separator())
        add(menu, "Settings…", #selector(openSettings), key: ",")
        add(menu, "About ClipVault", #selector(showAbout))
        menu.addItem(.separator())
        add(menu, "Quit ClipVault", #selector(quit), key: "q")
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        menuItem.target = self
        menu.addItem(menuItem)
        return menuItem
    }

    @objc private func openPopup() { coordinator.showPopup() }
    @objc private func toggleMonitoring() { coordinator.toggleMonitoring() }
    @objc private func clearHistory() { coordinator.confirmClearHistory() }
    @objc private func openSettings() { coordinator.openSettings() }
    @objc private func showAbout() { coordinator.showAbout() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func copyRecent(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? Int64, let entry = try? coordinator.store.item(id: id) else { return }
        coordinator.copy([entry])
    }
}
