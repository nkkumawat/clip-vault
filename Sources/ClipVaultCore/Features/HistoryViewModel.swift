import Foundation
import Combine

public struct ItemSection: Identifiable, Equatable, Sendable {
    public let title: String
    public var items: [ClipItem]
    public var id: String { title }
}

/// State and behaviour of the clipboard popup, independent of any view code.
/// Everything the popup can do by keyboard is a method here, which is what the
/// tests drive.
@MainActor
public final class HistoryViewModel: ObservableObject {
    public let store: ItemStore
    public let settings: AppSettings
    public nonisolated static let pageSize = 150

    @Published public var query: String = "" {
        didSet { if query != oldValue { scheduleSearch() } }
    }
    @Published public var scope: SearchScope = .all {
        didSet { if scope != oldValue { reload() } }
    }
    @Published public private(set) var items: [ClipItem] = []
    @Published public private(set) var sections: [ItemSection] = []
    /// The keyboard cursor.
    @Published public private(set) var selectedID: Int64?
    /// Every selected item, including the cursor. More than one means multi-select.
    @Published public private(set) var selection: Set<Int64> = []
    @Published public private(set) var collections: [ClipCollection] = []
    @Published public private(set) var tags: [ClipTag] = []
    @Published public private(set) var recentSearches: [String] = []
    @Published public private(set) var queryProblems: [String] = []
    @Published public private(set) var hasMore = false
    @Published public private(set) var totalCount = 0
    /// A short confirmation shown briefly at the bottom of the popup.
    @Published public var toast: String?

    private var generation = 0
    private var searchTask: Task<Void, Never>?
    private var anchorID: Int64?
    private var subscriptions = Set<AnyCancellable>()
    private var toastTask: Task<Void, Never>?

    public init(store: ItemStore, settings: AppSettings, observeStore: Bool = true) {
        self.store = store
        self.settings = settings
        if observeStore {
            store.didChange
                .receive(on: DispatchQueue.main)
                .debounce(for: .milliseconds(40), scheduler: DispatchQueue.main)
                .sink { [weak self] in self?.reload(keepingSelection: true) }
                .store(in: &subscriptions)
        }
        reload()
    }

    // MARK: Loading

    private var engine: SearchEngine { SearchEngine(store: store, fuzzyEnabled: settings.fuzzySearch) }

    /// Runs the current query synchronously and replaces the list.
    public func reload(keepingSelection: Bool = false) {
        generation += 1
        searchTask?.cancel()
        let parsed = SearchQuery(parsing: query)
        let limit = keepingSelection ? max(items.count, HistoryViewModel.pageSize) : HistoryViewModel.pageSize
        let found = (try? engine.search(parsed, scope: scope, limit: limit + 1)) ?? []
        apply(found, limit: limit, problems: parsed.problems, keepingSelection: keepingSelection)
        refreshOrganization()
    }

