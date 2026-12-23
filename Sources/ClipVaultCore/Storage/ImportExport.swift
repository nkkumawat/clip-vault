import Foundation

public enum PortabilityError: Error, LocalizedError, Equatable {
    case notClipVaultExport
    case unsupportedVersion(Int)
    case unreadable(String)
    case invalidBackup(String)

    public var errorDescription: String? {
        switch self {
        case .notClipVaultExport: return "This file is not a ClipVault export."
        case .unsupportedVersion(let v): return "This export uses format version \(v), which this version of ClipVault cannot read."
        case .unreadable(let why): return "The file could not be read: \(why)"
        case .invalidBackup(let why): return "The backup is not valid: \(why)"
        }
    }
}

/// The JSON interchange format. Timestamps are ISO 8601; binary payloads are Base64.
public struct ExportDocument: Codable {
    public static let formatName = "clipvault-export"
    public static let currentVersion = 1

    public struct Representation: Codable {
        public var type: String
        /// Base64 payload, or `nil` when the payload was written to `file` instead.
        public var base64: String?
        /// Path relative to the export file, used when images are exported separately.
        public var file: String?
    }

    public struct Item: Codable {
        public var contentType: String
        public var text: String
        public var contentHash: String
        public var sourceApplication: String?
        public var sourceBundleIdentifier: String?
        public var createdAt: Date
        public var lastUsedAt: Date
        public var copyCount: Int?
        public var isFavorite: Bool
        public var isPinned: Bool
        public var isSensitive: Bool?
        public var language: String?
        public var metadata: ItemMetadata?
        public var primaryType: String?
        public var tags: [String]
        public var collections: [String]
        public var representations: [Representation]
    }

    public struct Rule: Codable {
        public var name: String
        public var matchMode: AutomationRule.MatchMode
        public var conditions: [RuleCondition]
        public var actions: [RuleAction]
        public var enabled: Bool
    }

    public var format: String
    public var version: Int
    public var exportedAt: Date
    public var application: String
    public var items: [Item]
    public var collections: [String]
    public var tags: [String]
    public var rules: [Rule]?
}

public struct ImportReport: Equatable, Sendable {
    public var imported = 0
    public var duplicates = 0
    public var invalid = 0
    public var collectionsCreated = 0
    public var tagsCreated = 0
    public var rulesImported = 0
    public var problems: [String] = []

    public var summary: String {
        var parts = ["\(imported) imported", "\(duplicates) already present"]
        if invalid > 0 { parts.append("\(invalid) invalid") }
        if rulesImported > 0 { parts.append("\(rulesImported) rules") }
        return parts.joined(separator: ", ")
    }
}

public struct ExportOptions: Sendable {
    /// `nil` exports the whole history.
    public var itemIDs: [Int64]?
    /// Write image/PDF payloads as files in a sibling folder instead of inline Base64.
    public var separateBinaryFiles = false
    /// Leave out entries flagged as sensitive.
    public var excludeSensitive = true
    public var includeRules = true

    public init(itemIDs: [Int64]? = nil, separateBinaryFiles: Bool = false, excludeSensitive: Bool = true, includeRules: Bool = true) {
        self.itemIDs = itemIDs
        self.separateBinaryFiles = separateBinaryFiles
        self.excludeSensitive = excludeSensitive
        self.includeRules = includeRules
    }
}

public struct HistoryPorter {
    public let store: ItemStore

    public init(store: ItemStore) { self.store = store }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    // MARK: Export

