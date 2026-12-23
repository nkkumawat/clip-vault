import Foundation
import Testing
@testable import ClipVaultCore

@Suite("Import and export")
struct ImportExportTests {
    let scratch = Scratch()

    /// A store with one of everything interesting.
    private func populated() throws -> (store: ItemStore, ids: [String: Int64], png: Data) {
        let store = try scratch.store()
        var ids: [String: Int64] = [:]
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        ids["text"] = try store.add("exported plain text", app: "Notes", bundle: "com.apple.Notes", date: base).id
        ids["code"] = try store.add("let x = 1", type: .code, app: "Xcode", date: base.addingTimeInterval(10), language: "swift").id
        ids["rich"] = try store.insert(ItemDraft(contentType: .richText, text: "rich body", contentHash: Hashing.sha256Hex("text:rich body"),
                                                 createdAt: base.addingTimeInterval(20),
                                                 representations: [.init(type: PasteboardTypes.rtf, data: Fixtures.data("sample.rtf"))])).item.id
        let png = TestImages.png(width: 16, height: 9)
        ids["image"] = try store.addImage(png, date: base.addingTimeInterval(30)).id
        ids["secret"] = try store.add("api_key = abcdef1234567890abcd", date: base.addingTimeInterval(40), sensitive: true).id
        var meta = ItemMetadata(); meta.filePaths = ["/tmp/x.txt"]
        ids["file"] = try store.insert(ItemDraft(contentType: .file, text: "/tmp/x.txt", contentHash: Hashing.sha256Hex("file:/tmp/x.txt"),
                                                 createdAt: base.addingTimeInterval(50), metadata: meta)).item.id
        try store.addTag("work", to: [ids["text"]!, ids["code"]!])
        let dev = try store.createCollection("Development")
        try store.add(items: [ids["code"]!], toCollection: dev.id)
        try store.createCollection("Empty Collection")
        try store.createTag("unused-tag")
        try store.setFavorite(true, ids: [ids["text"]!])
        try store.setPinned(true, ids: [ids["code"]!])
        try store.save(rule: AutomationRule(name: "Rule One", matchMode: .any, conditions: [RuleCondition(.sourceApp, "Terminal", negate: true)],
                                            actions: [RuleAction(.addTag, "development")], enabled: false))
        return (store, ids, png)
    }

    @Test func fullRoundTrip() throws {
        let (source, ids, png) = try populated()
        let url = scratch.dir.appendingPathComponent("history.json")
        let exported = try HistoryPorter(store: source).export(to: url, options: ExportOptions(excludeSensitive: false))
        #expect(exported == 6)

        let target = try scratch.store()
        let porter = HistoryPorter(store: target)
        let document = try porter.read(url)
        #expect(document.format == "clipvault-export")
        #expect(document.version == 1)
        let report = try porter.importDocument(document, baseURL: url.deletingLastPathComponent())
        #expect(report.imported == 6)
        #expect(report.duplicates == 0)
        #expect(report.invalid == 0)
        #expect(report.rulesImported == 1)
        #expect(report.collectionsCreated == 2)
        #expect(report.tagsCreated == 2)
        #expect(report.problems.isEmpty)

        #expect(target.count() == 6)
        #expect(target.countsByType() == source.countsByType())
        #expect(try target.collections().map(\.name) == ["Development", "Empty Collection"])
        #expect(try target.tags().map(\.name) == ["unused-tag", "work"])

        let text = try #require(try target.item(hash: Hashing.sha256Hex("text:exported plain text")))
        let original = try #require(try source.item(id: ids["text"]!))
        #expect(text.isFavorite && !text.isPinned)
        #expect(text.sourceApplication == "Notes")
        #expect(text.sourceBundleIdentifier == "com.apple.Notes")
        #expect(abs(text.createdAt.timeIntervalSince(original.createdAt)) < 1)
        #expect(abs(text.lastUsedAt.timeIntervalSince(original.lastUsedAt)) < 1)
        #expect(try target.tagNames(for: text.id) == ["work"])

        let code = try #require(try target.item(hash: Hashing.sha256Hex("text:let x = 1")))
        #expect(code.contentType == .code)
        #expect(code.language == "swift")
        #expect(code.isPinned)
        #expect(try target.collectionNames(for: code.id) == ["Development"])

        let rich = try #require(try target.item(hash: Hashing.sha256Hex("text:rich body")))
        #expect(try target.representations(itemID: rich.id) == [.init(type: PasteboardTypes.rtf, data: Fixtures.data("sample.rtf"))])

        let image = try #require(try target.recent(limit: 20).first { $0.contentType == .image })
        #expect(target.primaryData(for: image) == png)
        #expect(image.metadata.width == 16 && image.metadata.height == 9)
        #expect(image.contentHash == (try source.item(id: ids["image"]!))?.contentHash)

        let secret = try #require(try target.item(hash: Hashing.sha256Hex("text:api_key = abcdef1234567890abcd")))
        #expect(secret.isSensitive)
        let file = try #require(try target.recent(limit: 20).first { $0.contentType == .file })
        #expect(file.metadata.filePaths == ["/tmp/x.txt"])

        let rule = try #require(try target.rules().first)
        #expect(rule.name == "Rule One")
        #expect(rule.matchMode == .any)
        #expect(rule.enabled == false)
        #expect(rule.conditions.first?.negate == true)
        #expect(rule.actions.first?.value == "development")

        // Imported entries are searchable.
        #expect(try SearchEngine(store: target).search(SearchQuery(parsing: "exported plain")).map(\.id) == [text.id])
        // Ordering by recency survives.
        #expect(try target.recent(limit: 1).first?.contentType == .file)
    }

