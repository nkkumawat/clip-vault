import Foundation
import Testing
@testable import ClipVaultCore

@Suite("Tags")
struct TagTests {
    let scratch = Scratch()

    @Test func createIsIdempotentAndNormalised() throws {
        let store = try scratch.store()
        let a = try store.createTag("  #Work ")
        let b = try store.createTag("work")
        #expect(a.name == "Work")
        #expect(a.id == b.id)
        #expect(try store.tags().count == 1)
        #expect(throws: StoreError.invalidName) { try store.createTag("  # ") }
    }

    @Test func addRemoveAndCounts() throws {
        let store = try scratch.store()
        let x = try store.add("one"), y = try store.add("two")
        try store.addTag("work", to: [x.id, y.id])
        try store.addTag("urgent", to: [x.id])
        try store.addTag("work", to: [x.id])   // no duplicate link
        #expect(try store.tagNames(for: x.id) == ["urgent", "work"])
        #expect(try store.tagNames(for: y.id) == ["work"])
        #expect(try store.tags().first { $0.name == "work" }?.itemCount == 2)
        try store.removeTag("WORK", from: [x.id])
        #expect(try store.tagNames(for: x.id) == ["urgent"])
        #expect(try store.tags().first { $0.name == "work" }?.itemCount == 1)
    }

    @Test func rename() throws {
        let store = try scratch.store()
        let x = try store.add("one")
        try store.addTag("work", to: [x.id])
        let other = try store.createTag("home")
        let work = try #require(try store.tags().first { $0.name == "work" })
        try store.renameTag(id: work.id, to: "office")
        #expect(try store.tagNames(for: x.id) == ["office"])
        #expect(throws: StoreError.duplicateName("HOME")) { try store.renameTag(id: work.id, to: "HOME") }
        #expect(throws: StoreError.invalidName) { try store.renameTag(id: work.id, to: "   ") }
        // Changing only the case of a tag's own name is allowed.
        try store.renameTag(id: other.id, to: "Home")
        #expect(try store.tags().map(\.name).sorted() == ["Home", "office"])
    }

    @Test func deleteRemovesLinksButNotItems() throws {
        let store = try scratch.store()
        let x = try store.add("one")
        try store.addTag("work", to: [x.id])
        let tag = try #require(try store.tags().first)
        try store.deleteTag(id: tag.id)
        #expect(try store.tags().isEmpty)
        #expect(try store.tagNames(for: x.id).isEmpty)
        #expect(store.count() == 1)
        #expect(try store.db.scalarInt("SELECT COUNT(*) FROM clipboard_item_tags") == 0)
    }

    @Test func deletingItemRemovesLinks() throws {
        let store = try scratch.store()
        let x = try store.add("one")
        try store.addTag("work", to: [x.id])
        try store.delete(ids: [x.id])
        #expect(try store.db.scalarInt("SELECT COUNT(*) FROM clipboard_item_tags") == 0)
        #expect(try store.tags().first?.itemCount == 0)
    }

    @Test func suggestions() throws {
        let store = try scratch.store()
        for name in ["development", "design", "side-dev", "work"] { try store.createTag(name) }
        #expect(try store.suggestTags(prefix: "de") == ["design", "development", "side-dev"])
        #expect(try store.suggestTags(prefix: "#DEV") == ["development", "side-dev"])
        #expect(try store.suggestTags(prefix: "") == ["design", "development", "side-dev", "work"])
        #expect(try store.suggestTags(prefix: "", limit: 2).count == 2)
        #expect(try store.suggestTags(prefix: "zzz").isEmpty)
    }
}

@Suite("Collections")
struct CollectionTests {
    let scratch = Scratch()

