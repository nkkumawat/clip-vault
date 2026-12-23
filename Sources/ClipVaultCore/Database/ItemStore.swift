import Foundation
import Combine

public enum StoreError: Error, LocalizedError, Equatable {
    case duplicateName(String)
    case invalidName
    case notFound

    public var errorDescription: String? {
        switch self {
        case .duplicateName(let name): return "“\(name)” already exists."
        case .invalidName: return "The name cannot be empty."
        case .notFound: return "The item no longer exists."
        }
    }
}

/// Persistence for clipboard history, organisation and rules.
/// Thread-safe: every call is serialised by the underlying `Database`.
public final class ItemStore: @unchecked Sendable {
    /// List queries return at most this many characters of text per item.
    public static let previewCharacters = 4000
    /// Only this much of a very long entry is added to the search index.
    public static let maxIndexedCharacters = 200_000

    public let db: Database
    public let blobs: BlobStore
    /// Fires (on the calling thread) after any change to stored data.
    public let didChange = PassthroughSubject<Void, Never>()

    private let cipherLock = NSLock()
    private var _cipher: Cipher?

    /// When set, text and blobs are sealed at rest and the FTS index is left empty.
    public var cipher: Cipher? {
        get { cipherLock.lock(); defer { cipherLock.unlock() }; return _cipher }
        set {
            cipherLock.lock(); _cipher = newValue; cipherLock.unlock()
            blobs.cipher = newValue
        }
    }

    public init(db: Database, blobs: BlobStore, cipher: Cipher? = nil) throws {
        self.db = db
        self.blobs = blobs
        try Schema.migrate(db)
        try db.executeScript("CREATE TEMP TABLE IF NOT EXISTS cv_ids (id INTEGER PRIMARY KEY)")
        self.cipher = cipher
    }

