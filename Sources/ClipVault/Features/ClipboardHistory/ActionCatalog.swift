import AppKit
import ClipVaultCore

/// Builds the list of actions available for the current selection. The ⌘K palette,
/// the "More" menu and the context menu all read from here, so they never drift apart.
@MainActor
enum ActionCatalog {
    static func actions(for coordinator: AppCoordinator) -> [PaletteAction] {
        let history = coordinator.history
        let settings = coordinator.settings
        let state = coordinator.popupState
        let items = history.selectedItems
        var out: [PaletteAction] = []

        func add(_ title: String, _ symbol: String, _ group: String, command: PopupCommand? = nil,
                 destructive: Bool = false, keepsOverlay: Bool = false, _ run: @escaping () -> Void) {
            out.append(PaletteAction(title: title, symbol: symbol, group: group,
                                     shortcut: command.map { settings.combo(for: $0).displayString },
                                     isDestructive: destructive, keepsOverlay: keepsOverlay, run: run))
        }

        guard let first = items.first else {
            add("Generate UUID", "number.square", "Tools") { coordinator.generateUUID() }
            add("Open Settings", "gearshape", "Tools", command: .openSettings) { coordinator.openSettings() }
            return out
        }
        let single = items.count == 1
        let allText = items.allSatisfy { $0.contentType.isTextual || $0.contentType == .file }
        let pasteIsDefault = settings.defaultAction == .paste

        // Clipboard
        add(single ? "Copy" : "Copy \(items.count) Items", "doc.on.doc", "Clipboard", command: pasteIsDefault ? .paste : .copy) {
            coordinator.copy(items)
        }
        add(single ? "Paste" : "Paste \(items.count) Items", "arrow.down.doc", "Clipboard", command: pasteIsDefault ? .copy : .paste) {
            coordinator.paste(items)
        }
        if allText {
            add("Paste as Plain Text", "textformat", "Clipboard", command: .pastePlainText) { coordinator.paste(items, plain: true) }
            add("Copy as Plain Text", "doc.plaintext", "Clipboard") { coordinator.copy(items, plain: true) }
        }
        if !single {
            add("Paste Sequentially", "list.number", "Clipboard") { coordinator.pasteSequentially(items) }
            if allText {
                for style in JoinStyle.allCases {
                    add("Paste \(style.displayName)", "text.insert", "Clipboard") { coordinator.paste(items, plain: true, join: style) }
                }
                for style in JoinStyle.allCases {
                    add("Copy \(style.displayName)", "doc.on.doc", "Clipboard") { coordinator.copy(items, plain: true, join: style) }
                }
            }
        }

        // Organize
        add(items.allSatisfy(\.isPinned) ? "Unpin" : "Pin", "pin", "Organize", command: .pin) { history.togglePin() }
        add(items.allSatisfy(\.isFavorite) ? "Remove from Favorites" : "Add to Favorites", "star", "Organize", command: .favorite) {
            history.toggleFavorite()
        }
        add("Add Tag…", "tag", "Organize", keepsOverlay: true) {
            state.ask(PromptRequest(title: "Add Tag", placeholder: "Tag name", confirmTitle: "Add", suggestsTags: true) { history.addTag($0) })
        }
        if single, let names = try? coordinator.store.tagNames(for: first.id) {
            for name in names {
                add("Remove Tag “\(name)”", "tag.slash", "Organize") { history.removeTag(name) }
            }
        }
        let memberOf = Set(single ? ((try? coordinator.store.collectionNames(for: first.id)) ?? []) : [])
        for collection in history.collections {
            if memberOf.contains(collection.name) {
                add("Remove from “\(collection.name)”", "folder.badge.minus", "Organize") { history.removeSelection(fromCollection: collection) }
            } else {
                add("Add to “\(collection.name)”", "folder.badge.plus", "Organize") { history.addSelection(toCollection: collection) }
                add("Move to “\(collection.name)”", "folder", "Organize") { history.moveSelection(toCollection: collection) }
            }
        }
        add("New Collection with Selection…", "folder.badge.plus", "Organize", keepsOverlay: true) {
            state.ask(PromptRequest(title: "New Collection", placeholder: "Collection name", confirmTitle: "Create") { name in
                do {
                    let collection = try coordinator.store.createCollection(name)
                    history.addSelection(toCollection: collection)
                } catch {
                    history.show(toast: error.localizedDescription)
                }
            })
        }

        if single {
            // Smart, content-aware actions.
            if first.contentType.isTextual {
                for action in SmartDetector.actions(for: first.text, contentType: first.contentType) {
                    add(action.title, action.symbol, "Smart Actions") { coordinator.perform(action, on: first) }
                }
                for transform in TextTransform.allCases {
                    add(transform.displayName, symbol(for: transform), transform.group.rawValue) { coordinator.apply(transform, to: first) }
                }
            }
            if first.contentType == .image {
                let maxSide = max(first.metadata.width ?? 0, first.metadata.height ?? 0)
                let isJPEG = first.metadata.imageFormat == "JPEG"
                add("Convert to \(isJPEG ? "PNG" : "JPEG")", "arrow.triangle.2.circlepath", "Image") {
                    coordinator.apply(.convert(isJPEG ? .png : .jpeg), to: first)
                }
                if maxSide > 2 {
                    add("Resize to 50%", "arrow.down.right.and.arrow.up.left", "Image") { coordinator.apply(.resize(max(1, maxSide / 2)), to: first) }
                }
                for side in [2048, 1024, 512] where maxSide > side {
                    add("Resize to Fit \(side) px", "arrow.down.right.and.arrow.up.left", "Image") { coordinator.apply(.resize(side), to: first) }
                }
                add("Compress (JPEG, Medium Quality)", "archivebox", "Image") { coordinator.apply(.compress(0.6), to: first) }
                add("Compress (JPEG, Low Quality)", "archivebox", "Image") { coordinator.apply(.compress(0.3), to: first) }
                add("Copy as Base64", "textformat.abc", "Image") { coordinator.copyImageAsBase64(first, dataURI: false) }
                add("Copy as Data URI", "link", "Image") { coordinator.copyImageAsBase64(first, dataURI: true) }
                add("Copy Dimensions", "ruler", "Image") {
                    coordinator.copyPlain("\(first.metadata.width ?? 0)×\(first.metadata.height ?? 0)", toast: "Dimensions copied")
                }
                add("Save Image…", "square.and.arrow.down", "Image") { coordinator.saveToFile(first) }
            }
            if first.contentType == .pdf {
                add("Save PDF…", "square.and.arrow.down", "File") { coordinator.saveToFile(first) }
            }
            if first.contentType == .file {
                add("Reveal in Finder", "folder", "File") { coordinator.revealInFinder(first) }
                add("Copy Path", "doc.on.clipboard", "File") { coordinator.copyPlain(first.text, toast: "Path copied") }
                if let path = first.metadata.filePaths?.first {
                    add("Copy File Name", "doc.text", "File") {
                        coordinator.copyPlain((path as NSString).lastPathComponent, toast: "File name copied")
                    }
                }
            }
            if first.isSensitive {
                let shown = state.revealed.contains(first.id)
                add(shown ? "Hide Sensitive Content" : "Reveal Sensitive Content", shown ? "eye.slash" : "eye", "Privacy") {
                    if shown { state.revealed.remove(first.id) } else { state.revealed.insert(first.id) }
                }
            }
        }

        // Tools
        add("Generate UUID", "number.square", "Tools") { coordinator.generateUUID() }
        add(single ? "Export This Item…" : "Export \(items.count) Items…", "square.and.arrow.up", "Tools") {
            coordinator.hidePopup()
            coordinator.exportHistory(itemIDs: items.map(\.id), includeSensitive: true)
        }
        add(single ? "Delete" : "Delete \(items.count) Items", "trash", "Danger", command: .delete, destructive: true) {
            history.deleteSelected()
        }
        return out
    }

    private static func symbol(for transform: TextTransform) -> String {
        switch transform.group {
        case .json: return "curlybraces"
        case .encoding: return "lock.rectangle"
        case .letterCase: return "textformat"
        case .lines: return "text.alignleft"
        }
    }
}