    @Test func sensitiveItemsAreExcludedByDefault() throws {
        let (source, _, _) = try populated()
        let url = scratch.dir.appendingPathComponent("safe.json")
        #expect(try HistoryPorter(store: source).export(to: url) == 5)
        let raw = try String(contentsOf: url, encoding: .utf8)
        #expect(!raw.contains("abcdef1234567890abcd"))
    }

    @Test func exportSelectedEntriesOnly() throws {
        let (source, ids, _) = try populated()
        let url = scratch.dir.appendingPathComponent("selected.json")
        let n = try HistoryPorter(store: source).export(to: url, options: ExportOptions(itemIDs: [ids["code"]!, ids["text"]!]))
        #expect(n == 2)
        let doc = try HistoryPorter(store: source).read(url)
        #expect(doc.items.map(\.text) == ["let x = 1", "exported plain text"])
        #expect(doc.tags == ["work"], "only tags used by the selection")
        #expect(doc.collections == ["Development"])
        #expect(doc.rules == nil, "rules travel only with a whole-history export")
    }

    @Test func imagesCanBeExportedAsSeparateFiles() throws {
        let (source, _, png) = try populated()
        let url = scratch.dir.appendingPathComponent("split.json")
        try HistoryPorter(store: source).export(to: url, options: ExportOptions(separateBinaryFiles: true))
        let doc = try HistoryPorter(store: source).read(url)
        let image = try #require(doc.items.first { $0.contentType == "image" })
        let rep = try #require(image.representations.first)
        #expect(rep.base64 == nil)
        let relative = try #require(rep.file)
        #expect(relative.hasPrefix("split-files/"))
        #expect(try Data(contentsOf: scratch.dir.appendingPathComponent(relative)) == png)
        // Non-binary representations stay inline.
        let rich = try #require(doc.items.first { $0.contentType == "richtext" })
        #expect(rich.representations.first?.base64 != nil)

        let target = try scratch.store()
        let report = try HistoryPorter(store: target).importDocument(doc, baseURL: scratch.dir)
        #expect(report.invalid == 0)
        let imported = try #require(try target.recent(limit: 20).first { $0.contentType == .image })
        #expect(target.primaryData(for: imported) == png)

        // Without the side files the image cannot be imported, and that is reported.
        let orphaned = try scratch.store()
        let bad = try HistoryPorter(store: orphaned).importDocument(doc, baseURL: scratch.dir.appendingPathComponent("elsewhere"))
        #expect(bad.invalid == 1)
        #expect(bad.imported == doc.items.count - 1)
    }