    @Test func createRenameDelete() throws {
        let store = try scratch.store()
        let work = try store.createCollection(" Work ")
        #expect(work.name == "Work")
        #expect(try store.createCollection("work").id == work.id)
        let personal = try store.createCollection("Personal")
        #expect(throws: StoreError.invalidName) { try store.createCollection("  ") }
        #expect(throws: StoreError.duplicateName("personal")) { try store.renameCollection(id: work.id, to: "personal") }
        try store.renameCollection(id: work.id, to: "Office")
        #expect(try store.collections().map(\.name) == ["Office", "Personal"])
        let x = try store.add("one")
        try store.add(items: [x.id], toCollection: personal.id)
        try store.deleteCollection(id: personal.id)
        #expect(try store.collections().map(\.name) == ["Office"])
        #expect(store.count() == 1, "deleting a collection keeps its items")
        #expect(try store.collectionNames(for: x.id).isEmpty)
    }

    @Test func addMultipleMoveAndRemove() throws {
        let store = try scratch.store()
        let a = try store.createCollection("A"), b = try store.createCollection("B"), c = try store.createCollection("C")
        let x = try store.add("one"), y = try store.add("two"), z = try store.add("three")
        try store.add(items: [x.id, y.id, z.id], toCollection: a.id)
        try store.add(items: [x.id], toCollection: b.id)
        try store.add(items: [x.id], toCollection: a.id)   // idempotent
        #expect(try store.collections().first { $0.id == a.id }?.itemCount == 3)
        #expect(try store.collectionNames(for: x.id) == ["A", "B"])

        try store.move(items: [x.id, y.id], toCollection: c.id)
        #expect(try store.collectionNames(for: x.id) == ["C"])
        #expect(try store.collectionNames(for: y.id) == ["C"])
        #expect(try store.collectionNames(for: z.id) == ["A"])

        try store.remove(items: [x.id], fromCollection: c.id)
        #expect(try store.collectionNames(for: x.id).isEmpty)
        #expect(try store.collections().first { $0.id == c.id }?.itemCount == 1)
    }
}

@Suite("Favorites, pinning and item basics")
struct FlagTests {
    let scratch = Scratch()

    @Test func favoriteAndPinPersistAndCancelExpiry() throws {
        let store = try scratch.store()
        let x = try store.add("secret-ish", sensitive: true, expires: Date().addingTimeInterval(60))
        let y = try store.add("other", expires: Date().addingTimeInterval(60))
        #expect(try store.item(id: x.id)?.expiresAt != nil)
        try store.setFavorite(true, ids: [x.id])
        try store.setPinned(true, ids: [y.id])
        #expect(try store.item(id: x.id)?.isFavorite == true)
        #expect(try store.item(id: x.id)?.expiresAt == nil)
        #expect(try store.item(id: y.id)?.isPinned == true)
        #expect(try store.item(id: y.id)?.expiresAt == nil)
        try store.setFavorite(false, ids: [x.id])
        #expect(try store.item(id: x.id)?.isFavorite == false)
    }

    @Test func longTextIsTruncatedInListsButFullOnDemand() throws {
        let store = try scratch.store()
        let long = String(repeating: "abcdefghij", count: 1000)
        let item = try store.add(long)
        #expect(item.text.count == ItemStore.previewCharacters)
        #expect(item.textLength == 10_000)
        #expect(item.isTextTruncated)
        #expect(try store.fullText(id: item.id) == long)
        #expect(throws: StoreError.notFound) { try store.fullText(id: 9999) }
    }

    @Test func titles() throws {
        let store = try scratch.store()
        #expect(try store.add("\n  first line\nsecond").title == "first line")
        #expect(try store.addImage(TestImages.png(width: 3, height: 2)).title == "Image 3×2")
    }

    @Test func touchMovesToTop() throws {
        let store = try scratch.store()
        let old = try store.add("old", date: Date().addingTimeInterval(-500))
        _ = try store.add("new", date: Date().addingTimeInterval(-100))
        try store.touch(id: old.id)
        #expect(try store.recent(limit: 1).first?.id == old.id)
    }

    @Test func itemsByIDsPreservesRequestedOrder() throws {
        let store = try scratch.store()
        let a = try store.add("a"), b = try store.add("b"), c = try store.add("c")
        #expect(try store.items(ids: [c.id, a.id, 999, b.id]).map(\.id) == [c.id, a.id, b.id])
    }

