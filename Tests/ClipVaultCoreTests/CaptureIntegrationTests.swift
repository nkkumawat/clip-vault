import Foundation
import Testing
@testable import ClipVaultCore

/// End-to-end: FakePasteboard → ClipboardMonitor → CaptureService → ItemStore.
@Suite("Clipboard capture pipeline")
struct CaptureIntegrationTests {
    final class Rig {
        let scratch = Scratch()
        let store: ItemStore
        let pasteboard = FakePasteboard()
        let service: CaptureService
        var monitor: ClipboardMonitor!
        var outcomes: [CaptureOutcome] = []
        var source: SourceApplication? = SourceApplication(name: "Notes", bundleIdentifier: "com.apple.Notes")
        var notifications: [(String, String)] = []
        var settings: AppSettings { scratch.settings }

        init() throws {
            store = try scratch.store()
            service = CaptureService(store: store, settings: scratch.settings)
            service.onNotification = { [unowned self] in self.notifications.append(($0, $1)) }
            monitor = ClipboardMonitor(pasteboard: pasteboard) { [unowned self] snapshot in
                self.outcomes.append(self.service.process(snapshot, source: self.source))
            }
        }

        @discardableResult
        func copy(_ string: String? = nil, reps: [PasteboardRepresentation] = [], files: [URL] = [], extraTypes: [String] = []) -> CaptureOutcome? {
            let before = outcomes.count
            pasteboard.simulateCopy(string: string, representations: reps, fileURLs: files, extraTypes: extraTypes)
            monitor.poll()
            return outcomes.count > before ? outcomes.last : nil
        }
    }

    @Test func copyIsStoredOnce() throws {
        let rig = try Rig()
        let outcome = try #require(rig.copy("hello clipboard world"))
        #expect(outcome.isNew == true)
        let item = try #require(outcome.item)
        #expect(item.text == "hello clipboard world")
        #expect(item.contentType == .text)
        #expect(item.sourceApplication == "Notes")
        #expect(item.sourceBundleIdentifier == "com.apple.Notes")
        #expect(rig.store.count() == 1)
        // Polling again without a change does nothing.
        rig.monitor.poll(); rig.monitor.poll()
        #expect(rig.outcomes.count == 1)
    }

    @Test func contentPresentBeforeMonitoringIsNotCaptured() throws {
        let scratch = Scratch()
        let store = try scratch.store()
        let pb = FakePasteboard()
        pb.simulateCopy(string: "already here")
        var calls = 0
        let monitor = ClipboardMonitor(pasteboard: pb) { _ in calls += 1 }
        monitor.poll()
        #expect(calls == 0)
        #expect(store.count() == 0)
    }

    @Test func everySupportedTypeIsCaptured() throws {
        let rig = try Rig()
        rig.copy("plain words here")
        rig.copy("rich words here", reps: [.init(type: PasteboardTypes.rtf, data: Fixtures.data("sample.rtf"))])
        rig.copy("html words here", reps: [.init(type: PasteboardTypes.html, data: Fixtures.data("sample.html"))])
        rig.copy("https://example.com/page")
        rig.copy("#336699")
        rig.copy(Fixtures.code("swift"))
        rig.copy(reps: [.init(type: PasteboardTypes.png, data: TestImages.png())])
        rig.copy(files: [URL(fileURLWithPath: "/tmp/a.txt")])
        rig.copy(reps: [.init(type: PasteboardTypes.pdf, data: TestImages.pdf())])
        rig.copy(reps: [.init(type: "com.example.custom", data: Data([9, 9]))])
        #expect(rig.store.countsByType() == [.text: 1, .richText: 1, .html: 1, .url: 1, .color: 1, .code: 1, .image: 1, .file: 1, .pdf: 1, .other: 1])
        #expect(rig.outcomes.allSatisfy { $0.isNew == true })
    }