    /// Writes the export JSON to `url`. Exported data is always plaintext, even if the
    /// store is encrypted: the caller should warn the user.
    @discardableResult
    public func export(to url: URL, options: ExportOptions = ExportOptions()) throws -> Int {
        let ids: [Int64]
        if let selected = options.itemIDs {
            ids = selected
        } else {
            ids = try store.db.query("SELECT id FROM clipboard_items ORDER BY last_used_at DESC, id DESC").map { $0.int("id") }
        }

        let binaryDirName = url.deletingPathExtension().lastPathComponent + "-files"
        let binaryDir = url.deletingLastPathComponent().appendingPathComponent(binaryDirName, isDirectory: true)
        if options.separateBinaryFiles {
            try FileManager.default.createDirectory(at: binaryDir, withIntermediateDirectories: true)
        }

        var items: [ExportDocument.Item] = []
        var usedTags = Set<String>(), usedCollections = Set<String>()
        for id in ids {
            guard let item = try store.item(id: id) else { continue }
            if options.excludeSensitive, item.isSensitive { continue }
            let tags = try store.tagNames(for: id)
            let collections = try store.collectionNames(for: id)
            usedTags.formUnion(tags)
            usedCollections.formUnion(collections)

            var primaryType: String?
            var reps: [ExportDocument.Representation] = []
            for row in try store.db.query("SELECT pasteboard_type, blob_hash FROM item_representations WHERE clipboard_item_id = ? ORDER BY id", [id]) {
                guard let type = row.string("pasteboard_type"), let hash = row.string("blob_hash"),
                      let data = store.blobs.read(hash) else { continue }
                if hash == item.storagePath { primaryType = type }
                let isBinary = type == PasteboardTypes.png || type == PasteboardTypes.jpeg || type == PasteboardTypes.pdf
                if options.separateBinaryFiles, isBinary {
                    let ext = type == PasteboardTypes.png ? "png" : type == PasteboardTypes.jpeg ? "jpg" : "pdf"
                    let name = "\(hash.prefix(16)).\(ext)"
                    try data.write(to: binaryDir.appendingPathComponent(name), options: .atomic)
                    reps.append(.init(type: type, base64: nil, file: "\(binaryDirName)/\(name)"))
                } else {
                    reps.append(.init(type: type, base64: data.base64EncodedString(), file: nil))
                }
            }
            items.append(.init(contentType: item.contentType.rawValue, text: try store.fullText(id: id),
                               contentHash: item.contentHash, sourceApplication: item.sourceApplication,
                               sourceBundleIdentifier: item.sourceBundleIdentifier, createdAt: item.createdAt,
                               lastUsedAt: item.lastUsedAt, copyCount: item.copyCount, isFavorite: item.isFavorite,
                               isPinned: item.isPinned, isSensitive: item.isSensitive, language: item.language,
                               metadata: item.metadata, primaryType: primaryType, tags: tags, collections: collections,
                               representations: reps))
        }

        let wholeHistory = options.itemIDs == nil
        let rules = options.includeRules && wholeHistory
            ? try store.rules().map { ExportDocument.Rule(name: $0.name, matchMode: $0.matchMode, conditions: $0.conditions, actions: $0.actions, enabled: $0.enabled) }
            : nil
        let document = ExportDocument(
            format: ExportDocument.formatName, version: ExportDocument.currentVersion, exportedAt: Date(),
            application: "ClipVault", items: items,
            collections: wholeHistory ? try store.collections().map(\.name) : usedCollections.sorted(),
            tags: wholeHistory ? try store.tags().map(\.name) : usedTags.sorted(), rules: rules)
        try HistoryPorter.encoder.encode(document).write(to: url, options: .atomic)
        return items.count
    }

    /// Writes every stored image as a standalone file. Returns how many were written.
    @discardableResult
    public func exportImages(to directory: URL, itemIDs: [Int64]? = nil) throws -> Int {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let rows = try store.db.query("SELECT id, storage_path, created_at FROM clipboard_items WHERE content_type = 'image' AND storage_path IS NOT NULL ORDER BY created_at")
        let wanted = itemIDs.map(Set.init)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        var written = 0
        for row in rows {
            let id = row.int("id")
            if let wanted, !wanted.contains(id) { continue }
            guard let hash = row.string("storage_path"), let data = store.blobs.read(hash) else { continue }
            let ext = ImageTools.format(of: data)?.fileExtension ?? "png"
            let stamp = formatter.string(from: row.date("created_at") ?? Date())
            try data.write(to: directory.appendingPathComponent("ClipVault \(stamp) #\(id).\(ext)"), options: .atomic)
            written += 1
        }
        return written
    }

    // MARK: Import