    @Test func changeNotifications() throws {
        let store = try scratch.store()
        var count = 0
        let sub = store.didChange.sink { count += 1 }
        let x = try store.add("x")
        #expect(count >= 1)
        let before = count
        try store.delete(ids: [x.id])
        #expect(count > before)
        sub.cancel()
    }

    @Test func settingsKeyValue() throws {
        let store = try scratch.store()
        #expect(store.setting("k") == nil)
        try store.setSetting("k", "v1")
        try store.setSetting("k", "v2")
        #expect(store.setting("k") == "v2")
        try store.setSetting("k", nil)
        #expect(store.setting("k") == nil)
    }

    @Test func searchHistory() throws {
        let store = try scratch.store()
        try store.recordSearch("first query")
        try store.recordSearch("second")
        try store.recordSearch("FIRST QUERY")   // case-insensitive upsert moves it to the front
        try store.recordSearch("x")             // too short to record
        let recent = try store.recentSearches()
        #expect(recent.count == 2)
        #expect(recent.first?.lowercased() == "first query")
        for i in 0..<60 { try store.recordSearch("query number \(i)") }
        #expect(try store.recentSearches(limit: 100).count == 50)
        try store.clearSearchHistory()
        #expect(try store.recentSearches().isEmpty)
    }

    @Test func rulePersistenceAndOrdering() throws {
        let store = try scratch.store()
        let a = try store.save(rule: AutomationRule(name: "A", matchMode: .any, conditions: [RuleCondition(.containsText, "x", negate: true)],
                                                    actions: [RuleAction(.addTag, "t")]))
        let b = try store.save(rule: AutomationRule(name: "B", conditions: [RuleCondition(.isSensitive)], actions: [RuleAction(.ignore)], enabled: false))
        #expect(a.id != 0 && b.id != 0 && a.priority < b.priority)
        var rules = try store.rules()
        #expect(rules.map(\.name) == ["A", "B"])
        #expect(rules[0].matchMode == .any)
        #expect(rules[0].conditions.first?.negate == true)
        #expect(rules[0].conditions.first?.kind == .containsText)
        #expect(rules[0].actions.first?.value == "t")
        #expect(rules[1].enabled == false)

        try store.reorderRules(ids: [b.id, a.id])
        #expect(try store.rules().map(\.name) == ["B", "A"])

        var edited = try #require(try store.rules().first { $0.id == a.id })
        edited.name = "A2"
        edited.enabled = false
        try store.save(rule: edited)
        rules = try store.rules()
        #expect(rules.count == 2)
        #expect(rules.first { $0.id == a.id }?.name == "A2")
        try store.deleteRule(id: b.id)
        #expect(try store.rules().map(\.name) == ["A2"])
    }
}

@Suite("Cleanup")
struct CleanupTests {
    let scratch = Scratch()
    let now = Date()

    @Test func historyLimitKeepsNewestAndProtectsOrganisedItems() throws {
        let store = try scratch.store()
        var ids: [Int64] = []
        for i in 0..<10 { ids.append(try store.add("item \(i)", date: now.addingTimeInterval(Double(i - 100))).id) }
        // The three oldest are protected in three different ways.
        try store.setPinned(true, ids: [ids[0]])
        try store.setFavorite(true, ids: [ids[1]])
        let c = try store.createCollection("Keep")
        try store.add(items: [ids[2]], toCollection: c.id)

        let removed = try store.cleanup(maxItems: 3, retentionDays: 0, now: now)
        #expect(removed == 4)
        let left = Set(try store.recent(limit: 100).map(\.id))
        #expect(left == Set([ids[0], ids[1], ids[2], ids[7], ids[8], ids[9]]))
        #expect(try store.ftsCount() == 6)
        // Running again is a no-op.
        #expect(try store.cleanup(maxItems: 3, retentionDays: 0, now: now) == 0)
    }

    @Test func unlimitedHistoryRemovesNothing() throws {
        let store = try scratch.store()
        for i in 0..<5 { try store.add("item \(i)", date: now.addingTimeInterval(-Double(i) * 86_400 * 100)) }
        #expect(try store.cleanup(maxItems: 0, retentionDays: 0, now: now) == 0)
        #expect(store.count() == 5)
    }

