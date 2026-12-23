import Foundation
import Testing
@testable import ClipVaultCore

/// Popup behaviour driven the way the keyboard drives it, without any views.
@MainActor
@Suite("History view model (popup behaviour)")
struct HistoryViewModelTests {
    let scratch = Scratch()

    /// Five entries, newest first: epsilon, delta, gamma, beta, alpha.
    private func makeModel(count: Int = 5, observe: Bool = false) throws -> (HistoryViewModel, [Int64]) {
        let store = try scratch.store()
        let names = ["alpha", "beta", "gamma", "delta", "epsilon"]
        let base = Date().addingTimeInterval(-600)
        var ids: [Int64] = []
        for i in 0..<count {
            let name = i < names.count ? names[i] : "entry \(i)"
            ids.append(try store.add("\(name) item", app: i % 2 == 0 ? "Notes" : "Terminal", date: base.addingTimeInterval(Double(i))).id)
        }
        return (HistoryViewModel(store: store, settings: scratch.settings, observeStore: observe), ids.reversed())
    }

    @Test func initialLoadSelectsNewest() throws {
        let (vm, ids) = try makeModel()
        #expect(vm.items.map(\.id) == ids)
        #expect(vm.items.first?.text == "epsilon item")
        #expect(vm.selectedID == ids[0])
        #expect(vm.selection == [ids[0]])
        #expect(vm.selectedItem?.id == ids[0])
        #expect(!vm.isMultiSelecting)
        #expect(!vm.hasMore)
        #expect(vm.totalCount == 5)
        #expect(vm.sections.map(\.title) == ["Today"])
        #expect(vm.queryProblems.isEmpty)
    }

    @Test func emptyHistory() throws {
        let vm = HistoryViewModel(store: try scratch.store(), settings: scratch.settings, observeStore: false)
        #expect(vm.items.isEmpty && vm.sections.isEmpty)
        #expect(vm.selectedID == nil && vm.selection.isEmpty)
        // Nothing here may crash on an empty list.
        vm.moveSelection(by: 1); vm.moveSelection(by: -1); vm.selectFirst(); vm.selectLast(); vm.selectAll()
        vm.toggleFavorite(); vm.togglePin(); vm.deleteSelected(); vm.addTag("x")
        #expect(vm.item(atPosition: 1) == nil)
        #expect(vm.clearSearch() == false)
    }

    @Test func arrowKeyNavigationClampsAtBothEnds() throws {
        let (vm, ids) = try makeModel()
        vm.moveSelection(by: 1)
        #expect(vm.selectedID == ids[1])
        vm.moveSelection(by: 1)
        #expect(vm.selectedID == ids[2])
        vm.moveSelection(by: -1)
        #expect(vm.selectedID == ids[1])
        vm.moveSelection(by: -10)
        #expect(vm.selectedID == ids[0])
        vm.moveSelection(by: 100)
        #expect(vm.selectedID == ids[4])
        vm.moveSelection(by: 1)
        #expect(vm.selectedID == ids[4])
        #expect(vm.selection == [ids[4]], "plain navigation keeps a single selection")
        vm.selectFirst()
        #expect(vm.selectedID == ids[0])
        vm.selectLast()
        #expect(vm.selectedID == ids[4])
    }

    @Test func shiftArrowExtendsFromAnchor() throws {
        let (vm, ids) = try makeModel()
        vm.select(ids[1])
        vm.moveSelection(by: 2, extend: true)
        #expect(vm.selection == Set(ids[1...3]))
        #expect(vm.selectedID == ids[3])
        #expect(vm.isMultiSelecting)
        #expect(vm.selectedItems.map(\.id) == Array(ids[1...3]), "selected items come back in list order")
        // Shrinking back towards the anchor.
        vm.moveSelection(by: -1, extend: true)
        #expect(vm.selection == Set(ids[1...2]))
        // Crossing the anchor selects in the other direction.
        vm.moveSelection(by: -2, extend: true)
        #expect(vm.selection == Set(ids[0...1]))
        // A plain move collapses the selection.
        vm.moveSelection(by: 1)
        #expect(vm.selection == [ids[1]])
    }

    @Test func commandClickTogglesIndividualItems() throws {
        let (vm, ids) = try makeModel()
        vm.select(ids[2], toggle: true)
        #expect(vm.selection == [ids[0], ids[2]])
        vm.select(ids[4], toggle: true)
        #expect(vm.selection == [ids[0], ids[2], ids[4]])
        vm.select(ids[2], toggle: true)
        #expect(vm.selection == [ids[0], ids[4]])
        // The last remaining item cannot be toggled off.
        vm.select(ids[4], toggle: true)
        vm.select(ids[0], toggle: true)
        #expect(vm.selection.count == 1)
        #expect(vm.selectedID != nil && vm.selection.contains(vm.selectedID!))
        // Unknown ids are ignored.
        vm.select(987_654)
        #expect(vm.selection.count == 1)
    }