    /// Parses and validates an export file without changing anything.
    public func read(_ url: URL) throws -> ExportDocument {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw PortabilityError.unreadable(error.localizedDescription) }
        guard let probe = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              probe["format"] as? String == ExportDocument.formatName else { throw PortabilityError.notClipVaultExport }
        let version = probe["version"] as? Int ?? 0
        guard (1...ExportDocument.currentVersion).contains(version) else { throw PortabilityError.unsupportedVersion(version) }
        do { return try HistoryPorter.decoder.decode(ExportDocument.self, from: data) } catch {
            throw PortabilityError.unreadable("\(error)")
        }
    }

    /// Merges an export into the store. Existing entries are never overwritten:
    /// an entry whose content hash is already present is counted as a duplicate.
    @discardableResult
    public func importDocument(_ document: ExportDocument, baseURL: URL? = nil, importRules: Bool = true) throws -> ImportReport {
        var report = ImportReport()
        let existingTags = Set(try store.tags().map { $0.name.lowercased() })
        let existingCollections = Set(try store.collections().map { $0.name.lowercased() })

        try store.db.transaction {
            for name in document.collections where !name.trimmingCharacters(in: .whitespaces).isEmpty {
                try store.createCollection(name)
                if !existingCollections.contains(name.lowercased()) { report.collectionsCreated += 1 }
            }
            for name in document.tags where !ItemStore.normalize(name: name).isEmpty {
                try store.createTag(name)
                if !existingTags.contains(name.lowercased()) { report.tagsCreated += 1 }
            }

            for (index, entry) in document.items.enumerated() {
                guard let type = ContentType(rawValue: entry.contentType) else {
                    report.invalid += 1
                    report.problems.append("Item \(index + 1): unknown content type “\(entry.contentType)”")
                    continue
                }
                var reps: [PasteboardRepresentation] = []
                var broken = false
                for rep in entry.representations {
                    if let b64 = rep.base64, let data = Data(base64Encoded: b64) {
                        reps.append(PasteboardRepresentation(type: rep.type, data: data))
                    } else if let file = rep.file, let baseURL, !file.contains(".."),
                              let data = try? Data(contentsOf: baseURL.appendingPathComponent(file)) {
                        reps.append(PasteboardRepresentation(type: rep.type, data: data))
                    } else {
                        broken = true
                    }
                }
                let needsBinary = type == .image || type == .pdf
                if needsBinary, reps.isEmpty || broken {
                    report.invalid += 1
                    report.problems.append("Item \(index + 1): missing binary data")
                    continue
                }
                if !needsBinary, type != .other, type != .file, entry.text.isEmpty {
                    report.invalid += 1
                    report.problems.append("Item \(index + 1): empty text")
                    continue
                }
                // Recompute the hash from content rather than trusting the file.
                let hash = HistoryPorter.contentHash(type: type, text: entry.text, representations: reps, primaryType: entry.primaryType)
                if try store.item(hash: hash) != nil {
                    report.duplicates += 1
                    continue
                }
                var metadata = entry.metadata ?? ItemMetadata()
                if type == .file, metadata.filePaths == nil {
                    metadata.filePaths = entry.text.split(separator: "\n").map(String.init)
                }
                let draft = ItemDraft(contentType: type, text: entry.text, contentHash: hash,
                                      sourceApplication: entry.sourceApplication,
                                      sourceBundleIdentifier: entry.sourceBundleIdentifier, createdAt: entry.createdAt,
                                      primaryType: entry.primaryType ?? (needsBinary ? reps.first?.type : nil),
                                      representations: reps, language: entry.language, metadata: metadata,
                                      isSensitive: entry.isSensitive ?? false, isFavorite: entry.isFavorite, isPinned: entry.isPinned)
                let inserted = try store.insert(draft, duplicateHandling: .keepPosition).item
                try store.db.execute("UPDATE clipboard_items SET last_used_at = ?, copy_count = ? WHERE id = ?",
                                     [entry.lastUsedAt, max(1, entry.copyCount ?? 1), inserted.id])
                for tag in entry.tags { try store.addTag(tag, to: [inserted.id]) }
                for name in entry.collections {
                    let collection = try store.createCollection(name)
                    try store.add(items: [inserted.id], toCollection: collection.id)
                }
                report.imported += 1
            }

            if importRules, let rules = document.rules {
                let existing = Set(try store.rules().map(\.name))
                for rule in rules where !existing.contains(rule.name) {
                    try store.save(rule: AutomationRule(name: rule.name, matchMode: rule.matchMode, conditions: rule.conditions,
                                                        actions: rule.actions, enabled: rule.enabled))
                    report.rulesImported += 1
                }
            }
        }
        if report.problems.count > 20 { report.problems = Array(report.problems.prefix(20)) + ["…"] }
        return report
    }

    /// The same hashing the classifier uses, so imported entries dedupe against captured ones.
    static func contentHash(type: ContentType, text: String, representations: [PasteboardRepresentation], primaryType: String?) -> String {
        switch type {
        case .file: return Hashing.sha256Hex("file:" + text)
        case .image:
            let data = representations.first { $0.type == primaryType }?.data ?? representations.first?.data ?? Data()
            return Hashing.sha256Hex("image:" + Hashing.sha256Hex(data))
        case .pdf:
            let data = representations.first { $0.type == primaryType }?.data ?? representations.first?.data ?? Data()
            return Hashing.sha256Hex("pdf:" + Hashing.sha256Hex(data))
        case .other:
            return Hashing.sha256Hex("other:" + representations.map { $0.type + ":" + Hashing.sha256Hex($0.data) }.joined(separator: "|"))
        case .text, .richText, .html, .url, .color, .code:
            return Hashing.sha256Hex("text:" + text)
        }
    }
}