    @Test func retention() throws {
        let store = try scratch.store()
        let fresh = try store.add("fresh", date: now.addingTimeInterval(-86_400 * 2))
        let stale = try store.add("stale", date: now.addingTimeInterval(-86_400 * 10))
        let stalePinned = try store.add("stale pinned", date: now.addingTimeInterval(-86_400 * 10))
        let staleFavorite = try store.add("stale favorite", date: now.addingTimeInterval(-86_400 * 400))
        try store.setPinned(true, ids: [stalePinned.id])
        try store.setFavorite(true, ids: [staleFavorite.id])
        #expect(try store.cleanup(maxItems: 0, retentionDays: 7, now: now) == 1)
        #expect(try store.item(id: stale.id) == nil)
        #expect(try store.item(id: fresh.id) != nil)
        #expect(try store.item(id: stalePinned.id) != nil)
        #expect(try store.item(id: staleFavorite.id) != nil)
    }

    @Test func expiry() throws {
        let store = try scratch.store()
        let due = try store.add("due", sensitive: true, expires: now.addingTimeInterval(-1))
        let later = try store.add("later", sensitive: true, expires: now.addingTimeInterval(600))
        let never = try store.add("never")
        #expect(store.nextExpiry() != nil)
        #expect(abs(store.nextExpiry()!.timeIntervalSince(now.addingTimeInterval(-1))) < 0.01)
        #expect(try store.cleanup(maxItems: 0, retentionDays: 0, now: now) == 1)
        #expect(try store.item(id: due.id) == nil)
        #expect(try store.item(id: later.id) != nil)
        #expect(try store.item(id: never.id) != nil)
        #expect(try store.cleanup(maxItems: 0, retentionDays: 0, now: now.addingTimeInterval(601)) == 1)
        #expect(store.nextExpiry() == nil)
    }

    @Test func clearAllRespectsProtectionUnlessTold() throws {
        let store = try scratch.store()
        let pinned = try store.add("pinned"), plain = try store.add("plain")
        let image = try store.addImage(TestImages.png())
        try store.setPinned(true, ids: [pinned.id])
        #expect(try store.clearAll(includeProtected: false) == 2)
        #expect(try store.item(id: pinned.id) != nil)
        #expect(try store.item(id: plain.id) == nil)
        #expect(try store.item(id: image.id) == nil)
        #expect(store.blobs.allHashes().isEmpty)
        #expect(try store.clearAll(includeProtected: true) == 1)
        #expect(store.count() == 0)
        #expect(try store.ftsCount() == 0)
    }
}

@Suite("Image storage and blobs")
struct BlobTests {
    let scratch = Scratch()

    @Test func identicalImagesShareOneBlob() throws {
        let store = try scratch.store()
        let png = TestImages.png(width: 20, height: 20)
        let a = try store.addImage(png)
        let b = try store.addImage(png, handling: .allowDuplicates)
        #expect(a.id != b.id)
        #expect(a.storagePath == b.storagePath)
        #expect(a.storagePath == Hashing.sha256Hex(png))
        #expect(store.blobs.usage().count == 1)
        #expect(store.primaryData(for: a) == png)
        #expect(a.byteSize == png.count)

        try store.delete(ids: [a.id])
        #expect(store.blobs.exists(a.storagePath!), "blob is still referenced by the other item")
        #expect(store.primaryData(for: b) == png)
        try store.delete(ids: [b.id], secure: true)
        #expect(!store.blobs.exists(a.storagePath!))
        #expect(store.blobs.usage().count == 0)
    }

    @Test func defaultDuplicateHandlingStoresImageOnce() throws {
        let store = try scratch.store()
        let png = TestImages.png()
        let a = try store.addImage(png), b = try store.addImage(png)
        #expect(a.id == b.id)
        #expect(store.count() == 1)
        #expect(store.blobs.usage().count == 1)
    }