    @Test func recopyingMovesExistingEntryToTop() throws {
        let rig = try Rig()
        let first = try #require(rig.copy("first entry")?.item)
        rig.copy("second entry")
        let again = try #require(rig.copy("first entry"))
        #expect(again.isNew == false)
        #expect(again.item?.id == first.id)
        #expect(again.item?.copyCount == 2)
        #expect(rig.store.count() == 2)
        #expect(try rig.store.recent(limit: 1).first?.id == first.id)
    }

    // MARK: Loop prevention

    @Test func ownWriteIgnoredByChangeCount() throws {
        let rig = try Rig()
        let count = rig.pasteboard.write(PasteboardContent(string: "written by us"))
        rig.monitor.ignore(changeCount: count)
        rig.monitor.poll()
        #expect(rig.outcomes.isEmpty)
        #expect(rig.store.count() == 0)
    }

    @Test func ownWriteIgnoredByMarkerEvenWithoutChangeCount() throws {
        let rig = try Rig()
        rig.pasteboard.write(PasteboardContent(string: "written by us"))
        rig.monitor.poll()
        #expect(rig.outcomes.count == 1)
        #expect(rig.outcomes.first?.skipReason == .internalWrite)
        #expect(rig.store.count() == 0)
    }

    @Test func writingAnItemBackNeverLoops() throws {
        let rig = try Rig()
        let item = try #require(rig.copy("round trip", reps: [.init(type: PasteboardTypes.rtf, data: Fixtures.data("sample.rtf"))])?.item)
        for i in 0..<25 {
            let content = try PasteboardContentBuilder.content(for: item, store: rig.store)
            let count = rig.pasteboard.write(content)
            // Alternate between the two protection layers.
            if i % 2 == 0 { rig.monitor.ignore(changeCount: count) }
            rig.monitor.poll()
            rig.monitor.poll()
        }
        #expect(rig.store.count() == 1)
        #expect(try rig.store.item(id: item.id)?.copyCount == 1)
        #expect(rig.outcomes.dropFirst().allSatisfy { $0.skipReason == .internalWrite })
        // A genuine external copy afterwards is still captured.
        #expect(rig.copy("external after loop")?.isNew == true)
    }

    // MARK: Privacy

    @Test func concealedContentIsSkipped() throws {
        let rig = try Rig()
        #expect(rig.copy("p@ssw0rd from manager", extraTypes: [PasteboardTypes.concealed])?.skipReason == .concealed)
        #expect(rig.copy("transient", extraTypes: [PasteboardTypes.transient])?.skipReason == .concealed)
        #expect(rig.store.count() == 0)
    }

    @Test func excludedApplicationIsSkipped() throws {
        let rig = try Rig()
        rig.source = SourceApplication(name: "Bitwarden", bundleIdentifier: "com.bitwarden.desktop")
        #expect(rig.copy("anything at all")?.skipReason == .excludedApplication)
        rig.source = SourceApplication(name: "Custom", bundleIdentifier: "com.example.Bank")
        #expect(rig.copy("bank things")?.isNew == true)
        rig.settings.excludedBundleIdentifiers = ["COM.EXAMPLE.BANK"]
        #expect(rig.copy("more bank things")?.skipReason == .excludedApplication)
        #expect(rig.store.count() == 1)
    }

    @Test func excludedPatternIsSkipped() throws {
        let rig = try Rig()
        rig.settings.excludedPatterns = ["^SECRET-\\d+", "(unbalanced"]
        #expect(rig.copy("SECRET-12345")?.skipReason == .excludedPattern)
        #expect(rig.copy("not secret 12345")?.isNew == true)
    }

    @Test func pausedMonitoringSkips() throws {
        let rig = try Rig()
        rig.settings.monitoringPaused = true
        #expect(rig.copy("while paused")?.skipReason == .paused)
        rig.settings.monitoringPaused = false
        #expect(rig.copy("after resume")?.isNew == true)
        #expect(rig.store.count() == 1)
    }

    @Test func emptyCopyIsSkippedNotStored() throws {
        let rig = try Rig()
        guard case .nothing = rig.copy("   \n")?.skipReason else { Issue.record("expected .nothing"); return }
        #expect(rig.store.count() == 0)
    }

    // MARK: Sensitive data

