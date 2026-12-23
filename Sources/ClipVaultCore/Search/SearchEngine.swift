import Foundation

/// Turns a `SearchQuery` + `SearchScope` into SQL over the item store.
///
/// Free text uses the FTS5 trigram index (substring, case-insensitive). Terms shorter
/// than three characters cannot use trigrams and fall back to `LIKE`. When the store is
/// encrypted there is no plaintext index, so free text is matched in memory after
/// decryption; structured filters still run in SQL.
public struct SearchEngine {
    public let store: ItemStore
    public var fuzzyEnabled: Bool
    /// How many recent items the fuzzy fallback examines.
    public var fuzzyWindow = 20_000

    public init(store: ItemStore, fuzzyEnabled: Bool = true) {
        self.store = store
        self.fuzzyEnabled = fuzzyEnabled
    }

    static let order = "ORDER BY i.is_pinned DESC, i.last_used_at DESC, i.id DESC"

    /// Builds the WHERE clause for everything except free text.
    func structuralConditions(_ query: SearchQuery, scope: SearchScope) -> (sql: [String], params: [Any?]) {
        var sql: [String] = []
        var params: [Any?] = []

        func typeList(_ types: [ContentType], negated: Bool) {
            let marks = types.map { _ in "?" }.joined(separator: ", ")
            sql.append("i.content_type \(negated ? "NOT IN" : "IN") (\(marks))")
            params.append(contentsOf: types.map { $0.rawValue as Any? })
        }

        switch scope {
        case .all: break
        case .pinned: sql.append("i.is_pinned = 1")
        case .favorites: sql.append("i.is_favorite = 1")
        case .collection(let id):
            sql.append("EXISTS (SELECT 1 FROM clipboard_item_collections ic WHERE ic.clipboard_item_id = i.id AND ic.collection_id = ?)")
            params.append(id)
        case .tag(let id):
            sql.append("EXISTS (SELECT 1 FROM clipboard_item_tags it WHERE it.clipboard_item_id = i.id AND it.tag_id = ?)")
            params.append(id)
        case .images, .links, .files, .code, .text:
            if let types = scope.contentTypes { typeList(types, negated: false) }
        }

        for filter in query.typeFilters { typeList(filter.types, negated: filter.negated) }
        for app in query.apps {
            sql.append("(i.source_application LIKE ? ESCAPE '\\' OR i.source_bundle_identifier LIKE ? ESCAPE '\\')")
            let pattern = SearchEngine.likePattern(app)
            params.append(contentsOf: [pattern, pattern])
        }
        for app in query.excludedApps {
            sql.append("NOT (COALESCE(i.source_application, '') LIKE ? ESCAPE '\\' OR COALESCE(i.source_bundle_identifier, '') LIKE ? ESCAPE '\\')")
            let pattern = SearchEngine.likePattern(app)
            params.append(contentsOf: [pattern, pattern])
        }
        for tag in query.tags {
            sql.append("""
                EXISTS (SELECT 1 FROM clipboard_item_tags it JOIN tags t ON t.id = it.tag_id
                        WHERE it.clipboard_item_id = i.id AND t.name LIKE ? ESCAPE '\\')
                """)
            params.append(SearchEngine.likePattern(tag, anchored: true))
        }
        for collection in query.collections {
            sql.append("""
                EXISTS (SELECT 1 FROM clipboard_item_collections ic JOIN collections c ON c.id = ic.collection_id
                        WHERE ic.clipboard_item_id = i.id AND c.name LIKE ? ESCAPE '\\')
                """)
            params.append(SearchEngine.likePattern(collection))
        }
        for language in query.languages {
            sql.append("i.language = ?")
            params.append(language)
        }
        if let pinned = query.pinned { sql.append("i.is_pinned = ?"); params.append(pinned) }
        if let favorite = query.favorite { sql.append("i.is_favorite = ?"); params.append(favorite) }
        if let sensitive = query.sensitive { sql.append("i.is_sensitive = ?"); params.append(sensitive) }
        if let before = query.before { sql.append("i.last_used_at < ?"); params.append(before) }
        if let after = query.after { sql.append("i.last_used_at >= ?"); params.append(after) }
        return (sql, params)
    }

    static func likePattern(_ value: String, anchored: Bool = false) -> String {
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        return anchored ? escaped : "%\(escaped)%"
    }