    @Test func representationsRoundTrip() throws {
        let store = try scratch.store()
        let rtf = Fixtures.data("sample.rtf"), html = Fixtures.data("sample.html")
        let item = try store.insert(ItemDraft(contentType: .richText, text: "Hello", contentHash: "h1",
                                              representations: [.init(type: PasteboardTypes.rtf, data: rtf), .init(type: PasteboardTypes.html, data: html)])).item
        #expect(try store.representations(itemID: item.id) == [.init(type: PasteboardTypes.rtf, data: rtf), .init(type: PasteboardTypes.html, data: html)])
        #expect(item.storagePath == nil)
        #expect(item.byteSize == 5 + rtf.count + html.count)
    }

    @Test func blobStoreBasics() throws {
        let blobs = try BlobStore(root: scratch.dir.appendingPathComponent("b"))
        let data = Data("payload".utf8)
        let hash = try blobs.write(data)
        #expect(hash == Hashing.sha256Hex(data))
        #expect(try blobs.write(data) == hash)
        #expect(blobs.read(hash) == data)
        #expect(blobs.allHashes() == [hash])
        #expect(blobs.usage().bytes == Int64(data.count))
        #expect(blobs.read(String(repeating: "0", count: 64)) == nil)
        blobs.delete(hash, secure: true)
        #expect(!blobs.exists(hash))
    }

    @Test func orphanSweep() throws {
        let store = try scratch.store()
        let item = try store.addImage(TestImages.png())
        let orphan = try store.blobs.write(Data("orphan".utf8))
        #expect(try store.sweepOrphanBlobs() == 1)
        #expect(!store.blobs.exists(orphan))
        #expect(store.blobs.exists(item.storagePath!))
    }

    @Test func storageUsage() throws {
        let store = try scratch.store()
        try store.add("text")
        let png = TestImages.png()
        try store.addImage(png)
        let usage = store.storageUsage()
        #expect(usage.itemCount == 2)
        #expect(usage.blobCount == 1)
        #expect(usage.blobBytes == Int64(png.count))
        #expect(usage.databaseBytes > 0)
        #expect(store.countsByType() == [.text: 1, .image: 1])
    }
}

@Suite("Image tools")
struct ImageToolsTests {
    @Test func dimensionsAndFormat() {
        let png = TestImages.png(width: 40, height: 20)
        #expect(ImageTools.dimensions(of: png)?.width == 40)
        #expect(ImageTools.dimensions(of: png)?.height == 20)
        #expect(ImageTools.format(of: png) == .png)
        #expect(ImageTools.format(of: TestImages.jpeg()) == .jpeg)
        #expect(ImageTools.format(of: TestImages.tiff()) == nil)
        #expect(ImageTools.isImage(png))
        #expect(!ImageTools.isImage(Data("nope".utf8)))
        #expect(ImageTools.dimensions(of: Data("nope".utf8)) == nil)
    }

    @Test func convertResizeCompress() throws {
        let png = TestImages.png(width: 200, height: 100)
        let jpeg = try #require(ImageTools.convert(png, to: .jpeg))
        #expect(ImageTools.format(of: jpeg) == .jpeg)
        #expect(ImageTools.dimensions(of: jpeg)?.width == 200)
        let back = try #require(ImageTools.convert(jpeg, to: .png))
        #expect(ImageTools.format(of: back) == .png)

        let small = try #require(ImageTools.resize(png, maxDimension: 50))
        #expect(ImageTools.format(of: small) == .png)
        #expect(ImageTools.dimensions(of: small)?.width == 50)
        #expect(ImageTools.dimensions(of: small)?.height == 25)
        #expect(ImageTools.resize(png, maxDimension: 0) == nil)

        let compressed = try #require(ImageTools.compress(png, quality: 0.3))
        #expect(ImageTools.format(of: compressed) == .jpeg)
        #expect(ImageTools.convert(Data("nope".utf8), to: .png) == nil)
    }