    @Test func sensitiveExpire() throws {
        let rig = try Rig()
        let before = Date()
        let item = try #require(rig.copy("aws key \(FakeSecrets.aws)")?.item)
        #expect(item.isSensitive)
        #expect(item.metadata.sensitiveKinds == ["apiKey"])
        let expiry = try #require(item.expiresAt)
        #expect(abs(expiry.timeIntervalSince(before) - 600) < 5)
        // Not yet due.
        #expect(try rig.store.cleanup(maxItems: 0, retentionDays: 0, now: before.addingTimeInterval(300)) == 0)
        #expect(try rig.store.cleanup(maxItems: 0, retentionDays: 0, now: before.addingTimeInterval(700)) == 1)
        #expect(rig.store.count() == 0)
    }

    @Test func sensitiveExpiryIsConfigurable() throws {
        let rig = try Rig()
        rig.settings.sensitiveExpiryMinutes = 1
        let before = Date()
        let expiry = try #require(rig.copy(FakeSecrets.jwt)?.item?.expiresAt)
        #expect(abs(expiry.timeIntervalSince(before) - 60) < 5)
    }

    @Test func sensitiveFlagOnly() throws {
        let rig = try Rig()
        rig.settings.sensitiveAction = .flagOnly
        let item = try #require(rig.copy(FakeSecrets.github)?.item)
        #expect(item.isSensitive)
        #expect(item.expiresAt == nil)
    }

    @Test func sensitiveSkip() throws {
        let rig = try Rig()
        rig.settings.sensitiveAction = .skip
        #expect(rig.copy(FakeSecrets.privateKey)?.skipReason == .sensitive)
        #expect(rig.store.count() == 0)
    }

    @Test func passwordGuessIsFlaggedButNeverDroppedOrExpired() throws {
        let rig = try Rig()
        let password = "Tr0ub4dor&3xY!"
        let flagged = try #require(rig.copy(password)?.item)
        #expect(flagged.isSensitive)
        #expect(flagged.metadata.sensitiveKinds == ["password"])
        #expect(flagged.expiresAt == nil, "a low-confidence guess must not silently delete history")

        rig.settings.sensitiveAction = .skip
        #expect(rig.copy("An0ther&Pa55w!rd")?.isNew == true, "a low-confidence guess alone is not dropped")

        rig.settings.detectPasswords = false
        #expect(rig.copy("Th1rd&Pa55w!rdX")?.item?.isSensitive == false)
    }

    @Test func sensitiveDetectionCanBeDisabled() throws {
        let rig = try Rig()
        rig.settings.sensitiveDetection = false
        let item = try #require(rig.copy(FakeSecrets.stripe)?.item)
        #expect(!item.isSensitive)
        #expect(item.expiresAt == nil)
    }

    // MARK: Rules

    @Test func ruleAddsTagCollectionAndFavorite() throws {
        let rig = try Rig()
        try rig.store.save(rule: AutomationRule(name: "terminal", conditions: [RuleCondition(.sourceApp, "Terminal")],
                                                actions: [RuleAction(.addTag, "development"), RuleAction(.markFavorite)]))
        try rig.store.save(rule: AutomationRule(name: "links", conditions: [RuleCondition(.contentType, "url")],
                                                actions: [RuleAction(.addToCollection, "Links")]))
        rig.source = SourceApplication(name: "Terminal", bundleIdentifier: "com.apple.Terminal")
        let cmd = try #require(rig.copy("make the build and run it")?.item)
        #expect(try rig.store.tagNames(for: cmd.id) == ["development"])
        #expect(cmd.isFavorite)
        #expect(try rig.store.collectionNames(for: cmd.id).isEmpty)

        rig.source = SourceApplication(name: "Safari", bundleIdentifier: "com.apple.Safari")
        let link = try #require(rig.copy("https://example.com/docs")?.item)
        #expect(try rig.store.collectionNames(for: link.id) == ["Links"])
        #expect(try rig.store.tagNames(for: link.id).isEmpty)
        #expect(!link.isFavorite)
    }