    @Test func exportImagesAsFiles() throws {
        let (source, ids, png) = try populated()
        try source.addImage(TestImages.png(red: 0, green: 1, blue: 0))
        let dir = scratch.dir.appendingPathComponent("images")
        #expect(try HistoryPorter(store: source).exportImages(to: dir) == 2)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        #expect(files.count == 2)
        #expect(files.allSatisfy { $0.pathExtension == "png" })
        #expect(files.contains { (try? Data(contentsOf: $0)) == png })
        let one = scratch.dir.appendingPathComponent("one")
        #expect(try HistoryPorter(store: source).exportImages(to: one, itemIDs: [ids["image"]!]) == 1)
    }

    @Test func importingTwiceNeverDuplicatesOrOverwrites() throws {
        let (source, ids, _) = try populated()
        let url = scratch.dir.appendingPathComponent("again.json")
        let porter = HistoryPorter(store: source)
        try porter.export(to: url, options: ExportOptions(excludeSensitive: false))
        let doc = try porter.read(url)

        // Change local state after exporting: the import must not revert it.
        try source.setFavorite(false, ids: [ids["text"]!])
        try source.removeTag("work", from: [ids["text"]!])
        let report = try porter.importDocument(doc)
        #expect(report.imported == 0)
        #expect(report.duplicates == 6)
        #expect(report.rulesImported == 0)
        #expect(report.collectionsCreated == 0 && report.tagsCreated == 0)
        #expect(source.count() == 6)
        #expect(try source.item(id: ids["text"]!)?.isFavorite == false)
        #expect(try source.tagNames(for: ids["text"]!).isEmpty)
        #expect(try source.rules().count == 1)
        #expect(report.summary.contains("6 already present"))
    }