    @Test func thumbnailBase64AndPDF() throws {
        let png = TestImages.png(width: 300, height: 150)
        let thumb = try #require(ImageTools.thumbnail(from: png, maxPixel: 64))
        #expect(max(thumb.width, thumb.height) == 64)
        #expect(Data(base64Encoded: ImageTools.base64(png)) == png)
        #expect(ImageTools.dataURI(png).hasPrefix("data:image/png;base64,"))
        #expect(ImageTools.dataURI(TestImages.jpeg()).hasPrefix("data:image/jpeg;base64,"))
        #expect(ImageTools.pdfPageCount(TestImages.pdf(pages: 3)) == 3)
        #expect(ImageTools.pdfPageCount(Data("nope".utf8)) == nil)
    }
}

@Suite("Search indexing")
struct IndexingTests {
    let scratch = Scratch()

    @Test func insertAndDeleteKeepIndexInSync() throws {
        let store = try scratch.store()
        let engine = SearchEngine(store: store, fuzzyEnabled: false)
        let a = try store.add("incremental indexing works")
        let b = try store.add("another entry entirely")
        #expect(try store.ftsCount() == 2)
        #expect(try engine.search(SearchQuery(parsing: "indexing")).map(\.id) == [a.id])
        _ = try store.add("incremental indexing works")   // duplicate does not add an index row
        #expect(try store.ftsCount() == 2)
        try store.delete(ids: [a.id])
        #expect(try store.ftsCount() == 1)
        #expect(try engine.search(SearchQuery(parsing: "indexing")).isEmpty)
        #expect(try engine.search(SearchQuery(parsing: "entirely")).map(\.id) == [b.id])
    }

    @Test func rebuild() throws {
        let store = try scratch.store()
        let engine = SearchEngine(store: store, fuzzyEnabled: false)
        let a = try store.add("rebuild me please", app: "Terminal")
        try store.db.execute("DELETE FROM items_fts")
        #expect(try engine.search(SearchQuery(parsing: "rebuild")).isEmpty)
        try store.rebuildSearchIndex()
        #expect(try engine.search(SearchQuery(parsing: "rebuild")).map(\.id) == [a.id])
        #expect(try engine.search(SearchQuery(parsing: "terminal")).map(\.id) == [a.id])
        try store.optimize()
        #expect(try engine.search(SearchQuery(parsing: "rebuild")).map(\.id) == [a.id])
    }

    @Test func onlyAPrefixOfHugeTextIsIndexed() throws {
        let store = try scratch.store()
        let engine = SearchEngine(store: store, fuzzyEnabled: false)
        let text = "needleatstart " + String(repeating: "x ", count: ItemStore.maxIndexedCharacters / 2 + 100) + " needleatend"
        let item = try store.add(text)
        #expect(try engine.search(SearchQuery(parsing: "needleatstart")).map(\.id) == [item.id])
        #expect(try engine.search(SearchQuery(parsing: "needleatend")).isEmpty)
        #expect(try store.fullText(id: item.id).hasSuffix("needleatend"))
    }

    @Test func searchPerformanceOnLargeHistory() throws {
        let store = try scratch.store()
        let words = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india", "juliet"]
        let base = Date().addingTimeInterval(-100_000)
        try store.db.transaction {
            for i in 0..<20_000 {
                let text = "\(words[i % 10]) \(words[(i / 10) % 10]) entry number \(i) https://example.com/\(i)"
                try store.db.execute("""
                    INSERT INTO clipboard_items (content_type, text_content, content_hash, source_application, created_at, updated_at, last_used_at)
                    VALUES ('text', ?, ?, 'Terminal', ?, ?, ?)
                    """, [text, "h\(i)", base.addingTimeInterval(Double(i)), base, base.addingTimeInterval(Double(i))])
            }
            // A single needle in the haystack.
            try store.db.execute("""
                INSERT INTO clipboard_items (content_type, text_content, content_hash, created_at, updated_at, last_used_at)
                VALUES ('text', 'the unique zyzzyva needle', 'needle', ?, ?, ?)
                """, [base, base, base])
        }
        try store.rebuildSearchIndex()
        #expect(store.count() == 20_001)
        let engine = SearchEngine(store: store, fuzzyEnabled: true)

        let clock = ContinuousClock()
        var hits: [ClipItem] = []
        let needleTime = try clock.measure { hits = try engine.search(SearchQuery(parsing: "zyzzyva")) }
        #expect(hits.count == 1)
        #expect(needleTime < .milliseconds(500), "needle search took \(needleTime)")

        let commonTime = try clock.measure { hits = try engine.search(SearchQuery(parsing: "charlie number 1234"), limit: 100) }
        #expect(!hits.isEmpty)
        #expect(commonTime < .milliseconds(800), "common search took \(commonTime)")

        let recentTime = try clock.measure { hits = try engine.search(SearchQuery(), limit: 150) }
        #expect(hits.count == 150)
        #expect(recentTime < .milliseconds(300), "listing took \(recentTime)")

        let filteredTime = try clock.measure { hits = try engine.search(SearchQuery(parsing: "app:Terminal type:text ab"), limit: 50) }
        #expect(filteredTime < .milliseconds(800), "filtered short-term search took \(filteredTime)")
    }
}