    @Test func rulePinCancelsSensitiveExpiry() throws {
        let rig = try Rig()
        try rig.store.save(rule: AutomationRule(name: "pin secrets", conditions: [RuleCondition(.isSensitive)], actions: [RuleAction(.pin)]))
        let item = try #require(rig.copy(FakeSecrets.slack)?.item)
        #expect(item.isPinned)
        #expect(item.isSensitive)
        #expect(item.expiresAt == nil)
    }

    @Test func ruleIgnoreSkipsCapture() throws {
        let rig = try Rig()
        try rig.store.save(rule: AutomationRule(name: "no drafts", conditions: [RuleCondition(.containsText, "DRAFT")], actions: [RuleAction(.ignore)]))
        #expect(rig.copy("this is a draft document")?.skipReason == .rule("no drafts"))
        #expect(rig.store.count() == 0)
        #expect(rig.copy("this is final")?.isNew == true)
    }

    @Test func ruleTransformCreatesDerivedEntryAndKeepsOriginal() throws {
        let rig = try Rig()
        try rig.store.save(rule: AutomationRule(name: "upper", conditions: [RuleCondition(.containsText, "shout")],
                                                actions: [RuleAction(.transform, TextTransform.uppercase.rawValue)]))
        let outcome = try #require(rig.copy("please shout this"))
        let original = try #require(outcome.item)
        #expect(original.text == "please shout this")
        #expect(try rig.store.fullText(id: original.id) == "please shout this")
        #expect(outcome.derived.count == 1)
        let derived = try #require(outcome.derived.first)
        #expect(derived.id != original.id)
        #expect(derived.text == "PLEASE SHOUT THIS")
        #expect(derived.metadata.derivedFrom == original.id)
        #expect(derived.metadata.derivedBy == "uppercase")
        #expect(rig.store.count() == 2)
        // Copying the same thing again does not pile up more derived entries.
        let again = try #require(rig.copy("please shout this"))
        #expect(again.isNew == false)
        #expect(again.derived.isEmpty)
        #expect(rig.store.count() == 2)
    }

    @Test func ruleNotification() throws {
        let rig = try Rig()
        try rig.store.save(rule: AutomationRule(name: "notify", conditions: [RuleCondition(.containsText, "deploy")],
                                                actions: [RuleAction(.notify, "Deploy command copied")]))
        rig.copy("deploy to production now")
        #expect(rig.notifications.count == 1)
        #expect(rig.notifications.first?.0 == "Deploy command copied")
        #expect(rig.notifications.first?.1.contains("deploy to production") == false, "body never contains clipboard content")
        rig.settings.notificationsEnabled = false
        rig.copy("deploy again somewhere")
        #expect(rig.notifications.count == 1)
    }

    @Test func rulesCanBeDisabledGlobally() throws {
        let rig = try Rig()
        try rig.store.save(rule: AutomationRule(name: "block", conditions: [RuleCondition(.containsText, "blocked")], actions: [RuleAction(.ignore)]))
        rig.settings.rulesEnabled = false
        #expect(rig.copy("blocked content here")?.isNew == true)
    }

    // MARK: Limits

    @Test func historyLimitIsEnforcedOnCapture() throws {
        let rig = try Rig()
        rig.settings.historyLimit = 100
        for i in 0..<105 { rig.copy("entry number \(i) of many") }
        #expect(rig.store.count() == 100)
        #expect(try rig.store.recent(limit: 1).first?.text == "entry number 104 of many")
        #expect(try rig.store.item(hash: Hashing.sha256Hex("text:entry number 0 of many")) == nil)

        rig.settings.automaticCleanup = false
        rig.copy("one more without cleanup")
        #expect(rig.store.count() == 101)
    }

    @Test func oversizedRepresentationsAreDropped() throws {
        let rig = try Rig()
        rig.monitor.maxBytesPerType = 64
        let big = Data(repeating: 7, count: 1000)
        let item = try #require(rig.copy("text with a huge attachment", reps: [.init(type: PasteboardTypes.rtf, data: big)])?.item)
        #expect(try rig.store.representations(itemID: item.id).isEmpty)
        #expect(item.text == "text with a huge attachment")
        guard case .nothing = rig.copy(reps: [.init(type: PasteboardTypes.png, data: big)])?.skipReason else {
            Issue.record("expected oversized image to be skipped"); return
        }
    }