/// Whole-store backup and restore.
///
/// A backup is a folder (`….clipvaultbackup`) containing a consistent copy of the
/// database, the blob files and a manifest. If the store is encrypted, so is the
/// backup, and it can only be restored on a Mac that has the same Keychain key.
public struct BackupManager {
    public struct Manifest: Codable, Equatable {
        public var format: String
        public var version: Int
        public var createdAt: Date
        public var schemaVersion: Int
        public var itemCount: Int
        public var encrypted: Bool
    }

    public static let formatName = "clipvault-backup"
    public static let fileExtension = "clipvaultbackup"

    public let store: ItemStore

    public init(store: ItemStore) { self.store = store }

    private static var coder: (JSONEncoder, JSONDecoder) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (e, d)
    }

    @discardableResult
    public func createBackup(at url: URL) throws -> Manifest {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        try store.db.backup(to: url.appendingPathComponent("clipvault.sqlite").path)
        let blobDir = url.appendingPathComponent("blobs", isDirectory: true)
        try fm.createDirectory(at: blobDir, withIntermediateDirectories: true)
        for hash in store.blobs.allHashes() {
            let source = store.blobs.url(for: hash)
            let target = blobDir.appendingPathComponent(String(hash.prefix(2)), isDirectory: true)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: target.appendingPathComponent(hash))
        }
        let manifest = Manifest(format: BackupManager.formatName, version: 1, createdAt: Date(),
                                schemaVersion: store.db.userVersion, itemCount: store.count(), encrypted: store.cipher != nil)
        try BackupManager.coder.0.encode(manifest).write(to: url.appendingPathComponent("manifest.json"), options: .atomic)
        return manifest
    }

    /// Checks that `url` is a usable backup and returns its manifest. Changes nothing.
    public static func validate(_ url: URL) throws -> Manifest {
        let manifestURL = url.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? coder.1.decode(Manifest.self, from: data) else {
            throw PortabilityError.invalidBackup("manifest.json is missing or unreadable")
        }
        guard manifest.format == formatName else { throw PortabilityError.invalidBackup("unexpected format") }
        guard manifest.schemaVersion <= Schema.latestVersion else {
            throw PortabilityError.invalidBackup("created by a newer version of ClipVault")
        }
        let dbURL = url.appendingPathComponent("clipvault.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path) else { throw PortabilityError.invalidBackup("database file is missing") }
        // Open a private copy so validation never modifies the backup itself.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("clipvault-verify-\(UUID().uuidString).sqlite")
        try FileManager.default.copyItem(at: dbURL, to: scratch)
        defer {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: scratch.path + suffix) }
        }
        let db: Database
        do { db = try Database(path: scratch.path) } catch {
            throw PortabilityError.invalidBackup("the database file is not a readable SQLite database")
        }
        defer { db.close() }
        if let problems = db.integrityProblems() {
            throw PortabilityError.invalidBackup("database failed its integrity check (\(problems.first ?? "unknown"))")
        }
        return manifest
    }

    /// Replaces the live store with the backup. The current data is first saved as a
    /// safety backup next to the store, whose location is returned.
    /// The caller must have confirmed this with the user.
    @discardableResult
    public func restore(from url: URL) throws -> URL {
        let manifest = try BackupManager.validate(url)
        guard !store.db.isInMemory else { throw PortabilityError.invalidBackup("the current store is not on disk") }
        let fm = FileManager.default
        let dbURL = URL(fileURLWithPath: store.db.path)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let safety = dbURL.deletingLastPathComponent().appendingPathComponent("Before restore \(stamp).\(BackupManager.fileExtension)")
        try createBackup(at: safety)

        try store.db.withClosedConnection {
            for suffix in ["", "-wal", "-shm"] { try? fm.removeItem(atPath: dbURL.path + suffix) }
            try fm.copyItem(at: url.appendingPathComponent("clipvault.sqlite"), to: dbURL)
            store.blobs.removeAll()
            let blobDir = url.appendingPathComponent("blobs", isDirectory: true)
            for dir in (try? fm.contentsOfDirectory(at: blobDir, includingPropertiesForKeys: nil)) ?? [] where dir.hasDirectoryPath {
                for file in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                    let target = store.blobs.url(for: file.lastPathComponent)
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.removeItem(at: target)
                    try fm.copyItem(at: file, to: target)
                }
            }
        }
        try Schema.migrate(store.db)
        try store.db.executeScript("CREATE TEMP TABLE IF NOT EXISTS cv_ids (id INTEGER PRIMARY KEY)")
        Log.info("restored backup with \(manifest.itemCount) items")
        store.didChange.send()
        return safety
    }
}