@Suite("Persistence on disk")
struct PersistenceTests {
    let scratch = Scratch()

    @Test func dataSurvivesReopen() throws {
        let png = TestImages.png()
        var textID: Int64 = 0, imageID: Int64 = 0
        do {
            let store = try scratch.diskStore()
            textID = try store.add("persisted across restarts", app: "Notes").id
            imageID = try store.addImage(png).id
            try store.addTag("keep", to: [textID])
            let c = try store.createCollection("Saved")
            try store.add(items: [textID], toCollection: c.id)
            try store.setFavorite(true, ids: [textID])
            try store.save(rule: AutomationRule(name: "R", conditions: [RuleCondition(.containsText, "x")], actions: [RuleAction(.pin)]))
            try store.setSetting("marker", "1")
            store.db.close()
        }
        let reopened = try scratch.diskStore()
        #expect(reopened.count() == 2)
        let text = try #require(try reopened.item(id: textID))
        #expect(text.text == "persisted across restarts")
        #expect(text.isFavorite)
        #expect(text.sourceApplication == "Notes")
        #expect(try reopened.tagNames(for: textID) == ["keep"])
        #expect(try reopened.collectionNames(for: textID) == ["Saved"])
        #expect(try reopened.rules().map(\.name) == ["R"])
        #expect(reopened.setting("marker") == "1")
        let image = try #require(try reopened.item(id: imageID))
        #expect(reopened.primaryData(for: image) == png)
        #expect(try SearchEngine(store: reopened).search(SearchQuery(parsing: "restarts")).map(\.id) == [textID])
        #expect(reopened.db.integrityProblems() == nil)
        #expect(reopened.db.userVersion == Schema.latestVersion)
    }

    @Test func transactionsRollBack() throws {
        let store = try scratch.store()
        try store.add("kept")
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            try store.db.transaction {
                try store.add("rolled back")
                try store.db.transaction { try store.add("nested rolled back") }
                throw Boom()
            }
        }
        #expect(store.count() == 1)
        #expect(try store.ftsCount() == 1)
        // An inner failure that is caught leaves the outer transaction usable.
        try store.db.transaction {
            try store.add("outer")
            try? store.db.transaction {
                try store.add("inner")
                throw Boom()
            }
        }
        #expect(try store.recent(limit: 10).map(\.text).sorted() == ["kept", "outer"])
    }

    @Test func foreignKeysAndConstraintsAreEnforced() throws {
        let store = try scratch.store()
        #expect(throws: DatabaseError.self) {
            try store.db.execute("INSERT INTO clipboard_item_tags (clipboard_item_id, tag_id) VALUES (999, 999)")
        }
        #expect(throws: DatabaseError.self) {
            try store.db.execute("INSERT INTO clipboard_items (content_type, content_hash, created_at, updated_at, last_used_at, is_pinned) VALUES ('text', 'h', 0, 0, 0, 5)")
        }
        #expect(throws: DatabaseError.self) { try store.db.execute("SELECT * FROM no_such_table") }
    }

    @Test func databaseValueRoundTrip() throws {
        let db = try Database(path: Database.inMemoryPath)
        try db.executeScript("CREATE TABLE t (i INTEGER, d REAL, s TEXT, b BLOB, n TEXT, flag INTEGER, at REAL)")
        let date = Date(timeIntervalSince1970: 1_700_000_000.5)
        try db.execute("INSERT INTO t VALUES (?, ?, ?, ?, ?, ?, ?)", [Int64(42), 1.5, "héllo ✓", Data([0, 1, 255]), nil, true, date])
        let row = try #require(try db.query("SELECT * FROM t").first)
        #expect(row.int("i") == 42)
        #expect(row.double("d") == 1.5)
        #expect(row.string("s") == "héllo ✓")
        #expect(row.data("b") == Data([0, 1, 255]))
        #expect(row.string("n") == nil)
        #expect(row.bool("flag"))
        #expect(row.date("at") == date)
        #expect(db.lastInsertRowID == 1)
        #expect(throws: DatabaseError.self) { try db.execute("INSERT INTO t (i) VALUES (?)", [NSObject()]) }
    }
}