    /// An isolated store for tests and previews.
    public static func temporary(cipher: Cipher? = nil) throws -> ItemStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipvault-\(UUID().uuidString)")
        return try ItemStore(db: Database(path: Database.inMemoryPath), blobs: BlobStore(root: dir), cipher: cipher)
    }

    // MARK: Row mapping

    static let columns = """
        i.id, i.content_type,
        CASE WHEN i.is_encrypted = 1 THEN i.text_content ELSE substr(i.text_content, 1, \(previewCharacters)) END AS text_content,
        CASE WHEN i.is_encrypted = 1 THEN -1 ELSE length(i.text_content) END AS text_length,
        i.content_hash, i.source_application, i.source_bundle_identifier, i.created_at, i.updated_at,
        i.last_used_at, i.copy_count, i.is_favorite, i.is_pinned, i.is_sensitive, i.expires_at,
        i.storage_path, i.byte_size, i.language, i.metadata_json
        """

    static let unreadableText = "[Encrypted — key unavailable]"

    func decode(_ stored: String) -> String {
        guard Cipher.isSealed(text: stored) else { return stored }
        guard let cipher, let plain = try? cipher.open(text: stored) else { return ItemStore.unreadableText }
        return plain
    }

    func makeItem(_ row: Row) -> ClipItem {
        var text = decode(row.string("text_content") ?? "")
        var length = Int(row.int("text_length"))
        if length < 0 {
            length = text.count
            if length > ItemStore.previewCharacters { text = String(text.prefix(ItemStore.previewCharacters)) }
        }
        return ClipItem(
            id: row.int("id"),
            contentType: ContentType(rawValue: row.string("content_type") ?? "") ?? .other,
            text: text,
            textLength: length,
            contentHash: row.string("content_hash") ?? "",
            sourceApplication: row.string("source_application"),
            sourceBundleIdentifier: row.string("source_bundle_identifier"),
            createdAt: row.date("created_at") ?? Date(),
            updatedAt: row.date("updated_at") ?? Date(),
            lastUsedAt: row.date("last_used_at") ?? Date(),
            copyCount: Int(row.int("copy_count")),
            isFavorite: row.bool("is_favorite"),
            isPinned: row.bool("is_pinned"),
            isSensitive: row.bool("is_sensitive"),
            expiresAt: row.date("expires_at"),
            storagePath: row.string("storage_path"),
            byteSize: Int(row.int("byte_size")),
            language: row.string("language"),
            metadata: ItemMetadata.parse(row.string("metadata_json"))
        )
    }

    private func notify() { didChange.send() }

    /// Loads `ids` into a temp table so statements can use a fixed `IN (SELECT …)`.
    private func withIDs<T>(_ ids: [Int64], _ body: () throws -> T) throws -> T {
        try db.transaction {
            try db.execute("DELETE FROM temp.cv_ids")
            for id in Set(ids) { try db.execute("INSERT INTO temp.cv_ids (id) VALUES (?)", [id]) }
            return try body()
        }
    }

    private static let idSet = "(SELECT id FROM temp.cv_ids)"

    // MARK: Insert

    public struct InsertResult: Sendable {
        public let item: ClipItem
        public let isNew: Bool
    }

    /// Stores a draft, or refreshes the existing entry with the same content hash.
    @discardableResult
    public func insert(_ draft: ItemDraft, duplicateHandling: DuplicateHandling = .moveToTop) throws -> InsertResult {
        let result: InsertResult = try db.transaction {
            let now = Date()
            if duplicateHandling != .allowDuplicates,
               let existing = try db.query("SELECT id FROM clipboard_items WHERE content_hash = ? ORDER BY id DESC LIMIT 1",
                                           [draft.contentHash]).first {
                let id = existing.int("id")
                if duplicateHandling == .moveToTop {
                    try db.execute("UPDATE clipboard_items SET last_used_at = ?, updated_at = ?, copy_count = copy_count + 1 WHERE id = ?",
                                   [now, now, id])
                } else {
                    try db.execute("UPDATE clipboard_items SET updated_at = ?, copy_count = copy_count + 1 WHERE id = ?", [now, id])
                }
                guard let item = try item(id: id) else { throw StoreError.notFound }
                return InsertResult(item: item, isNew: false)
            }

            let cipher = self.cipher
            var stored: [(type: String, hash: String, size: Int)] = []
            for rep in draft.representations {
                stored.append((rep.type, try blobs.write(rep.data), rep.data.count))
            }
            let primaryHash = draft.primaryType.flatMap { type in stored.first { $0.type == type }?.hash }
            let storedText = try cipher.map { try $0.seal(text: draft.text) } ?? draft.text
            let byteSize = draft.text.utf8.count + stored.reduce(0) { $0 + $1.size }

            try db.execute("""
                INSERT INTO clipboard_items (content_type, text_content, content_hash, source_application,
                    source_bundle_identifier, created_at, updated_at, last_used_at, is_favorite, is_pinned,
                    is_sensitive, is_encrypted, expires_at, storage_path, byte_size, language, metadata_json)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [draft.contentType.rawValue, storedText, draft.contentHash, draft.sourceApplication,
                      draft.sourceBundleIdentifier, draft.createdAt, now, draft.createdAt, draft.isFavorite,
                      draft.isPinned, draft.isSensitive, cipher != nil, draft.expiresAt, primaryHash, byteSize,
                      draft.language, draft.metadata.json])
            let id = db.lastInsertRowID
            for rep in stored {
                try db.execute("""
                    INSERT OR IGNORE INTO item_representations (clipboard_item_id, pasteboard_type, blob_hash, byte_size)
                    VALUES (?, ?, ?, ?)
                    """, [id, rep.type, rep.hash, rep.size])
            }
            if cipher == nil { try indexItem(id: id, text: draft.text, app: draft.sourceApplication) }
            guard let item = try item(id: id) else { throw StoreError.notFound }
            return InsertResult(item: item, isNew: true)
        }
        notify()
        return result
    }

    private func indexItem(id: Int64, text: String, app: String?) throws {
        try db.execute("INSERT INTO items_fts (rowid, text, app) VALUES (?, ?, ?)",
                       [id, String(text.prefix(ItemStore.maxIndexedCharacters)), app ?? ""])
    }

    // MARK: Read

    public func item(id: Int64) throws -> ClipItem? {
        try db.query("SELECT \(ItemStore.columns) FROM clipboard_items i WHERE i.id = ?", [id]).first.map(makeItem)
    }

    public func item(hash: String) throws -> ClipItem? {
        try db.query("SELECT \(ItemStore.columns) FROM clipboard_items i WHERE i.content_hash = ? ORDER BY i.id DESC LIMIT 1",
                     [hash]).first.map(makeItem)
    }

    public func recent(limit: Int, offset: Int = 0) throws -> [ClipItem] {
        try db.query("SELECT \(ItemStore.columns) FROM clipboard_items i ORDER BY i.last_used_at DESC, i.id DESC LIMIT ? OFFSET ?",
                     [limit, offset]).map(makeItem)
    }

    public func items(ids: [Int64]) throws -> [ClipItem] {
        let found = try withIDs(ids) {
            try db.query("SELECT \(ItemStore.columns) FROM clipboard_items i WHERE i.id IN \(ItemStore.idSet)").map(makeItem)
        }
        let byID = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
    }

    public func count() -> Int { Int((try? db.scalarInt("SELECT COUNT(*) FROM clipboard_items")) ?? 0) }

    /// The complete text of an item (list queries only carry a prefix).
    public func fullText(id: Int64) throws -> String {
        guard let raw = try db.scalarString("SELECT text_content FROM clipboard_items WHERE id = ?", [id]) else {
            throw StoreError.notFound
        }
        return decode(raw)
    }

    public func representations(itemID: Int64) throws -> [PasteboardRepresentation] {
        try db.query("SELECT pasteboard_type, blob_hash FROM item_representations WHERE clipboard_item_id = ? ORDER BY id", [itemID])
            .compactMap { row in
                guard let type = row.string("pasteboard_type"), let hash = row.string("blob_hash"),
                      let data = blobs.read(hash) else { return nil }
                return PasteboardRepresentation(type: type, data: data)
            }
    }

    public func primaryData(for item: ClipItem) -> Data? { item.storagePath.flatMap { blobs.read($0) } }

    // MARK: Flags

    public func setFavorite(_ value: Bool, ids: [Int64]) throws {
        try withIDs(ids) {
            // A favorite is kept indefinitely, so any pending expiry is cancelled.
            try db.execute("""
                UPDATE clipboard_items SET is_favorite = ?, updated_at = ?,
                    expires_at = CASE WHEN ? THEN NULL ELSE expires_at END
                WHERE id IN \(ItemStore.idSet)
                """, [value, Date(), value])
        }
        notify()
    }

    public func setPinned(_ value: Bool, ids: [Int64]) throws {
        try withIDs(ids) {
            try db.execute("""
                UPDATE clipboard_items SET is_pinned = ?, updated_at = ?,
                    expires_at = CASE WHEN ? THEN NULL ELSE expires_at END
                WHERE id IN \(ItemStore.idSet)
                """, [value, Date(), value])
        }
        notify()
    }

    /// Marks an item as just used, moving it to the top of the history.
    public func touch(id: Int64) throws {
        try db.execute("UPDATE clipboard_items SET last_used_at = ? WHERE id = ?", [Date(), id])
        notify()
    }

    // MARK: Delete

    public func delete(ids: [Int64], secure: Bool = false) throws {
        guard !ids.isEmpty else { return }
        var hashes: [String] = []
        try withIDs(ids) {
            hashes = try db.query("SELECT DISTINCT blob_hash FROM item_representations WHERE clipboard_item_id IN \(ItemStore.idSet)")
                .compactMap { $0.string("blob_hash") }
            try db.execute("DELETE FROM items_fts WHERE rowid IN \(ItemStore.idSet)")
            try db.execute("DELETE FROM clipboard_items WHERE id IN \(ItemStore.idSet)")
        }
        try collectGarbage(hashes, secure: secure)
        notify()
    }

    /// Deletes blobs that no remaining item references.
    private func collectGarbage(_ hashes: [String], secure: Bool) throws {
        for hash in hashes {
            let used = try db.scalarInt("SELECT EXISTS(SELECT 1 FROM item_representations WHERE blob_hash = ?)", [hash])
            if used == 0 { blobs.delete(hash, secure: secure) }
        }
    }

    /// Removes history. Pinned, favorite and collected items survive unless `includeProtected`.
    @discardableResult
    public func clearAll(includeProtected: Bool, secure: Bool = false) throws -> Int {
        let sql = includeProtected
            ? "SELECT id FROM clipboard_items"
            : "SELECT id FROM clipboard_items i WHERE \(ItemStore.unprotected)"
        let ids = try db.query(sql).map { $0.int("id") }
        try delete(ids: ids, secure: secure)
        if includeProtected { try sweepOrphanBlobs() }
        return ids.count
    }

    static let unprotected = """
        i.is_pinned = 0 AND i.is_favorite = 0
        AND NOT EXISTS (SELECT 1 FROM clipboard_item_collections c WHERE c.clipboard_item_id = i.id)
        """

    // MARK: Cleanup

    /// Applies expiry, retention and the history limit. Returns how many items were removed.
    /// Pinned, favorite and collected items are never removed by retention or limits.
    @discardableResult
    public func cleanup(maxItems: Int, retentionDays: Int, now: Date = Date()) throws -> Int {
        var ids = try db.query("SELECT id FROM clipboard_items WHERE expires_at IS NOT NULL AND expires_at <= ?", [now])
            .map { $0.int("id") }
        if retentionDays > 0 {
            let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
            ids += try db.query("SELECT i.id FROM clipboard_items i WHERE i.last_used_at < ? AND \(ItemStore.unprotected)", [cutoff])
                .map { $0.int("id") }
        }
        if maxItems > 0 {
            ids += try db.query("""
                SELECT i.id FROM clipboard_items i WHERE \(ItemStore.unprotected)
                ORDER BY i.last_used_at DESC, i.id DESC LIMIT -1 OFFSET ?
                """, [maxItems]).map { $0.int("id") }
        }
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return 0 }
        try delete(ids: unique, secure: false)
        return unique.count
    }

    /// The soonest moment an item is due to expire, used to schedule cleanup.
    public func nextExpiry() -> Date? {
        (try? db.query("SELECT MIN(expires_at) AS e FROM clipboard_items WHERE expires_at IS NOT NULL").first?.date("e")) ?? nil
    }

    /// Removes blob files that no database row references. Returns the number removed.
    @discardableResult
    public func sweepOrphanBlobs() throws -> Int {
        let referenced = Set(try db.query("SELECT DISTINCT blob_hash FROM item_representations").compactMap { $0.string("blob_hash") })
        var removed = 0
        for hash in blobs.allHashes() where !referenced.contains(hash) {
            blobs.delete(hash)
            removed += 1
        }
        return removed
    }

    // MARK: Tags

    static func normalize(name: String) -> String {
        var s = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("#") { s.removeFirst() }
        return s
    }

    public func tags() throws -> [ClipTag] {
        try db.query("""
            SELECT t.id, t.name, t.created_at,
                (SELECT COUNT(*) FROM clipboard_item_tags it WHERE it.tag_id = t.id) AS n
            FROM tags t ORDER BY t.name COLLATE NOCASE
            """).map { ClipTag(id: $0.int("id"), name: $0.string("name") ?? "", createdAt: $0.date("created_at") ?? Date(), itemCount: Int($0.int("n"))) }
    }

    /// Returns the tag with this name, creating it if needed.
    @discardableResult
    public func createTag(_ rawName: String) throws -> ClipTag {
        let name = ItemStore.normalize(name: rawName)
        guard !name.isEmpty else { throw StoreError.invalidName }
        try db.execute("INSERT OR IGNORE INTO tags (name, created_at) VALUES (?, ?)", [name, Date()])
        guard let tag = try tags().first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw StoreError.notFound
        }
        notify()
        return tag
    }

    public func renameTag(id: Int64, to rawName: String) throws {
        let name = ItemStore.normalize(name: rawName)
        guard !name.isEmpty else { throw StoreError.invalidName }
        if try db.scalarInt("SELECT COUNT(*) FROM tags WHERE name = ? AND id != ?", [name, id]) > 0 {
            throw StoreError.duplicateName(name)
        }
        try db.execute("UPDATE tags SET name = ? WHERE id = ?", [name, id])
        notify()
    }

    public func deleteTag(id: Int64) throws {
        try db.execute("DELETE FROM tags WHERE id = ?", [id])
        notify()
    }

    public func tagNames(for itemID: Int64) throws -> [String] {
        try db.query("""
            SELECT t.name FROM tags t JOIN clipboard_item_tags it ON it.tag_id = t.id
            WHERE it.clipboard_item_id = ? ORDER BY t.name COLLATE NOCASE
            """, [itemID]).compactMap { $0.string("name") }
    }

    public func addTag(_ name: String, to ids: [Int64]) throws {
        try db.transaction {
            let tag = try createTag(name)
            for id in ids {
                try db.execute("INSERT OR IGNORE INTO clipboard_item_tags (clipboard_item_id, tag_id) VALUES (?, ?)", [id, tag.id])
            }
        }
        notify()
    }

    public func removeTag(_ name: String, from ids: [Int64]) throws {
        try db.transaction {
            for id in ids {
                try db.execute("""
                    DELETE FROM clipboard_item_tags WHERE clipboard_item_id = ?
                        AND tag_id IN (SELECT id FROM tags WHERE name = ?)
                    """, [id, ItemStore.normalize(name: name)])
            }
        }
        notify()
    }

    /// Existing tag names starting with (or containing) `prefix`, for autocompletion.
    public func suggestTags(prefix: String, limit: Int = 8) throws -> [String] {
        let p = ItemStore.normalize(name: prefix)
        let all = try tags().map(\.name)
        guard !p.isEmpty else { return Array(all.prefix(limit)) }
        let starts = all.filter { $0.lowercased().hasPrefix(p.lowercased()) }
        let contains = all.filter { !$0.lowercased().hasPrefix(p.lowercased()) && $0.lowercased().contains(p.lowercased()) }
        return Array((starts + contains).prefix(limit))
    }

    // MARK: Collections

    public func collections() throws -> [ClipCollection] {
        try db.query("""
            SELECT c.id, c.name, c.created_at,
                (SELECT COUNT(*) FROM clipboard_item_collections ic WHERE ic.collection_id = c.id) AS n
            FROM collections c ORDER BY c.name COLLATE NOCASE
            """).map { ClipCollection(id: $0.int("id"), name: $0.string("name") ?? "", createdAt: $0.date("created_at") ?? Date(), itemCount: Int($0.int("n"))) }
    }

    /// Returns the collection with this name, creating it if needed.
    @discardableResult
    public func createCollection(_ rawName: String) throws -> ClipCollection {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoreError.invalidName }
        try db.execute("INSERT OR IGNORE INTO collections (name, created_at) VALUES (?, ?)", [name, Date()])
        guard let collection = try collections().first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw StoreError.notFound
        }
        notify()
        return collection
    }

    public func renameCollection(id: Int64, to rawName: String) throws {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoreError.invalidName }
        if try db.scalarInt("SELECT COUNT(*) FROM collections WHERE name = ? AND id != ?", [name, id]) > 0 {
            throw StoreError.duplicateName(name)
        }
        try db.execute("UPDATE collections SET name = ? WHERE id = ?", [name, id])
        notify()
    }

    /// Deletes the collection. Its items stay in the history.
    public func deleteCollection(id: Int64) throws {
        try db.execute("DELETE FROM collections WHERE id = ?", [id])
        notify()
    }

    public func collectionNames(for itemID: Int64) throws -> [String] {
        try db.query("""
            SELECT c.name FROM collections c JOIN clipboard_item_collections ic ON ic.collection_id = c.id
            WHERE ic.clipboard_item_id = ? ORDER BY c.name COLLATE NOCASE
            """, [itemID]).compactMap { $0.string("name") }
    }

    public func add(items ids: [Int64], toCollection collectionID: Int64) throws {
        try db.transaction {
            for id in ids {
                try db.execute("INSERT OR IGNORE INTO clipboard_item_collections (clipboard_item_id, collection_id) VALUES (?, ?)",
                               [id, collectionID])
            }
        }
        notify()
    }

    public func remove(items ids: [Int64], fromCollection collectionID: Int64) throws {
        try db.transaction {
            for id in ids {
                try db.execute("DELETE FROM clipboard_item_collections WHERE clipboard_item_id = ? AND collection_id = ?",
                               [id, collectionID])
            }
        }
        notify()
    }

    /// Moves items so that `collectionID` is the only collection they belong to.
    public func move(items ids: [Int64], toCollection collectionID: Int64) throws {
        try db.transaction {
            for id in ids {
                try db.execute("DELETE FROM clipboard_item_collections WHERE clipboard_item_id = ?", [id])
                try db.execute("INSERT INTO clipboard_item_collections (clipboard_item_id, collection_id) VALUES (?, ?)",
                               [id, collectionID])
            }
        }
        notify()
    }

    // MARK: Automation rules

    public func rules() throws -> [AutomationRule] {
        try db.query("SELECT * FROM automation_rules ORDER BY priority, id").map { row in
            let envelope = (row.string("conditions_json")?.data(using: .utf8))
                .flatMap { try? JSONDecoder().decode(AutomationRule.ConditionEnvelope.self, from: $0) }
            let actions = (row.string("actions_json")?.data(using: .utf8))
                .flatMap { try? JSONDecoder().decode([RuleAction].self, from: $0) }
            return AutomationRule(id: row.int("id"), name: row.string("name") ?? "",
                                  matchMode: envelope?.match ?? .all, conditions: envelope?.conditions ?? [],
                                  actions: actions ?? [], priority: Int(row.int("priority")), enabled: row.bool("enabled"))
        }
    }

    /// Inserts or updates a rule. New rules go to the end of the order.
    @discardableResult
    public func save(rule: AutomationRule) throws -> AutomationRule {
        var saved = rule
        try db.transaction {
            if rule.id == 0 {
                let next = try db.scalarInt("SELECT COALESCE(MAX(priority), -1) + 1 FROM automation_rules")
                saved.priority = Int(next)
                try db.execute("INSERT INTO automation_rules (name, conditions_json, actions_json, priority, enabled) VALUES (?, ?, ?, ?, ?)",
                               [rule.name, rule.conditionsJSON, rule.actionsJSON, saved.priority, rule.enabled])
                saved.id = db.lastInsertRowID
            } else {
                try db.execute("UPDATE automation_rules SET name = ?, conditions_json = ?, actions_json = ?, priority = ?, enabled = ? WHERE id = ?",
                               [rule.name, rule.conditionsJSON, rule.actionsJSON, rule.priority, rule.enabled, rule.id])
            }
        }
        notify()
        return saved
    }

    public func deleteRule(id: Int64) throws {
        try db.execute("DELETE FROM automation_rules WHERE id = ?", [id])
        notify()
    }

    /// Persists a new evaluation order: the first id runs first.
    public func reorderRules(ids: [Int64]) throws {
        try db.transaction {
            for (index, id) in ids.enumerated() {
                try db.execute("UPDATE automation_rules SET priority = ? WHERE id = ?", [index, id])
            }
        }
        notify()
    }

    // MARK: Search history

    public func recordSearch(_ query: String) throws {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return }
        try db.transaction {
            try db.execute("""
                INSERT INTO search_history (query, used_at) VALUES (?, ?)
                ON CONFLICT(query) DO UPDATE SET used_at = excluded.used_at
                """, [q, Date()])
            try db.execute("DELETE FROM search_history WHERE id NOT IN (SELECT id FROM search_history ORDER BY used_at DESC LIMIT 50)")
        }
    }

    public func recentSearches(limit: Int = 8) throws -> [String] {
        try db.query("SELECT query FROM search_history ORDER BY used_at DESC LIMIT ?", [limit]).compactMap { $0.string("query") }
    }

    public func clearSearchHistory() throws { try db.execute("DELETE FROM search_history") }

    // MARK: Key/value settings stored with the data

    public func setting(_ key: String) -> String? {
        (try? db.scalarString("SELECT value FROM settings WHERE key = ?", [key])) ?? nil
    }

    public func setSetting(_ key: String, _ value: String?) throws {
        if let value {
            try db.execute("INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])
        } else {
            try db.execute("DELETE FROM settings WHERE key = ?", [key])
        }
    }

    // MARK: Statistics and maintenance

    public func storageUsage() -> StorageUsage {
        let pages = (try? db.scalarInt("PRAGMA page_count")) ?? 0
        let pageSize = (try? db.scalarInt("PRAGMA page_size")) ?? 0
        let blobUsage = blobs.usage()
        return StorageUsage(itemCount: count(), databaseBytes: pages * pageSize, blobBytes: blobUsage.bytes, blobCount: blobUsage.count)
    }

    public func countsByType() -> [ContentType: Int] {
        var out: [ContentType: Int] = [:]
        for row in (try? db.query("SELECT content_type, COUNT(*) AS n FROM clipboard_items GROUP BY content_type")) ?? [] {
            if let type = ContentType(rawValue: row.string("content_type") ?? "") { out[type] = Int(row.int("n")) }
        }
        return out
    }

    /// Rebuilds the search index from the stored (unencrypted) text.
    public func rebuildSearchIndex() throws {
        try db.transaction {
            try db.execute("DELETE FROM items_fts")
            try db.execute("""
                INSERT INTO items_fts (rowid, text, app)
                SELECT id, substr(text_content, 1, \(ItemStore.maxIndexedCharacters)), COALESCE(source_application, '')
                FROM clipboard_items WHERE is_encrypted = 0
                """)
        }
    }

    public func optimize() throws {
        try db.execute("INSERT INTO items_fts(items_fts) VALUES('optimize')")
        try sweepOrphanBlobs()
        try db.vacuum()
    }

    /// Re-seals all stored content for `newCipher` (`nil` turns encryption off).
    /// Safe to re-run after an interruption: sealed and plain values are self-describing.
    public func reencryptAll(to newCipher: Cipher?) throws {
        try db.transaction {
            let rows = try db.query("SELECT id, text_content, source_application FROM clipboard_items")
            for row in rows {
                let id = row.int("id")
                let stored = row.string("text_content") ?? ""
                let plain: String
                if Cipher.isSealed(text: stored) {
                    guard let cipher, let opened = try? cipher.open(text: stored) else {
                        throw CryptoError.keyUnavailable("item \(id) could not be decrypted")
                    }
                    plain = opened
                } else {
                    plain = stored
                }
                let next = try newCipher.map { try $0.seal(text: plain) } ?? plain
                try db.execute("UPDATE clipboard_items SET text_content = ?, is_encrypted = ? WHERE id = ?", [next, newCipher != nil, id])
            }
            try db.execute("DELETE FROM items_fts")
        }
        try blobs.reencrypt(to: newCipher)
        cipher = newCipher
        if newCipher == nil { try rebuildSearchIndex() }
        try? db.vacuum()
        notify()
    }
}