    @Test func selectAllAndClear() throws {
        let (vm, ids) = try makeModel()
        vm.selectAll()
        #expect(vm.selection == Set(ids))
        #expect(vm.selectedItems.count == 5)
        vm.clearMultiSelection()
        #expect(vm.selection == [ids[0]])
    }

    @Test func searchFiltersAndResetsSelection() throws {
        let (vm, ids) = try makeModel()
        vm.moveSelection(by: 3)
        vm.query = "gamma"
        vm.reload()
        #expect(vm.items.map(\.id) == [ids[2]])
        #expect(vm.selectedID == ids[2])
        vm.query = "app:Terminal"
        vm.reload()
        #expect(vm.items.map(\.id) == [ids[1], ids[3]])
        vm.query = "type:bogus item"
        vm.reload()
        #expect(vm.queryProblems.count == 1)
        #expect(vm.items.count == 5, "an unknown filter is reported, not silently applied")
        vm.query = "zzzzzz"
        vm.reload()
        #expect(vm.items.isEmpty && vm.selectedID == nil && vm.selection.isEmpty)
    }

    @Test func typingSearchesAsynchronously() async throws {
        let (vm, ids) = try makeModel()
        vm.query = "del"
        vm.query = "delta"
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(vm.items.map(\.id) == [ids[1]])
        #expect(vm.selectedID == ids[1])
    }

    @Test func escapeClearsSearchThenReportsNothingToClear() throws {
        let (vm, ids) = try makeModel()
        vm.query = "beta"
        vm.reload()
        #expect(vm.items.count == 1)
        #expect(vm.clearSearch() == true)
        #expect(vm.query.isEmpty)
        #expect(vm.items.count == 5)
        #expect(vm.clearSearch() == false, "second Escape means: close the popup")

        // With a multi-selection, Escape first collapses the selection.
        vm.selectAll()
        #expect(vm.clearSearch() == true)
        #expect(vm.selection == [ids[0]])
        #expect(vm.clearSearch() == false)
    }

    @Test func favoriteToggle() throws {
        let (vm, ids) = try makeModel()
        vm.select(ids[2])
        vm.toggleFavorite()
        #expect(vm.items.first { $0.id == ids[2] }?.isFavorite == true)
        #expect(vm.selectedID == ids[2], "selection survives the reload")
        #expect(vm.toast == "Added to Favorites")
        #expect(try vm.store.item(id: ids[2])?.isFavorite == true)
        vm.toggleFavorite()
        #expect(vm.items.first { $0.id == ids[2] }?.isFavorite == false)
        #expect(vm.toast == "Removed from Favorites")

        // Mixed multi-selection: everything becomes a favorite; again: everything is cleared.
        vm.toggleFavorite()
        vm.select(ids[0])
        vm.select(ids[3], extend: true)
        vm.toggleFavorite()
        #expect(vm.items.filter(\.isFavorite).count == 4)
        #expect(vm.selection == Set(ids[0...3]))
        vm.toggleFavorite()
        #expect(vm.items.filter(\.isFavorite).isEmpty)

        vm.scope = .favorites
        #expect(vm.items.isEmpty)
    }

    @Test func pinMovesItemToTopSection() throws {
        let (vm, ids) = try makeModel()
        vm.select(ids[4])
        vm.togglePin()
        #expect(vm.sections.map(\.title) == ["Pinned", "Today"])
        #expect(vm.sections.first?.items.map(\.id) == [ids[4]])
        #expect(vm.items.first?.id == ids[4])
        #expect(vm.selectedID == ids[4])
        #expect(vm.toast == "Pinned")
        vm.scope = .pinned
        #expect(vm.items.map(\.id) == [ids[4]])
        vm.scope = .all
        vm.select(ids[4])
        vm.togglePin()
        #expect(vm.sections.map(\.title) == ["Today"])
        #expect(vm.items.map(\.id) == ids)
    }

    @Test func deleteLandsOnNeighbour() throws {
        let (vm, ids) = try makeModel()
        vm.select(ids[1])
        vm.deleteSelected()
        #expect(vm.items.map(\.id) == [ids[0], ids[2], ids[3], ids[4]])
        #expect(vm.selectedID == ids[2], "cursor moves to the item that followed")
        #expect(vm.toast == "Deleted")
        vm.selectLast()
        vm.deleteSelected()
        #expect(vm.selectedID == ids[3], "deleting the last item moves up")
        // Multi-delete.
        vm.selectAll()
        vm.deleteSelected()
        #expect(vm.items.isEmpty)
        #expect(vm.selectedID == nil)
        #expect(vm.toast == "Deleted 3 items")
        #expect(vm.store.count() == 0)
        #expect(vm.totalCount == 0)
    }