    @Test func rejectsFilesThatAreNotExports() throws {
        let porter = HistoryPorter(store: try scratch.store())
        let garbage = scratch.dir.appendingPathComponent("garbage.json")
        try Data("this is not json".utf8).write(to: garbage)
        #expect(throws: PortabilityError.notClipVaultExport) { try porter.read(garbage) }

        let other = scratch.dir.appendingPathComponent("other.json")
        try Data(#"{"format":"something-else","version":1,"items":[]}"#.utf8).write(to: other)
        #expect(throws: PortabilityError.notClipVaultExport) { try porter.read(other) }

        let array = scratch.dir.appendingPathComponent("array.json")
        try Data("[1,2,3]".utf8).write(to: array)
        #expect(throws: PortabilityError.notClipVaultExport) { try porter.read(array) }

        let future = scratch.dir.appendingPathComponent("future.json")
        try Data(#"{"format":"clipvault-export","version":99,"items":[]}"#.utf8).write(to: future)
        #expect(throws: PortabilityError.unsupportedVersion(99)) { try porter.read(future) }

        let truncated = scratch.dir.appendingPathComponent("truncated.json")
        try Data(#"{"format":"clipvault-export","version":1}"#.utf8).write(to: truncated)
        #expect(throws: PortabilityError.self) { try porter.read(truncated) }

        #expect(throws: PortabilityError.self) { try porter.read(scratch.dir.appendingPathComponent("missing.json")) }
    }

    @Test func invalidItemsAreCountedAndValidOnesStillImport() throws {
        let store = try scratch.store()
        func item(_ type: String, _ text: String, reps: [ExportDocument.Representation] = []) -> ExportDocument.Item {
            ExportDocument.Item(contentType: type, text: text, contentHash: "untrusted", sourceApplication: nil,
                                sourceBundleIdentifier: nil, createdAt: Date(), lastUsedAt: Date(), copyCount: nil,
                                isFavorite: false, isPinned: false, isSensitive: nil, language: nil, metadata: nil,
                                primaryType: nil, tags: ["imported"], collections: [], representations: reps)
        }
        let doc = ExportDocument(format: ExportDocument.formatName, version: 1, exportedAt: Date(), application: "ClipVault",
                                 items: [
                                    item("text", "a valid entry"),
                                    item("hologram", "unknown type"),
                                    item("image", ""),
                                    item("image", "", reps: [.init(type: PasteboardTypes.png, base64: "%%% not base64 %%%", file: nil)]),
                                    item("image", "", reps: [.init(type: PasteboardTypes.png, base64: nil, file: "../../etc/passwd")]),
                                    item("text", ""),
                                    item("text", "a valid entry"),
                                 ], collections: ["  "], tags: ["#"], rules: nil)
        let report = try HistoryPorter(store: store).importDocument(doc, baseURL: scratch.dir)
        #expect(report.imported == 1)
        #expect(report.invalid == 5)
        #expect(report.duplicates == 1)
        #expect(report.problems.count == 5)
        #expect(store.count() == 1)
        let imported = try #require(try store.recent(limit: 1).first)
        #expect(imported.contentHash == Hashing.sha256Hex("text:a valid entry"), "hash is recomputed, not trusted")
        #expect(try store.tagNames(for: imported.id) == ["imported"])
        #expect(try store.collections().isEmpty)
    }
}

@Suite("Backup and restore")
struct BackupTests {
    let scratch = Scratch()

    @Test func createValidateAndRestore() throws {
        let store = try scratch.diskStore()
        let png = TestImages.png()
        let original = try store.add("original entry")
        let image = try store.addImage(png)
        try store.addTag("keep", to: [original.id])

        let backupURL = scratch.dir.appendingPathComponent("Snapshot.\(BackupManager.fileExtension)")
        let manager = BackupManager(store: store)
        let manifest = try manager.createBackup(at: backupURL)
        #expect(manifest.itemCount == 2)
        #expect(manifest.encrypted == false)
        #expect(manifest.schemaVersion == Schema.latestVersion)
        let validated = try BackupManager.validate(backupURL)
        #expect(validated.itemCount == manifest.itemCount && validated.schemaVersion == manifest.schemaVersion)
        #expect(validated.format == BackupManager.formatName && validated.encrypted == manifest.encrypted)
        // The manifest stores whole seconds (ISO 8601).
        #expect(abs(validated.createdAt.timeIntervalSince(manifest.createdAt)) < 1)
        #expect(FileManager.default.fileExists(atPath: backupURL.appendingPathComponent("clipvault.sqlite").path))

        // Diverge from the backup.
        try store.delete(ids: [original.id, image.id])
        let later = try store.add("added after the backup")
        #expect(store.blobs.allHashes().isEmpty)

        let safety = try manager.restore(from: backupURL)
        #expect(store.count() == 2)
        #expect(try store.item(id: later.id)?.text != "added after the backup")
        let restored = try #require(try store.item(hash: original.contentHash))
        #expect(restored.text == "original entry")
        #expect(try store.tagNames(for: restored.id) == ["keep"])
        let restoredImage = try #require(try store.recent(limit: 10).first { $0.contentType == .image })
        #expect(store.primaryData(for: restoredImage) == png)
        #expect(try SearchEngine(store: store).search(SearchQuery(parsing: "original")).count == 1)
        #expect(store.db.integrityProblems() == nil)

        // The pre-restore state was saved and is itself a valid backup.
        let safetyManifest = try BackupManager.validate(safety)
        #expect(safetyManifest.itemCount == 1)
        #expect(safety.pathExtension == BackupManager.fileExtension)

        // The store is fully usable afterwards.
        let fresh = try store.add("written after restore")
        try store.delete(ids: [fresh.id])
        #expect(store.count() == 2)
    }

    @Test func backupOverwritesExistingFolder() throws {
        let store = try scratch.diskStore()
        try store.add("one")
        let url = scratch.dir.appendingPathComponent("b.clipvaultbackup")
        let manager = BackupManager(store: store)
        try manager.createBackup(at: url)
        try store.add("two")
        #expect(try manager.createBackup(at: url).itemCount == 2)
    }

    @Test func invalidBackupsAreRejectedAndLeaveDataAlone() throws {
        let store = try scratch.diskStore()
        try store.add("precious")
        let manager = BackupManager(store: store)

        let missing = scratch.dir.appendingPathComponent("nope.clipvaultbackup")
        #expect(throws: PortabilityError.self) { try BackupManager.validate(missing) }

        let good = scratch.dir.appendingPathComponent("good.clipvaultbackup")
        try manager.createBackup(at: good)

        // Corrupt database file.
        let corrupt = scratch.dir.appendingPathComponent("corrupt.clipvaultbackup")
        try FileManager.default.copyItem(at: good, to: corrupt)
        try Data(repeating: 0x41, count: 8192).write(to: corrupt.appendingPathComponent("clipvault.sqlite"))
        #expect(throws: PortabilityError.self) { try BackupManager.validate(corrupt) }
        #expect(throws: PortabilityError.self) { try manager.restore(from: corrupt) }

        // Missing database file.
        let noDB = scratch.dir.appendingPathComponent("nodb.clipvaultbackup")
        try FileManager.default.copyItem(at: good, to: noDB)
        try FileManager.default.removeItem(at: noDB.appendingPathComponent("clipvault.sqlite"))
        #expect(throws: PortabilityError.self) { try BackupManager.validate(noDB) }

        // Wrong format marker and a too-new schema.
        for (name, edit) in [("format", #""format" : "clipvault-backup""#), ("schema", #""schemaVersion" : \#(Schema.latestVersion)"#)] {
            let bad = scratch.dir.appendingPathComponent("\(name).clipvaultbackup")
            try FileManager.default.copyItem(at: good, to: bad)
            let manifestURL = bad.appendingPathComponent("manifest.json")
            var text = try String(contentsOf: manifestURL, encoding: .utf8)
            #expect(text.contains(edit), "manifest layout changed; update this test")
            text = text.replacingOccurrences(of: edit, with: name == "format" ? #""format" : "other""# : #""schemaVersion" : 999"#)
            try text.write(to: manifestURL, atomically: true, encoding: .utf8)
            #expect(throws: PortabilityError.self) { try BackupManager.validate(bad) }
        }

        #expect(store.count() == 1)
        #expect(try store.recent(limit: 1).first?.text == "precious")
    }

    @Test func inMemoryStoreCannotBeRestoredInto() throws {
        let disk = try scratch.diskStore()
        try disk.add("x")
        let url = scratch.dir.appendingPathComponent("m.clipvaultbackup")
        try BackupManager(store: disk).createBackup(at: url)
        let memory = try scratch.store()
        #expect(throws: PortabilityError.self) { try BackupManager(store: memory).restore(from: url) }
    }
}

@Suite("Encryption")
struct EncryptionTests {
    let scratch = Scratch()

    @Test func cipherRoundTrip() throws {
        let cipher = Cipher(keyData: Cipher.generateKeyData())
        let data = Data("binary \u{0} payload".utf8)
        let sealed = try cipher.seal(data)
        #expect(Cipher.isSealed(sealed))
        #expect(!Cipher.isSealed(data))
        #expect(sealed != data)
        #expect(try cipher.open(sealed) == data)
        // Nonces differ, so sealing twice gives different ciphertext.
        #expect(try cipher.seal(data) != sealed)

        let text = "héllo secret ✓"
        let sealedText = try cipher.seal(text: text)
        #expect(Cipher.isSealed(text: sealedText))
        #expect(!sealedText.contains("secret"))
        #expect(try cipher.open(text: sealedText) == text)
        #expect(try cipher.open(text: try cipher.seal(text: "")) == "")
        #expect(Cipher.generateKeyData().count == 32)
    }

    @Test func wrongKeyAndTamperingFail() throws {
        let a = Cipher(keyData: Cipher.generateKeyData()), b = Cipher(keyData: Cipher.generateKeyData())
        let sealed = try a.seal(Data("payload".utf8))
        #expect(throws: CryptoError.self) { try b.open(sealed) }
        var tampered = sealed
        tampered[tampered.count - 1] ^= 0xFF
        #expect(throws: CryptoError.self) { try a.open(tampered) }
        #expect(throws: CryptoError.self) { try a.open(Data("plain".utf8)) }
        #expect(throws: CryptoError.self) { try a.open(Cipher.blobMagic) }

        let sealedText = try a.seal(text: "payload")
        #expect(throws: CryptoError.self) { try b.open(text: sealedText) }
        #expect(throws: CryptoError.self) { try a.open(text: "not sealed") }
        #expect(throws: CryptoError.self) { try a.open(text: Cipher.textPrefix + "!!!") }
        var chars = Array(sealedText)
        chars[chars.count - 3] = chars[chars.count - 3] == "A" ? "B" : "A"
        #expect(throws: CryptoError.self) { try a.open(text: String(chars)) }
    }

    @Test func enableSealsExistingAndNewContent() throws {
        let store = try scratch.store()
        let keys = InMemoryKeyStore()
        let manager = EncryptionManager(store: store, keyStore: keys)
        let png = TestImages.png()
        let text = try store.add("top secret launch plans", app: "Notes")
        let image = try store.addImage(png)
        #expect(!manager.isEnabled)

        try manager.enable()
        #expect(manager.isEnabled)
        #expect(try keys.loadKey()?.count == 32)
        #expect(store.cipher != nil)

        // At rest: nothing readable.
        let raw = try store.rawText(id: text.id)
        #expect(raw.hasPrefix(Cipher.textPrefix))
        #expect(!raw.contains("secret"))
        #expect(try store.db.scalarInt("SELECT COUNT(*) FROM clipboard_items WHERE is_encrypted = 0") == 0)
        #expect(try store.ftsCount() == 0, "no plaintext index while encrypted")
        let blobBytes = try Data(contentsOf: store.blobs.url(for: image.storagePath!))
        #expect(Cipher.isSealed(blobBytes))
        #expect(blobBytes != png)

        // Through the API: transparent.
        #expect(try store.item(id: text.id)?.text == "top secret launch plans")
        #expect(try store.fullText(id: text.id) == "top secret launch plans")
        #expect(store.primaryData(for: image) == png)

        // New content written while encrypted is sealed too.
        let later = try store.add("added while encrypted")
        #expect(try store.rawText(id: later.id).hasPrefix(Cipher.textPrefix))
        #expect(try store.ftsCount() == 0)
        let png2 = TestImages.png(red: 0, green: 0, blue: 1)
        let image2 = try store.addImage(png2)
        #expect(Cipher.isSealed(try Data(contentsOf: store.blobs.url(for: image2.storagePath!))))
        #expect(store.primaryData(for: image2) == png2)

        // Dedup still works on plaintext identity.
        #expect(try store.add("added while encrypted").id == later.id)
        #expect(try store.addImage(png).id == image.id)
        // enable() twice is harmless.
        try manager.enable()
        #expect(try store.fullText(id: text.id) == "top secret launch plans")
    }

    @Test func searchWorksWhileEncrypted() throws {
        let store = try scratch.store()
        let manager = EncryptionManager(store: store, keyStore: InMemoryKeyStore())
        let a = try store.add("top secret launch plans", app: "Notes", date: Date().addingTimeInterval(-10))
        let b = try store.add("grocery list: milk", type: .text, app: "Terminal", date: Date().addingTimeInterval(-5))
        _ = try store.add("https://example.com/launch", type: .url, date: Date().addingTimeInterval(-1))
        try manager.enable()
        let engine = SearchEngine(store: store, fuzzyEnabled: false)
        #expect(try engine.search(SearchQuery(parsing: "SECRET")).map(\.id) == [a.id])
        #expect(try engine.search(SearchQuery(parsing: "launch")).count == 2)
        #expect(try engine.search(SearchQuery(parsing: "launch type:text")).map(\.id) == [a.id])
        #expect(try engine.search(SearchQuery(parsing: "mi")).map(\.id) == [b.id])
        #expect(try engine.search(SearchQuery(parsing: "terminal")).map(\.id) == [b.id])
        #expect(try engine.search(SearchQuery(parsing: "nothinglikethis")).isEmpty)
        #expect(try engine.search(SearchQuery(parsing: "launch"), limit: 1).count == 1)
        #expect(try engine.search(SearchQuery(parsing: "launch"), limit: 1, offset: 1).map(\.id) == [a.id])
        #expect(try engine.search(SearchQuery()).count == 3)
        let fuzzy = SearchEngine(store: store, fuzzyEnabled: true)
        #expect(try fuzzy.search(SearchQuery(parsing: "grcrylst")).map(\.id) == [b.id])
    }

    @Test func disableRestoresPlaintextAndIndex() throws {
        let store = try scratch.store()
        let keys = InMemoryKeyStore()
        let manager = EncryptionManager(store: store, keyStore: keys)
        let png = TestImages.png()
        let text = try store.add("top secret launch plans")
        let image = try store.addImage(png)
        try manager.enable()
        let during = try store.add("captured while encrypted")
        try manager.disable()

        #expect(!manager.isEnabled)
        #expect(store.cipher == nil)
        #expect(try keys.loadKey() == nil)
        #expect(try store.rawText(id: text.id) == "top secret launch plans")
        #expect(try store.rawText(id: during.id) == "captured while encrypted")
        #expect(try store.db.scalarInt("SELECT COUNT(*) FROM clipboard_items WHERE is_encrypted = 1") == 0)
        #expect(try Data(contentsOf: store.blobs.url(for: image.storagePath!)) == png)
        #expect(try store.ftsCount() == 3)
        let engine = SearchEngine(store: store, fuzzyEnabled: false)
        #expect(try engine.search(SearchQuery(parsing: "launch")).map(\.id) == [text.id])
        #expect(try engine.search(SearchQuery(parsing: "captured")).map(\.id) == [during.id])
        try manager.disable()   // idempotent
    }

    @Test func unlockAtLaunch() throws {
        let store = try scratch.diskStore()
        let keys = InMemoryKeyStore()
        let item = try store.add("survives restart encrypted")
        try EncryptionManager(store: store, keyStore: keys).enable()
        store.db.close()

        // "Relaunch": a fresh store over the same files has no cipher until unlocked.
        let reopened = try scratch.diskStore()
        #expect(try reopened.item(id: item.id)?.text == ItemStore.unreadableText)
        let manager = EncryptionManager(store: reopened, keyStore: keys)
        #expect(manager.isEnabled)
        try manager.unlockIfNeeded()
        #expect(try reopened.item(id: item.id)?.text == "survives restart encrypted")

        // With the key gone, unlocking fails loudly and nothing is decrypted or destroyed.
        let locked = EncryptionManager(store: reopened, keyStore: InMemoryKeyStore())
        reopened.cipher = nil
        #expect(throws: CryptoError.self) { try locked.unlockIfNeeded() }
        #expect(reopened.count() == 1)
        #expect(try reopened.rawText(id: item.id).hasPrefix(Cipher.textPrefix))
        // Disabling without the key must fail rather than corrupt data.
        #expect(throws: (any Error).self) { try locked.disable() }
        #expect(try reopened.rawText(id: item.id).hasPrefix(Cipher.textPrefix))
    }

    @Test func unlockOnPlainStoreIsANoOp() throws {
        let store = try scratch.store()
        try EncryptionManager(store: store, keyStore: InMemoryKeyStore()).unlockIfNeeded()
        #expect(store.cipher == nil)
    }

    @Test func encryptedBackupRecordsItsState() throws {
        let store = try scratch.diskStore()
        try store.add("encrypted then backed up")
        try EncryptionManager(store: store, keyStore: InMemoryKeyStore()).enable()
        let url = scratch.dir.appendingPathComponent("enc.clipvaultbackup")
        #expect(try BackupManager(store: store).createBackup(at: url).encrypted)
        let rawDB = try Data(contentsOf: url.appendingPathComponent("clipvault.sqlite"))
        #expect(rawDB.range(of: Data("encrypted then backed up".utf8)) == nil, "backup of an encrypted store holds no plaintext")
    }

    @Test func keychainStoreRoundTrip() throws {
        // Uses a throwaway service name; skipped quietly where no keychain is available (CI sandboxes).
        let keychain = KeychainKeyStore(service: "com.clipvault.tests.\(UUID().uuidString)", account: "test")
        let key = Cipher.generateKeyData()
        do { try keychain.saveKey(key) } catch { return }
        defer { try? keychain.deleteKey() }
        #expect(try keychain.loadKey() == key)
        try keychain.deleteKey()
        #expect(try keychain.loadKey() == nil)
    }
}
