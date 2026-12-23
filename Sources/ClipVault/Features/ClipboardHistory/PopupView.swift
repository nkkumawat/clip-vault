import SwiftUI
import AppKit
import ClipVaultCore

/// Root of the clipboard popup: header, sidebar, list, preview, footer and overlays.
struct PopupView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var history: HistoryViewModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var state: PopupState

    var body: some View {
        VStack(spacing: 0) {
            HeaderView()
            Divider()
            HStack(spacing: 0) {
                SidebarView().frame(width: Theme.sidebarWidth)
                Divider()
                ItemListView().frame(minWidth: 240, maxWidth: .infinity)
                if settings.showPreviewPane {
                    Divider()
                    PreviewPane().frame(width: settings.previewSize.width)
                }
            }
            Divider()
            FooterView()
        }
        .overlay(alignment: .bottom) {
            if let toast = history.toast {
                ToastView(message: toast)
                    .padding(.bottom, Theme.footerHeight + 10)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .id(toast)
            }
        }
        .overlay {
            if state.overlay != .none {
                ZStack {
                    Color.black.opacity(0.22).onTapGesture { state.dismissOverlay() }
                    switch state.overlay {
                    case .help: HelpOverlay()
                    case .actions: ActionPaletteView()
                    case .prompt: PromptView()
                    case .none: EmptyView()
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(settings.animationsEnabled ? .easeOut(duration: 0.14) : nil, value: state.overlay)
        .animation(settings.animationsEnabled ? .easeOut(duration: 0.16) : nil, value: history.toast)
    }
}

// MARK: Header

struct HeaderView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var history: HistoryViewModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var state: PopupState
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            LogoMark()
            TextField("Search clipboard history", text: $history.query)
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .focused($searchFocused)
                .accessibilityLabel("Search clipboard history")
            if !history.query.isEmpty {
                IconButton(symbol: "xmark.circle.fill", label: "Clear search") { _ = history.clearSearch() }
            }
            filterMenu
            IconButton(symbol: coordinator.isMonitoring ? "dot.radiowaves.left.and.right" : "pause.circle.fill",
                       label: coordinator.isMonitoring ? "Monitoring the clipboard. Click to pause." : "Monitoring is paused. Click to resume.",
                       tint: coordinator.isMonitoring ? .green : .orange) { coordinator.toggleMonitoring() }
            IconButton(symbol: "sidebar.right", label: settings.showPreviewPane ? "Hide preview" : "Show preview",
                       isActive: settings.showPreviewPane) { settings.showPreviewPane.toggle() }
            IconButton(symbol: "gearshape", label: "Settings") { coordinator.openSettings() }
        }
        .padding(.horizontal, 14)
        .frame(height: Theme.headerHeight)
        .onAppear { focusSearch() }
        .onChange(of: state.searchFocusToken) { _ in focusSearch() }
    }

    private func focusSearch() {
        DispatchQueue.main.async { searchFocused = true }
    }

    private var filterMenu: some View {
        Menu {
            Section("Type") {
                ForEach(["text", "image", "url", "file", "code", "color", "pdf"], id: \.self) { type in
                    Button(type == "url" ? "Links" : type.capitalized) { history.setFilter("type", type) }
                }
            }
            Section("Status") {
                Button("Pinned") { history.setFilter("is", "pinned") }
                Button("Favorites") { history.setFilter("is", "favorite") }
                Button("Sensitive") { history.setFilter("is", "sensitive") }
            }
            Section("Date") {
                Button("Today") { history.setFilter("after", "today") }
                Button("Last 7 Days") { history.setFilter("after", "7d") }
                Button("Last 30 Days") { history.setFilter("after", "30d") }
                Button("Older Than 30 Days") { history.setFilter("before", "30d") }
            }
            let apps = coordinator.store.sourceApplications()
            if !apps.isEmpty {
                Menu("Application") {
                    ForEach(apps, id: \.self) { app in Button(app) { history.setFilter("app", app) } }
                }
            }
            if !history.tags.isEmpty {
                Menu("Tag") {
                    ForEach(history.tags) { tag in Button(tag.name) { history.setFilter("tag", tag.name) } }
                }
            }
            if !history.collections.isEmpty {
                Menu("Collection") {
                    ForEach(history.collections) { collection in Button(collection.name) { history.setFilter("collection", collection.name) } }
                }
            }
            if !history.recentSearches.isEmpty {
                Divider()
                Menu("Recent Searches") {
                    ForEach(history.recentSearches, id: \.self) { recent in
                        Button(recent) { history.query = recent; history.reload() }
                    }
                    Divider()
                    Button("Clear Recent Searches") { history.clearSearchHistory() }
                }
            }
            Divider()
            Button("Clear Filters") { history.query = ""; history.reload() }.disabled(history.query.isEmpty)
            Button("Search Syntax Help") { state.overlay = .help }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(history.query.contains(":") ? Color.accentColor : Theme.secondaryText)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Filter")
        .accessibilityLabel("Filter")
    }
}

// MARK: Sidebar

struct SidebarView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var history: HistoryViewModel
    @EnvironmentObject private var state: PopupState

    static let library: [SearchScope] = [.all, .pinned, .favorites]
    static let types: [SearchScope] = [.images, .links, .files, .code, .text]

    /// Every scope in display order, used for Tab / Shift-Tab cycling.
    static func orderedScopes(_ history: HistoryViewModel) -> [SearchScope] {
        library + types + history.collections.map { .collection($0.id) } + history.tags.map { .tag($0.id) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(SidebarView.library, id: \.self) { row($0, title: $0.displayName, symbol: $0.symbolName) }

                header("Types")
                ForEach(SidebarView.types, id: \.self) { row($0, title: $0.displayName, symbol: $0.symbolName) }

                header("Collections") {
                    state.ask(PromptRequest(title: "New Collection", placeholder: "Collection name", confirmTitle: "Create") { name in
                        do { _ = try coordinator.store.createCollection(name) } catch { history.show(toast: error.localizedDescription) }
                        history.refreshOrganization()
                    })
                }
                if history.collections.isEmpty {
                    Text("No collections").font(.system(size: 11)).foregroundStyle(Theme.tertiaryText).padding(.horizontal, 10).padding(.vertical, 3)
                }
                ForEach(history.collections) { collection in
                    row(.collection(collection.id), title: collection.name, symbol: "folder", count: collection.itemCount)
                        .contextMenu {
                            Button("Rename…") {
                                state.ask(PromptRequest(title: "Rename Collection", placeholder: "Collection name",
                                                        initialText: collection.name, confirmTitle: "Rename") { name in
                                    do { try coordinator.store.renameCollection(id: collection.id, to: name) } catch { history.show(toast: error.localizedDescription) }
                                    history.refreshOrganization()
                                })
                            }
                            Button("Delete Collection", role: .destructive) {
                                try? coordinator.store.deleteCollection(id: collection.id)
                                if history.scope == .collection(collection.id) { history.scope = .all }
                                history.refreshOrganization()
                                history.show(toast: "Collection deleted — its items remain in history")
                            }
                        }
                }

                if !history.tags.isEmpty {
                    header("Tags")
                    ForEach(history.tags) { tag in
                        row(.tag(tag.id), title: tag.name, symbol: "tag", count: tag.itemCount)
                            .contextMenu {
                                Button("Rename…") {
                                    state.ask(PromptRequest(title: "Rename Tag", placeholder: "Tag name", initialText: tag.name, confirmTitle: "Rename") { name in
                                        do { try coordinator.store.renameTag(id: tag.id, to: name) } catch { history.show(toast: error.localizedDescription) }
                                        history.refreshOrganization()
                                    })
                                }
                                Button("Delete Tag", role: .destructive) {
                                    try? coordinator.store.deleteTag(id: tag.id)
                                    if history.scope == .tag(tag.id) { history.scope = .all }
                                    history.refreshOrganization()
                                }
                            }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
        }
        .accessibilityLabel("Sections")
    }

    private func header(_ title: String, add: (() -> Void)? = nil) -> some View {
        HStack {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.tertiaryText)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if let add {
                Button(action: add) {
                    Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                }
                .buttonStyle(.plain)
                .help("New \(title.dropLast())")
                .accessibilityLabel("New \(title.dropLast())")
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 3)
    }

    private func row(_ scope: SearchScope, title: String, symbol: String, count: Int? = nil) -> some View {
        SidebarRow(title: title, symbol: symbol, count: count, isSelected: history.scope == scope) { history.scope = scope }
    }
}

private struct SidebarRow: View {
    let title: String
    let symbol: String
    let count: Int?
    let isSelected: Bool
    let action: () -> Void
    @LocalState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(isSelected ? Color.accentColor : Theme.secondaryText)
                    .frame(width: 16)
                Text(title).font(.system(size: 12.5)).lineLimit(1)
                Spacer(minLength: 0)
                if let count, count > 0 {
                    Text("\(count)").font(.system(size: 10.5)).foregroundStyle(Theme.tertiaryText).monospacedDigit()
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? Color.primary.opacity(0.1) : (hovering ? Theme.hoverFill : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(count.map { "\(title), \($0) items" } ?? title)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}

// MARK: List

struct ItemListView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var history: HistoryViewModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var state: PopupState

    var body: some View {
        if history.items.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1, pinnedViews: []) {
                        ForEach(history.sections) { section in
                            Text(section.title.uppercased())
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.tertiaryText)
                                .padding(.horizontal, 10)
                                .padding(.top, 9)
                                .padding(.bottom, 2)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(section.items) { item in
                                ItemRow(item: item,
                                        isCursor: history.selectedID == item.id,
                                        isSelected: history.selection.contains(item.id),
                                        density: settings.density, dateStyle: settings.dateStyle,
                                        showSourceIcon: settings.showSourceIcons,
                                        revealed: state.revealed.contains(item.id),
                                        blobs: coordinator.store.blobs)
                                    .equatable()
                                    .id(item.id)
                                    .onTapGesture(count: 2) { coordinator.activate([item]) }
                                    .simultaneousGesture(TapGesture().onEnded {
                                        let flags = NSEvent.modifierFlags
                                        history.select(item.id, extend: flags.contains(.shift), toggle: flags.contains(.command))
                                    })
                                    .contextMenu { contextMenu(for: item) }
                                    .onAppear { history.loadMoreIfNeeded(near: item) }
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                }
                .onChange(of: history.selectedID) { id in
                    guard let id else { return }
                    proxy.scrollTo(id)
                }
            }
            .accessibilityLabel("Clipboard history")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: history.query.isEmpty ? "tray" : "magnifyingglass")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Theme.tertiaryText)
            Text(emptyTitle).font(.system(size: 14, weight: .medium))
            Text(emptyDetail)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var emptyTitle: String {
        if !history.query.isEmpty { return "No Results" }
        if coordinator.encryptionLocked { return "History Is Locked" }
        return history.scope == .all ? "Nothing Copied Yet" : "Nothing Here Yet"
    }

    private var emptyDetail: String {
        if !history.query.isEmpty { return "Nothing matches “\(history.query)”. Try fewer words, or press Esc to clear the search." }
        if coordinator.encryptionLocked { return "The encryption key for this history is not in your Keychain." }
        if !coordinator.isMonitoring { return "Monitoring is paused. Resume it from the menu bar to start saving what you copy." }
        return history.scope == .all ? "Copy something in any app and it will appear here." : "Items you add to this section will appear here."
    }

    @ViewBuilder
    private func contextMenu(for item: ClipItem) -> some View {
        // Acting on a row outside the current selection targets just that row.
        let prepare = { if !history.selection.contains(item.id) { history.select(item.id) } }
        Button("Copy") { prepare(); coordinator.copy(history.selectedItems) }
        Button("Paste") { prepare(); coordinator.paste(history.selectedItems) }
        Button("Paste as Plain Text") { prepare(); coordinator.paste(history.selectedItems, plain: true) }
        Divider()
        Button(item.isPinned ? "Unpin" : "Pin") { prepare(); history.togglePin() }
        Button(item.isFavorite ? "Remove from Favorites" : "Add to Favorites") { prepare(); history.toggleFavorite() }
        Button("More Actions…") { prepare(); state.openActions(ActionCatalog.actions(for: coordinator)) }
        Divider()
        Button("Delete", role: .destructive) { prepare(); history.deleteSelected() }
    }
}

struct ItemRow: View, Equatable {
    let item: ClipItem
    let isCursor: Bool
    let isSelected: Bool
    let density: LayoutDensity
    let dateStyle: DateStyle
    let showSourceIcon: Bool
    let revealed: Bool
    let blobs: BlobStore

    static func == (a: ItemRow, b: ItemRow) -> Bool {
        a.item == b.item && a.isCursor == b.isCursor && a.isSelected == b.isSelected && a.density == b.density
            && a.dateStyle == b.dateStyle && a.showSourceIcon == b.showSourceIcon && a.revealed == b.revealed
    }

    var body: some View {
        let compact = density == .compact
        HStack(spacing: 9) {
            ItemGlyph(item: item, blobs: blobs, size: compact ? 20 : 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayTitle(revealed: revealed))
                    .font(item.contentType == .code ? Theme.mono(12) : .system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !compact {
                    Text(item.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(isCursor ? Color.white.opacity(0.75) : Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                if item.isSensitive { Image(systemName: "lock.fill").help("Sensitive") }
                if item.isPinned { Image(systemName: "pin.fill").help("Pinned") }
                if item.isFavorite { Image(systemName: "star.fill").help("Favorite") }
            }
            .font(.system(size: 9.5))
            .foregroundStyle(isCursor ? Color.white.opacity(0.85) : Theme.secondaryText)
            if showSourceIcon { AppIconView(bundleIdentifier: item.sourceBundleIdentifier, size: compact ? 13 : 15) }
            Text(Formatters.short(item.lastUsedAt, style: dateStyle))
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(isCursor ? Color.white.opacity(0.75) : Theme.tertiaryText)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 8)
        .frame(height: Theme.rowHeight(density))
        .foregroundStyle(isCursor ? Color.white : Color.primary)
        .background(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
            .fill(isCursor ? Color.accentColor : (isSelected ? Color.accentColor.opacity(0.22) : .clear)))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    private var accessibilityLabel: String {
        var parts = [item.contentType.displayName, item.displayTitle(revealed: revealed)]
        if item.isPinned { parts.append("pinned") }
        if item.isFavorite { parts.append("favorite") }
        if item.isSensitive { parts.append("sensitive") }
        if let app = item.sourceApplication { parts.append("from \(app)") }
        parts.append(Formatters.short(item.lastUsedAt, style: .relative))
        return parts.joined(separator: ", ")
    }
}

// MARK: Footer

struct FooterView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var history: HistoryViewModel
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        HStack(spacing: 12) {
            if let problem = history.queryProblems.first {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else if history.isMultiSelecting {
                Text("\(history.selection.count) selected")
            } else {
                Text(countText)
            }
            if coordinator.store.cipher != nil {
                Label("Encrypted", systemImage: "lock.shield").help("History is encrypted at rest")
            }
            Spacer()
            hint(settings.combo(for: .copy).displayString, settings.defaultAction == .paste ? "Paste" : "Copy")
            hint(settings.combo(for: .paste).displayString, settings.defaultAction == .paste ? "Copy" : "Paste")
            hint(settings.combo(for: .showActions).displayString, "Actions")
            hint(settings.combo(for: .showHelp).displayString, "Help")
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.secondaryText)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: Theme.footerHeight)
    }

    private var countText: String {
        let shown = history.items.count
        if history.query.isEmpty, history.scope == .all {
            return "\(history.totalCount) item\(history.totalCount == 1 ? "" : "s")"
        }
        return "\(shown)\(history.hasMore ? "+" : "") result\(shown == 1 ? "" : "s")"
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            KeyCap(text: key)
            Text(label)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(key)")
    }
}