    @Test func deleteMiddleBlockOfMultiSelection() throws {
        let (vm, ids) = try makeModel()
        vm.select(ids[1])
        vm.select(ids[2], extend: true)
        vm.deleteSelected()
        #expect(vm.items.map(\.id) == [ids[0], ids[3], ids[4]])
        #expect(vm.selectedID == ids[3])
        #expect(vm.selection == [ids[3]])
    }

    @Test func scopes() throws {
        let (vm, ids) = try makeModel()
        let store = vm.store
        let link = try store.add("https://example.com", type: .url)
        let image = try store.addImage(TestImages.png())
        let code = try store.add("let x = 1", type: .code, language: "swift")
        vm.reload()
        #expect(vm.items.count == 8)
        vm.scope = .links
        #expect(vm.items.map(\.id) == [link.id])
        #expect(vm.selectedID == link.id)
        vm.scope = .images
        #expect(vm.items.map(\.id) == [image.id])
        vm.scope = .code
        #expect(vm.items.map(\.id) == [code.id])
        vm.scope = .text
        #expect(Set(vm.items.map(\.id)) == Set(ids))
        // Scope and query combine.
        vm.query = "alpha"
        vm.reload()
        #expect(vm.items.map(\.id) == [ids[4]])
        vm.scope = .links
        #expect(vm.items.isEmpty)
    }

    @Test func tagsAndCollectionsFromThePopup() throws {
        let (vm, ids) = try makeModel()
        vm.select(ids[0])
        vm.select(ids[1], extend: true)
        vm.addTag("#work")
        #expect(vm.tags.map(\.name) == ["work"])
        #expect(vm.tags.first?.itemCount == 2)
        #expect(vm.selection == Set(ids[0...1]))
        vm.select(ids[0])
        vm.removeTag("work")
        #expect(try vm.store.tagNames(for: ids[0]).isEmpty)
        #expect(try vm.store.tagNames(for: ids[1]) == ["work"])

        let a = try vm.store.createCollection("A"), b = try vm.store.createCollection("B")
        vm.refreshOrganization()
        #expect(vm.collections.map(\.name) == ["A", "B"])
        vm.addSelection(toCollection: a)
        vm.addSelection(toCollection: b)
        #expect(try vm.store.collectionNames(for: ids[0]) == ["A", "B"])
        vm.moveSelection(toCollection: b)
        #expect(try vm.store.collectionNames(for: ids[0]) == ["B"])
        vm.scope = .collection(b.id)
        #expect(vm.items.map(\.id) == [ids[0]])
        vm.removeSelection(fromCollection: b)
        #expect(vm.items.isEmpty)
        let tag = try #require(vm.tags.first)
        vm.scope = .tag(tag.id)
        #expect(vm.items.map(\.id) == [ids[1]])
    }

    @Test func paginationLoadsMoreOnDemand() throws {
        let total = HistoryViewModel.pageSize + 30
        let (vm, ids) = try makeModel(count: total)
        #expect(vm.items.count == HistoryViewModel.pageSize)
        #expect(vm.hasMore)
        #expect(vm.totalCount == total)
        // Near the top nothing happens.
        vm.loadMoreIfNeeded(near: vm.items[0])
        #expect(vm.items.count == HistoryViewModel.pageSize)
        vm.loadMoreIfNeeded(near: vm.items[HistoryViewModel.pageSize - 5])
        #expect(vm.items.count == total)
        #expect(!vm.hasMore)
        #expect(vm.items.map(\.id) == ids, "no duplicates or gaps across pages")
        vm.loadMore()
        #expect(vm.items.count == total)
    }

    @Test func keyboardNavigationPagesAutomatically() throws {
        let total = HistoryViewModel.pageSize + 30
        let (vm, ids) = try makeModel(count: total)
        vm.moveSelection(by: HistoryViewModel.pageSize + 10)
        #expect(vm.items.count == total)
        vm.selectLast()
        #expect(vm.selectedID == ids.last)
    }

    @Test func reloadKeepingSelectionPreservesLoadedPagesAndCursor() throws {
        let total = HistoryViewModel.pageSize + 30
        let (vm, ids) = try makeModel(count: total)
        vm.loadMore()
        vm.select(ids[total - 2])
        vm.toggleFavorite()
        #expect(vm.items.count == total)
        #expect(vm.selectedID == ids[total - 2])
    }