@Suite("Schema migrations")
struct MigrationTests {
    @Test func stepwiseMigrationIndexesExistingData() throws {
        let db = try Database(path: Database.inMemoryPath)
        #expect(db.userVersion == 0)
        try Schema.migrate(db, upTo: 1)
        #expect(db.userVersion == 1)
        #expect(try db.scalarInt("SELECT COUNT(*) FROM sqlite_master WHERE name = 'items_fts'") == 0)
        try db.execute("""
            INSERT INTO clipboard_items (content_type, text_content, content_hash, source_application, created_at, updated_at, last_used_at)
            VALUES ('text', 'written before the index existed', 'h1', 'Terminal', 1, 1, 1)
            """)
        try Schema.migrate(db)
        #expect(db.userVersion == Schema.latestVersion)
        #expect(Schema.latestVersion >= 2)
        let hits = try db.query("SELECT rowid FROM items_fts WHERE items_fts MATCH ?", ["\"before the index\""])
        #expect(hits.count == 1)
        #expect(try db.scalarInt("SELECT COUNT(*) FROM items_fts WHERE items_fts MATCH ?", ["\"terminal\""]) == 1)
        #expect(db.integrityProblems() == nil)
    }

    @Test func migrationIsIdempotent() throws {
        let db = try Database(path: Database.inMemoryPath)
        try Schema.migrate(db)
        try Schema.migrate(db)
        #expect(db.userVersion == Schema.latestVersion)
    }

    @Test func expectedTablesAndIndexesExist() throws {
        let db = try Database(path: Database.inMemoryPath)
        try Schema.migrate(db)
        let names = Set(try db.query("SELECT name FROM sqlite_master").compactMap { $0.string("name") })
        for table in ["clipboard_items", "item_representations", "collections", "tags", "clipboard_item_tags",
                      "clipboard_item_collections", "automation_rules", "settings", "items_fts", "search_history",
                      "idx_items_hash", "idx_items_order", "idx_reps_blob"] {
            #expect(names.contains(table), "missing \(table)")
        }
        #expect(try db.scalarInt("PRAGMA foreign_keys") == 1)
    }

    @Test func newerSchemaIsRefused() throws {
        let db = try Database(path: Database.inMemoryPath)
        db.userVersion = Schema.latestVersion + 5
        #expect(throws: DatabaseError.self) { try Schema.migrate(db) }
    }

    @Test func failedMigrationLeavesVersionUntouched() throws {
        let db = try Database(path: Database.inMemoryPath)
        // A conflicting table makes migration 1 fail part-way.
        try db.executeScript("CREATE TABLE tags (x)")
        #expect(throws: DatabaseError.self) { try Schema.migrate(db) }
        #expect(db.userVersion == 0)
        #expect(try db.scalarInt("SELECT COUNT(*) FROM sqlite_master WHERE name = 'clipboard_items'") == 0)
    }
}