    /// Quotes a term for an FTS5 MATCH expression.
    static func ftsPhrase(_ term: String) -> String {
        "\"" + term.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    public func search(_ query: SearchQuery, scope: SearchScope = .all, limit: Int = 100, offset: Int = 0) throws -> [ClipItem] {
        let base = structuralConditions(query, scope: scope)
        guard query.hasFreeText else {
            return try run(conditions: base.sql, params: base.params, limit: limit, offset: offset)
        }
        if store.cipher != nil {
            return try scanDecrypted(query, base: base, limit: limit, offset: offset)
        }

        var sql = base.sql
        var params = base.params
        let indexed = query.terms.filter { $0.count >= 3 }
        if !indexed.isEmpty {
            sql.append("i.id IN (SELECT rowid FROM items_fts WHERE items_fts MATCH ?)")
            params.append(indexed.map(SearchEngine.ftsPhrase).joined(separator: " AND "))
        }
        for term in query.terms where term.count < 3 {
            sql.append("(i.text_content LIKE ? ESCAPE '\\' OR i.source_application LIKE ? ESCAPE '\\')")
            let pattern = SearchEngine.likePattern(term)
            params.append(contentsOf: [pattern, pattern])
        }
        var results = try run(conditions: sql, params: params, limit: limit, offset: offset)

        // Fuzzy fallback fills the first page when exact matching finds little.
        if fuzzyEnabled, offset == 0, results.count < min(limit, 20), query.freeText.count >= 3 {
            let exclude = Set(results.map(\.id))
            results += try fuzzyMatches(query, base: base, excluding: exclude, limit: min(limit, 20) - results.count)
        }
        return results
    }

    private func run(conditions: [String], params: [Any?], limit: Int, offset: Int) throws -> [ClipItem] {
        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        return try store.db.query(
            "SELECT \(ItemStore.columns) FROM clipboard_items i \(whereClause) \(SearchEngine.order) LIMIT ? OFFSET ?",
            params + [limit, offset]).map(store.makeItem)
    }

    private func fuzzyMatches(_ query: SearchQuery, base: (sql: [String], params: [Any?]),
                              excluding: Set<Int64>, limit: Int) throws -> [ClipItem] {
        guard limit > 0 else { return [] }
        let whereClause = base.sql.isEmpty ? "" : "WHERE " + base.sql.joined(separator: " AND ")
        let rows = try store.db.query("""
            SELECT i.id, substr(i.text_content, 1, 400) AS head, COALESCE(i.source_application, '') AS app
            FROM clipboard_items i \(whereClause) ORDER BY i.last_used_at DESC LIMIT ?
            """, base.params + [fuzzyWindow])
        let pattern = query.freeText
        var scored: [(id: Int64, score: Int)] = []
        for row in rows {
            let id = row.int("id")
            guard !excluding.contains(id) else { continue }
            let head = row.string("head") ?? ""
            if let score = Fuzzy.score(pattern: pattern, in: head) ?? Fuzzy.score(pattern: pattern, in: row.string("app") ?? "") {
                scored.append((id, score))
            }
        }
        let best = scored.sorted { $0.score > $1.score }.prefix(limit).map(\.id)
        return try store.items(ids: Array(best))
    }

    /// Encrypted stores: apply structural filters in SQL, then match text after decrypting.
    private func scanDecrypted(_ query: SearchQuery, base: (sql: [String], params: [Any?]), limit: Int, offset: Int) throws -> [ClipItem] {
        let whereClause = base.sql.isEmpty ? "" : "WHERE " + base.sql.joined(separator: " AND ")
        let terms = query.terms.map { $0.lowercased() }
        var matches: [ClipItem] = []
        var fuzzy: [(item: ClipItem, score: Int)] = []
        var skipped = 0
        var page = 0
        let pageSize = 500
        while matches.count < limit {
            let rows = try store.db.query(
                "SELECT \(ItemStore.columns) FROM clipboard_items i \(whereClause) \(SearchEngine.order) LIMIT ? OFFSET ?",
                base.params + [pageSize, page * pageSize])
            if rows.isEmpty { break }
            for row in rows {
                let item = store.makeItem(row)
                let haystack = (item.text + " " + (item.sourceApplication ?? "")).lowercased()
                if terms.allSatisfy({ haystack.contains($0) }) {
                    if skipped < offset { skipped += 1 } else if matches.count < limit { matches.append(item) }
                } else if fuzzyEnabled, offset == 0, fuzzy.count < 200,
                          let score = Fuzzy.score(pattern: query.freeText, in: String(item.text.prefix(400))) {
                    fuzzy.append((item, score))
                }
            }
            page += 1
        }
        if matches.count < min(limit, 20) {
            matches += fuzzy.sorted { $0.score > $1.score }.prefix(min(limit, 20) - matches.count).map(\.item)
        }
        return matches
    }

    /// Number of items matching the structural part of a query (used for sidebar counts).
    public func count(scope: SearchScope) -> Int {
        let base = structuralConditions(SearchQuery(), scope: scope)
        let whereClause = base.sql.isEmpty ? "" : "WHERE " + base.sql.joined(separator: " AND ")
        return Int((try? store.db.scalarInt("SELECT COUNT(*) FROM clipboard_items i \(whereClause)", base.params)) ?? 0)
    }
}
