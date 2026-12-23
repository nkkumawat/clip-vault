import Foundation

/// Versioned schema migrations. `PRAGMA user_version` records how many have run.
/// Never edit a shipped migration: append a new one instead.
public enum Schema {
    public typealias Migration = (Database) throws -> Void

    public static let migrations: [Migration] = [v1CoreTables, v2SearchIndex]

    public static var latestVersion: Int { migrations.count }

    /// Applies every pending migration, each inside its own transaction.
    public static func migrate(_ db: Database, upTo target: Int? = nil) throws {
        let target = min(target ?? latestVersion, latestVersion)
        let current = db.userVersion
        guard current <= latestVersion else {
            throw DatabaseError(code: 0, message: "Database schema version \(current) is newer than this build supports (\(latestVersion)).", sql: nil)
        }
        guard current < target else { return }
        for version in current..<target {
            try db.transaction {
                try migrations[version](db)
                try db.executeScript("PRAGMA user_version = \(version + 1)")
            }
        }
    }

    private static func v1CoreTables(_ db: Database) throws {
        try db.executeScript("""
            CREATE TABLE clipboard_items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                content_type TEXT NOT NULL,
                text_content TEXT NOT NULL DEFAULT '',
                content_hash TEXT NOT NULL,
                source_application TEXT,
                source_bundle_identifier TEXT,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                last_used_at REAL NOT NULL,
                copy_count INTEGER NOT NULL DEFAULT 1,
                is_favorite INTEGER NOT NULL DEFAULT 0 CHECK (is_favorite IN (0, 1)),
                is_pinned INTEGER NOT NULL DEFAULT 0 CHECK (is_pinned IN (0, 1)),
                is_sensitive INTEGER NOT NULL DEFAULT 0 CHECK (is_sensitive IN (0, 1)),
                is_encrypted INTEGER NOT NULL DEFAULT 0 CHECK (is_encrypted IN (0, 1)),
                expires_at REAL,
                storage_path TEXT,
                byte_size INTEGER NOT NULL DEFAULT 0,
                language TEXT,
                metadata_json TEXT NOT NULL DEFAULT '{}'
            );
            CREATE INDEX idx_items_hash ON clipboard_items(content_hash);
            CREATE INDEX idx_items_order ON clipboard_items(is_pinned DESC, last_used_at DESC);
            CREATE INDEX idx_items_type ON clipboard_items(content_type, last_used_at DESC);
            CREATE INDEX idx_items_bundle ON clipboard_items(source_bundle_identifier);
            CREATE INDEX idx_items_created ON clipboard_items(created_at);
            CREATE INDEX idx_items_favorite ON clipboard_items(last_used_at DESC) WHERE is_favorite = 1;
            CREATE INDEX idx_items_expiry ON clipboard_items(expires_at) WHERE expires_at IS NOT NULL;

            CREATE TABLE item_representations (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                clipboard_item_id INTEGER NOT NULL REFERENCES clipboard_items(id) ON DELETE CASCADE,
                pasteboard_type TEXT NOT NULL,
                blob_hash TEXT NOT NULL,
                byte_size INTEGER NOT NULL DEFAULT 0,
                UNIQUE (clipboard_item_id, pasteboard_type)
            );
            CREATE INDEX idx_reps_blob ON item_representations(blob_hash);

            CREATE TABLE collections (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL UNIQUE COLLATE NOCASE,
                created_at REAL NOT NULL
            );
            CREATE TABLE tags (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL UNIQUE COLLATE NOCASE,
                created_at REAL NOT NULL
            );
            CREATE TABLE clipboard_item_tags (
                clipboard_item_id INTEGER NOT NULL REFERENCES clipboard_items(id) ON DELETE CASCADE,
                tag_id INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
                PRIMARY KEY (clipboard_item_id, tag_id)
            ) WITHOUT ROWID;
            CREATE INDEX idx_item_tags_tag ON clipboard_item_tags(tag_id);
            CREATE TABLE clipboard_item_collections (
                clipboard_item_id INTEGER NOT NULL REFERENCES clipboard_items(id) ON DELETE CASCADE,
                collection_id INTEGER NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
                PRIMARY KEY (clipboard_item_id, collection_id)
            ) WITHOUT ROWID;
            CREATE INDEX idx_item_collections_collection ON clipboard_item_collections(collection_id);

            CREATE TABLE automation_rules (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                conditions_json TEXT NOT NULL,
                actions_json TEXT NOT NULL,
                priority INTEGER NOT NULL DEFAULT 0,
                enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1))
            );
            CREATE INDEX idx_rules_priority ON automation_rules(priority);

            CREATE TABLE settings (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            ) WITHOUT ROWID;
            """)
    }

    private static func v2SearchIndex(_ db: Database) throws {
        // Trigram tokenizer gives case-insensitive substring search, which suits
        // clipboard content (identifiers, URLs, partial words) better than word tokens.
        try db.executeScript("""
            CREATE VIRTUAL TABLE items_fts USING fts5(text, app, tokenize = 'trigram');
            INSERT INTO items_fts(rowid, text, app)
                SELECT id, substr(text_content, 1, \(ItemStore.maxIndexedCharacters)), COALESCE(source_application, '')
                FROM clipboard_items WHERE is_encrypted = 0;
            CREATE TABLE search_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                query TEXT NOT NULL UNIQUE COLLATE NOCASE,
                used_at REAL NOT NULL
            );
            """)
        // Zero out deleted index content on disk where the SQLite build supports it.
        try? db.executeScript("INSERT INTO items_fts(items_fts, rank) VALUES('secure-delete', 1)")
    }
}