    // MARK: Monitor mechanics

    @Test func monitorStartStop() throws {
        let pb = FakePasteboard()
        var calls = 0
        let monitor = ClipboardMonitor(pasteboard: pb, interval: 0.25) { _ in calls += 1 }
        #expect(!monitor.isRunning)
        monitor.start()
        #expect(monitor.isRunning)
        pb.simulateCopy(string: "copied while running")
        monitor.poll()
        #expect(calls == 1)
        monitor.stop()
        #expect(!monitor.isRunning)
        // Copies made while stopped are skipped when monitoring resumes.
        pb.simulateCopy(string: "copied while stopped")
        monitor.start()
        monitor.poll()
        #expect(calls == 1)
        monitor.stop()
    }
}

@Suite("Pasteboard content builder")
struct PasteboardContentBuilderTests {
    let scratch = Scratch()

    @Test func richTextRoundTrip() throws {
        let store = try scratch.store()
        let rtf = Fixtures.data("sample.rtf"), html = Fixtures.data("sample.html")
        let item = try store.insert(ItemDraft(contentType: .richText, text: "Hello bold world", contentHash: "h",
                                              representations: [.init(type: PasteboardTypes.rtf, data: rtf), .init(type: PasteboardTypes.html, data: html)])).item
        let full = try PasteboardContentBuilder.content(for: item, store: store)
        #expect(full.string == "Hello bold world")
        #expect(full.representations == [.init(type: PasteboardTypes.rtf, data: rtf), .init(type: PasteboardTypes.html, data: html)])
        #expect(full.fileURLs.isEmpty)

        let plain = try PasteboardContentBuilder.content(for: item, store: store, plainTextOnly: true)
        #expect(plain.string == "Hello bold world")
        #expect(plain.representations.isEmpty)
    }

    @Test func longTextIsWrittenInFull() throws {
        let store = try scratch.store()
        let long = String(repeating: "0123456789", count: 2000)
        let item = try store.add(long)
        #expect(item.isTextTruncated)
        #expect(try PasteboardContentBuilder.content(for: item, store: store).string == long)
    }

    @Test func imageAndFile() throws {
        let store = try scratch.store()
        let png = TestImages.png()
        let image = try store.addImage(png)
        let imageContent = try PasteboardContentBuilder.content(for: image, store: store)
        #expect(imageContent.string == nil)
        #expect(imageContent.representations == [.init(type: PasteboardTypes.png, data: png)])

        var meta = ItemMetadata(); meta.filePaths = ["/tmp/a.txt", "/tmp/b.txt"]
        let file = try store.insert(ItemDraft(contentType: .file, text: "/tmp/a.txt\n/tmp/b.txt", contentHash: "f", metadata: meta)).item
        let fileContent = try PasteboardContentBuilder.content(for: file, store: store)
        #expect(fileContent.fileURLs.map(\.path) == ["/tmp/a.txt", "/tmp/b.txt"])
        #expect(fileContent.string == nil)
        let asText = try PasteboardContentBuilder.content(for: file, store: store, plainTextOnly: true)
        #expect(asText.string == "/tmp/a.txt\n/tmp/b.txt")
        #expect(asText.fileURLs.isEmpty)
    }

    @Test func fakePasteboardRecordsWrites() throws {
        let pb = FakePasteboard()
        let before = pb.changeCount
        let count = pb.write(PasteboardContent(string: "x", representations: [.init(type: PasteboardTypes.rtf, data: Data([1]))]))
        #expect(count == before + 1)
        #expect(pb.lastWritten?.string == "x")
        let snap = pb.snapshot(maxBytesPerType: 1000)
        #expect(snap.has(PasteboardTypes.internalMarker))
        #expect(snap.string == nil, "self-written content is reported by type only")
    }
}