    /// Debounced, off-main search used while typing.
    private func scheduleSearch() {
        generation += 1
        let token = generation
        let text = query
        let scope = scope
        let engine = engine
        let delay = UInt64(max(0, settings.searchDebounceMilliseconds)) * 1_000_000
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            if Task.isCancelled { return }
            let parsed = SearchQuery(parsing: text)
            let found = await Task.detached(priority: .userInitiated) {
                (try? engine.search(parsed, scope: scope, limit: HistoryViewModel.pageSize + 1)) ?? []
            }.value
            guard let self, !Task.isCancelled, token == self.generation else { return }
            self.apply(found, limit: HistoryViewModel.pageSize, problems: parsed.problems, keepingSelection: false)
        }
    }

    private func apply(_ found: [ClipItem], limit: Int, problems: [String], keepingSelection: Bool) {
        hasMore = found.count > limit
        items = Array(found.prefix(limit))
        queryProblems = problems
        sections = HistoryViewModel.group(items, dateStyleNow: Date())
        let ids = Set(items.map(\.id))
        if keepingSelection, let selectedID, ids.contains(selectedID) {
            selection = selection.intersection(ids)
            if selection.isEmpty { selection = [selectedID] }
        } else {
            selectedID = items.first?.id
            selection = selectedID.map { [$0] } ?? []
            anchorID = selectedID
        }
    }

    /// Appends the next page when the user nears the end of the list.
    public func loadMoreIfNeeded(near item: ClipItem) {
        guard hasMore, let index = items.firstIndex(where: { $0.id == item.id }), index >= items.count - 20 else { return }
        loadMore()
    }

    public func loadMore() {
        guard hasMore else { return }
        let parsed = SearchQuery(parsing: query)
        let more = (try? engine.search(parsed, scope: scope, limit: HistoryViewModel.pageSize + 1, offset: items.count)) ?? []
        let known = Set(items.map(\.id))
        hasMore = more.count > HistoryViewModel.pageSize
        items += more.prefix(HistoryViewModel.pageSize).filter { !known.contains($0.id) }
        sections = HistoryViewModel.group(items, dateStyleNow: Date())
    }

    public func refreshOrganization() {
        collections = (try? store.collections()) ?? []
        tags = (try? store.tags()) ?? []
        recentSearches = settings.saveSearchHistory ? ((try? store.recentSearches()) ?? []) : []
        totalCount = store.count()
    }

    /// Groups an ordered list into Pinned / Today / Yesterday / … sections.
    public static func group(_ items: [ClipItem], dateStyleNow now: Date, calendar: Calendar = .current) -> [ItemSection] {
        var sections: [ItemSection] = []
        let monthFormatter = DateFormatter()
        monthFormatter.dateFormat = "MMMM yyyy"
        let today = calendar.startOfDay(for: now)
        func title(for item: ClipItem) -> String {
            if item.isPinned { return "Pinned" }
            let day = calendar.startOfDay(for: item.lastUsedAt)
            let days = calendar.dateComponents([.day], from: day, to: today).day ?? 0
            if days <= 0 { return "Today" }
            if days == 1 { return "Yesterday" }
            if days < 7 { return "Previous 7 Days" }
            if days < 30 { return "Previous 30 Days" }
            return monthFormatter.string(from: item.lastUsedAt)
        }
        for item in items {
            let name = title(for: item)
            if let index = sections.firstIndex(where: { $0.title == name }) {
                sections[index].items.append(item)
            } else {
                sections.append(ItemSection(title: name, items: [item]))
            }
        }
        return sections
    }

    // MARK: Selection

    public var selectedItem: ClipItem? { selectedID.flatMap { id in items.first { $0.id == id } } }

    /// Selected items in list order.
    public var selectedItems: [ClipItem] { items.filter { selection.contains($0.id) } }

    public var isMultiSelecting: Bool { selection.count > 1 }

    private var flatOrder: [Int64] { sections.flatMap { $0.items.map(\.id) } }

    public func select(_ id: Int64, extend: Bool = false, toggle: Bool = false) {
        guard items.contains(where: { $0.id == id }) else { return }
        if toggle {
            if selection.contains(id), selection.count > 1 {
                selection.remove(id)
                if selectedID == id { selectedID = flatOrder.first { selection.contains($0) } }
            } else {
                selection.insert(id)
                selectedID = id
            }
            anchorID = id
        } else if extend, let anchor = anchorID, let a = flatOrder.firstIndex(of: anchor), let b = flatOrder.firstIndex(of: id) {
            selection = Set(flatOrder[min(a, b)...max(a, b)])
            selectedID = id
        } else {
            selectedID = id
            selection = [id]
            anchorID = id
        }
    }

    /// Moves the cursor. With `extend`, grows the selection from the anchor (Shift+Arrow).
    public func moveSelection(by delta: Int, extend: Bool = false) {
        let order = flatOrder
        guard !order.isEmpty else { return }
        let current = selectedID.flatMap { order.firstIndex(of: $0) } ?? (delta > 0 ? -1 : order.count)
        let next = min(max(current + delta, 0), order.count - 1)
        select(order[next], extend: extend)
        if next >= order.count - 20 { loadMore() }
    }

    public func selectFirst() { if let first = flatOrder.first { select(first) } }
    public func selectLast() { if let last = flatOrder.last { select(last) } }

    public func selectAll() {
        selection = Set(items.map(\.id))
        if selectedID == nil { selectedID = items.first?.id }
    }

    public func clearMultiSelection() {
        if let selectedID { selection = [selectedID] }
    }

    /// The item at a 1-based position, for ⌘1…⌘9 quick access.
    public func item(atPosition position: Int) -> ClipItem? {
        let order = flatOrder
        guard position >= 1, position <= order.count else { return nil }
        return items.first { $0.id == order[position - 1] }
    }

    // MARK: Search

    /// Escape: clears the search if there is one. Returns `false` when there was nothing
    /// to clear, meaning the popup should close.
    public func clearSearch() -> Bool {
        if isMultiSelecting {
            clearMultiSelection()
            return true
        }
        guard !query.isEmpty else { return false }
        query = ""
        reload()
        return true
    }

    /// Records the query in search history once the user acts on a result.
    public func commitSearch() {
        guard settings.saveSearchHistory, !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        try? store.recordSearch(query)
        recentSearches = (try? store.recentSearches()) ?? []
    }

    public func clearSearchHistory() {
        try? store.clearSearchHistory()
        recentSearches = []
    }

    /// Adds or replaces a `key:value` filter in the query (used by the filter menu).
    public func setFilter(_ key: String, _ value: String?) {
        var tokens = SearchQuery.tokenize(query).filter { !$0.lowercased().hasPrefix(key.lowercased() + ":") }
        if let value, !value.isEmpty {
            tokens.append(value.contains(" ") ? "\(key):\"\(value)\"" : "\(key):\(value)")
        }
        query = tokens.joined(separator: " ")
        reload()
    }

    // MARK: Actions on the selection

    public func toggleFavorite() {
        let targets = selectedItems
        guard !targets.isEmpty else { return }
        let value = !targets.allSatisfy(\.isFavorite)
        try? store.setFavorite(value, ids: targets.map(\.id))
        reload(keepingSelection: true)
        show(toast: value ? "Added to Favorites" : "Removed from Favorites")
    }

    public func togglePin() {
        let targets = selectedItems
        guard !targets.isEmpty else { return }
        let value = !targets.allSatisfy(\.isPinned)
        try? store.setPinned(value, ids: targets.map(\.id))
        reload(keepingSelection: true)
        show(toast: value ? "Pinned" : "Unpinned")
    }

    public func deleteSelected() {
        let order = flatOrder
        let targets = selection
        guard !targets.isEmpty else { return }
        // Land on the item after the deleted block, or the one before it.
        let lastIndex = order.lastIndex(where: { targets.contains($0) }) ?? 0
        let successor = order[(lastIndex + 1)...].first { !targets.contains($0) }
            ?? order[..<lastIndex].last { !targets.contains($0) }
        try? store.delete(ids: Array(targets), secure: settings.secureDelete)
        reload(keepingSelection: true)
        if let successor, items.contains(where: { $0.id == successor }) { select(successor) }
        show(toast: targets.count == 1 ? "Deleted" : "Deleted \(targets.count) items")
    }

    public func addTag(_ name: String) {
        let ids = Array(selection)
        guard !ids.isEmpty else { return }
        do {
            try store.addTag(name, to: ids)
            show(toast: "Tagged “\(ItemStore.normalize(name: name))”")
        } catch { show(toast: error.localizedDescription) }
        reload(keepingSelection: true)
    }

    public func removeTag(_ name: String) {
        try? store.removeTag(name, from: Array(selection))
        reload(keepingSelection: true)
    }

    public func addSelection(toCollection collection: ClipCollection) {
        try? store.add(items: Array(selection), toCollection: collection.id)
        reload(keepingSelection: true)
        show(toast: "Added to \(collection.name)")
    }

    public func moveSelection(toCollection collection: ClipCollection) {
        try? store.move(items: Array(selection), toCollection: collection.id)
        reload(keepingSelection: true)
        show(toast: "Moved to \(collection.name)")
    }

    public func removeSelection(fromCollection collection: ClipCollection) {
        try? store.remove(items: Array(selection), fromCollection: collection.id)
        reload(keepingSelection: true)
        show(toast: "Removed from \(collection.name)")
    }

    public func show(toast message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    /// Resets transient state each time the popup opens.
    public func prepareForPresentation() {
        if !query.isEmpty { query = "" }
        reload()
    }
}

/// Builds the text for multi-item copy and paste.
public enum JoinStyle: String, CaseIterable, Sendable {
    case newline, comma, markdownList

    public var displayName: String {
        switch self {
        case .newline: return "Joined by New Lines"
        case .comma: return "Joined by Commas"
        case .markdownList: return "As a Markdown List"
        }
    }

    public func join(_ texts: [String]) -> String {
        switch self {
        case .newline: return texts.joined(separator: "\n")
        case .comma: return texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: ", ")
        case .markdownList:
            return texts.map { text in
                let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false)
                // Continuation lines are indented so multi-line entries stay inside their bullet.
                return "- " + lines.enumerated().map { $0.offset == 0 ? String($0.element) : "  " + $0.element }.joined(separator: "\n")
            }.joined(separator: "\n")
        }
    }
}