    @Test func filterMenuEditsTheQuery() throws {
        let (vm, ids) = try makeModel()
        vm.setFilter("app", "Terminal")
        #expect(vm.query == "app:Terminal")
        #expect(vm.items.map(\.id) == [ids[1], ids[3]])
        vm.setFilter("app", "Notes")
        #expect(vm.query == "app:Notes", "a filter key is replaced, not duplicated")
        vm.query = "item app:Notes"
        vm.setFilter("type", "text")
        #expect(vm.query == "item app:Notes type:text")
        vm.setFilter("app", "Google Chrome")
        #expect(vm.query == "item type:text app:\"Google Chrome\"")
        #expect(SearchQuery(parsing: vm.query).apps == ["Google Chrome"])
        vm.setFilter("app", nil)
        vm.setFilter("type", "")
        #expect(vm.query == "item")
        #expect(vm.items.count == 5)
    }

    @Test func quickAccessPositions() throws {
        let (vm, ids) = try makeModel()
        #expect(vm.item(atPosition: 1)?.id == ids[0])
        #expect(vm.item(atPosition: 5)?.id == ids[4])
        #expect(vm.item(atPosition: 0) == nil)
        #expect(vm.item(atPosition: 6) == nil)
        // Positions follow the visible order, so a pinned item becomes number one.
        vm.select(ids[3])
        vm.togglePin()
        #expect(vm.item(atPosition: 1)?.id == ids[3])
        #expect(vm.item(atPosition: 2)?.id == ids[0])
    }

    @Test func searchHistory() throws {
        let (vm, _) = try makeModel()
        vm.query = "alpha"
        vm.reload()
        vm.commitSearch()
        vm.query = "beta item"
        vm.reload()
        vm.commitSearch()
        #expect(vm.recentSearches == ["beta item", "alpha"])
        vm.query = "   "
        vm.commitSearch()
        #expect(vm.recentSearches.count == 2)
        vm.clearSearchHistory()
        #expect(vm.recentSearches.isEmpty)

        scratch.settings.saveSearchHistory = false
        vm.query = "gamma"
        vm.reload()
        vm.commitSearch()
        #expect(vm.recentSearches.isEmpty)
        #expect(try vm.store.recentSearches().isEmpty)
    }

    @Test func presentingThePopupResetsTransientState() throws {
        let (vm, ids) = try makeModel()
        vm.query = "beta"
        vm.reload()
        vm.prepareForPresentation()
        #expect(vm.query.isEmpty)
        #expect(vm.items.count == 5)
        #expect(vm.selectedID == ids[0])
    }

    @Test func fuzzySettingIsHonoured() throws {
        let (vm, ids) = try makeModel()
        vm.query = "epsln"
        vm.reload()
        #expect(vm.items.map(\.id) == [ids[0]])
        scratch.settings.fuzzySearch = false
        vm.reload()
        #expect(vm.items.isEmpty)
    }

    @Test func storeChangesRefreshTheListWhenObserving() async throws {
        let (vm, ids) = try makeModel(observe: true)
        vm.select(ids[2])
        let added = try vm.store.add("brand new capture")
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(vm.items.first?.id == added.id)
        #expect(vm.items.count == 6)
        #expect(vm.selectedID == ids[2], "a background capture does not steal the cursor")
        #expect(vm.totalCount == 6)
    }

    @Test func dateGrouping() throws {
        let store = try scratch.store()
        let now = Date()
        let calendar = Calendar.current
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now)!
        func ago(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: noon)! }
        try store.add("today a", date: ago(0))
        try store.add("today b", date: ago(0).addingTimeInterval(-60))
        try store.add("yesterday", date: ago(1))
        try store.add("this week", date: ago(3))
        try store.add("this month a", date: ago(10))
        try store.add("this month b", date: ago(29))
        try store.add("long ago", date: ago(200))
        let pinned = try store.add("pinned and old", date: ago(400))
        try store.setPinned(true, ids: [pinned.id])
        let items = try SearchEngine(store: store).search(SearchQuery())
        let sections = HistoryViewModel.group(items, dateStyleNow: noon, calendar: calendar)
        let month = DateFormatter(); month.dateFormat = "MMMM yyyy"
        #expect(sections.map(\.title) == ["Pinned", "Today", "Yesterday", "Previous 7 Days", "Previous 30 Days", month.string(from: ago(200))])
        #expect(sections.map(\.items.count) == [1, 2, 1, 1, 2, 1])
        #expect(sections.flatMap(\.items).map(\.id) == items.map(\.id), "grouping preserves order")
        #expect(Set(sections.map(\.id)).count == sections.count)
        #expect(HistoryViewModel.group([], dateStyleNow: noon).isEmpty)
    }
}
