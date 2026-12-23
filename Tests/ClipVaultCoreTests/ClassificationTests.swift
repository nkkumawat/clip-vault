import Foundation
import AppKit
import Testing
@testable import ClipVaultCore

@Suite("Content classification")
struct ClassificationTests {
    let classifier = ContentClassifier()

    private func draft(_ snapshot: PasteboardSnapshot, classifier: ContentClassifier? = nil,
                       source: SourceApplication? = nil) -> ItemDraft? {
        if case .draft(let d) = (classifier ?? self.classifier).classify(snapshot, source: source) { return d }
        return nil
    }

    private func snap(string: String? = nil, reps: [PasteboardRepresentation] = [], files: [URL] = []) -> PasteboardSnapshot {
        var types = reps.map(\.type)
        if string != nil { types.insert(PasteboardTypes.string, at: 0) }
        return PasteboardSnapshot(changeCount: 1, types: types, representations: reps, fileURLs: files, string: string)
    }

    @Test func plainText() {
        let d = draft(snap(string: "Hello there, how are you today?"))
        #expect(d?.contentType == .text)
        #expect(d?.text == "Hello there, how are you today?")
        #expect(d?.language == nil)
        #expect(d?.representations.isEmpty == true)
    }

    @Test func proseFixtureIsText() {
        #expect(draft(snap(string: Fixtures.text("prose.txt")))?.contentType == .text)
    }

    @Test func richTextKeepsRTF() {
        let rtf = Fixtures.data("sample.rtf")
        let d = draft(snap(string: "Hello bold world from ClipVault.", reps: [.init(type: PasteboardTypes.rtf, data: rtf)]))
        #expect(d?.contentType == .richText)
        #expect(d?.representations.first { $0.type == PasteboardTypes.rtf }?.data == rtf)
    }

    @Test func htmlKeepsHTML() {
        let html = Fixtures.data("sample.html")
        let d = draft(snap(string: "Hello bold world from ClipVault.", reps: [.init(type: PasteboardTypes.html, data: html)]))
        #expect(d?.contentType == .html)
        #expect(d?.representations.map(\.type) == [PasteboardTypes.html])
    }

    @Test func richTextDisabledFallsBackToPlainText() {
        let c = ContentClassifier(captureRichText: false)
        let d = draft(snap(string: "Hello bold world.", reps: [.init(type: PasteboardTypes.rtf, data: Fixtures.data("sample.rtf"))]), classifier: c)
        #expect(d?.contentType == .text)
        #expect(d?.representations.isEmpty == true)
    }

    @Test func webURL() {
        #expect(draft(snap(string: "https://example.com/path?q=1"))?.contentType == .url)
        #expect(draft(snap(string: "  https://example.com  \n"))?.contentType == .url)
        #expect(draft(snap(string: "see https://example.com for details"))?.contentType == .text)
    }

    @Test func urlObjectWithoutString() {
        let d = draft(snap(reps: [.init(type: PasteboardTypes.url, data: Data("https://example.org/x".utf8))]))
        #expect(d?.contentType == .url)
        #expect(d?.text == "https://example.org/x")
    }

    @Test func colorFromText() {
        #expect(draft(snap(string: "#1E90FF"))?.contentType == .color)
        #expect(draft(snap(string: "rgb(30, 144, 255)"))?.contentType == .color)
    }

    @Test func colorFromNSColor() throws {
        let data = try NSKeyedArchiver.archivedData(withRootObject: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), requiringSecureCoding: true)
        let d = draft(snap(reps: [.init(type: PasteboardTypes.color, data: data)]))
        #expect(d?.contentType == .color)
        #expect(d?.text == "#FF0000")
    }

    @Test(arguments: LanguageDetector.supported.filter { $0 != "markdown" })
    func codePerLanguage(language: String) {
        let d = draft(snap(string: Fixtures.code(language)))
        #expect(d?.contentType == .code, "\(language) should classify as code")
        #expect(d?.language == language)
    }

    @Test func markdownStaysText() {
        let d = draft(snap(string: Fixtures.code("markdown")))
        #expect(d?.contentType == .text)
    }

    @Test func pngImage() {
        let png = TestImages.png(width: 12, height: 7)
        let d = draft(snap(reps: [.init(type: PasteboardTypes.png, data: png)]))
        #expect(d?.contentType == .image)
        #expect(d?.metadata.width == 12)
        #expect(d?.metadata.height == 7)
        #expect(d?.metadata.imageFormat == "PNG")
        #expect(d?.primaryType == PasteboardTypes.png)
        #expect(d?.representations.first?.data == png)
        #expect(d?.text == "")
    }

    @Test func jpegImageKeptAsJPEG() {
        let d = draft(snap(reps: [.init(type: PasteboardTypes.jpeg, data: TestImages.jpeg())]))
        #expect(d?.contentType == .image)
        #expect(d?.primaryType == PasteboardTypes.jpeg)
        #expect(d?.metadata.imageFormat == "JPEG")
    }

    @Test func tiffIsNormalisedToPNG() throws {
        let tiff = TestImages.tiff(width: 10, height: 4)
        let d = try #require(draft(snap(reps: [.init(type: PasteboardTypes.tiff, data: tiff)])))
        #expect(d.contentType == .image)
        #expect(d.primaryType == PasteboardTypes.png)
        #expect(d.representations.count == 1)
        let stored = try #require(d.representations.first)
        #expect(stored.type == PasteboardTypes.png)
        #expect(ImageTools.format(of: stored.data) == .png)
        #expect(d.metadata.width == 10 && d.metadata.height == 4)
        // Deterministic: the same TIFF hashes the same.
        let again = try #require(draft(snap(reps: [.init(type: PasteboardTypes.tiff, data: tiff)])))
        #expect(again.contentHash == d.contentHash)
    }

    @Test func pngPreferredOverTIFFWhenBothOffered() {
        let d = draft(snap(reps: [.init(type: PasteboardTypes.tiff, data: TestImages.tiff()), .init(type: PasteboardTypes.png, data: TestImages.png())]))
        #expect(d?.primaryType == PasteboardTypes.png)
        #expect(d?.representations.count == 1)
    }

    @Test func textWithImagePrefersText() {
        let d = draft(snap(string: "A1\tB1\nA2\tB2", reps: [.init(type: PasteboardTypes.png, data: TestImages.png()),
                                                           .init(type: PasteboardTypes.rtf, data: Fixtures.data("sample.rtf"))]))
        #expect(d?.contentType == .richText)
        #expect(d?.representations.contains { $0.type == PasteboardTypes.png } == false)
    }

    @Test func undecodableImageIsNothing() {
        #expect(draft(snap(reps: [.init(type: PasteboardTypes.png, data: Data("not an image".utf8))])) == nil)
    }

    @Test func imagesDisabled() {
        let c = ContentClassifier(captureImages: false)
        #expect(draft(snap(reps: [.init(type: PasteboardTypes.png, data: TestImages.png())]), classifier: c) == nil)
    }

    @Test func files() {
        let urls = [URL(fileURLWithPath: "/tmp/report.pdf"), URL(fileURLWithPath: "/tmp/folder")]
        let d = draft(snap(string: "report.pdf", files: urls))
        #expect(d?.contentType == .file)
        #expect(d?.metadata.filePaths == ["/tmp/report.pdf", "/tmp/folder"])
        #expect(d?.text == "/tmp/report.pdf\n/tmp/folder")
        #expect(draft(snap(files: urls), classifier: ContentClassifier(captureFiles: false)) == nil)
    }

    @Test func pdf() {
        let pdf = TestImages.pdf(pages: 2)
        let d = draft(snap(reps: [.init(type: PasteboardTypes.pdf, data: pdf)]))
        #expect(d?.contentType == .pdf)
        #expect(d?.metadata.pageCount == 2)
        #expect(d?.primaryType == PasteboardTypes.pdf)
    }

    @Test func unknownTypeIsOther() {
        let d = draft(snap(reps: [.init(type: "com.example.custom", data: Data([1, 2, 3]))]))
        #expect(d?.contentType == .other)
        #expect(d?.representations.count == 1)
    }

    @Test func whitespaceOnlyAndEmptyAreNothing() {
        #expect(draft(snap(string: "   \n\t ")) == nil)
        #expect(draft(snap(string: "")) == nil)
        #expect(draft(PasteboardSnapshot()) == nil)
    }

    @Test func oversizedOnlyIsNothing() {
        let s = PasteboardSnapshot(changeCount: 1, types: [PasteboardTypes.png], oversizedTypes: [PasteboardTypes.png])
        guard case .nothing(let why) = classifier.classify(s) else { Issue.record("expected nothing"); return }
        #expect(why.contains("size"))
    }

    @Test func sourceApplicationIsRecorded() {
        let d = draft(snap(string: "hello world"), source: SourceApplication(name: "Terminal", bundleIdentifier: "com.apple.Terminal"))
        #expect(d?.sourceApplication == "Terminal")
        #expect(d?.sourceBundleIdentifier == "com.apple.Terminal")
    }

    // MARK: Hashing

    @Test func textHashing() {
        let a = draft(snap(string: "same text"))
        let b = draft(snap(string: "same text", reps: [.init(type: PasteboardTypes.rtf, data: Fixtures.data("sample.rtf"))]))
        let c = draft(snap(string: "other text"))
        #expect(a?.contentHash == Hashing.sha256Hex("text:same text"))
        #expect(a?.contentHash == b?.contentHash, "formatting does not change identity")
        #expect(a?.contentHash != c?.contentHash)
        #expect(a?.contentHash.count == 64)
    }

    @Test func imageAndFileHashing() {
        let red = draft(snap(reps: [.init(type: PasteboardTypes.png, data: TestImages.png(red: 1, green: 0, blue: 0))]))
        let red2 = draft(snap(reps: [.init(type: PasteboardTypes.png, data: TestImages.png(red: 1, green: 0, blue: 0))]))
        let blue = draft(snap(reps: [.init(type: PasteboardTypes.png, data: TestImages.png(red: 0, green: 0, blue: 1))]))
        #expect(red?.contentHash == red2?.contentHash)
        #expect(red?.contentHash != blue?.contentHash)
        let f1 = draft(snap(files: [URL(fileURLWithPath: "/a/b.txt")]))
        let f2 = draft(snap(files: [URL(fileURLWithPath: "/a/c.txt")]))
        #expect(f1?.contentHash != f2?.contentHash)
        // A file path and identical text are different things.
        #expect(f1?.contentHash != draft(snap(string: "/a/b.txt"))?.contentHash)
    }

    @Test func sha256KnownVector() {
        #expect(Hashing.sha256Hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}

@Suite("Duplicate detection")
struct DuplicateTests {
    @Test func moveToTop() throws {
        let s = Scratch(); let store = try s.store()
        let base = Date().addingTimeInterval(-1000)
        let a = try store.add("alpha", date: base)
        _ = try store.add("beta", date: base.addingTimeInterval(100))
        #expect(try store.recent(limit: 1).first?.text == "beta")
        let again = try store.insert(ItemDraft(contentType: .text, text: "alpha", contentHash: a.contentHash), duplicateHandling: .moveToTop)
        #expect(again.isNew == false)
        #expect(again.item.id == a.id)
        #expect(again.item.copyCount == 2)
        #expect(store.count() == 2)
        #expect(try store.recent(limit: 1).first?.id == a.id)
    }

    @Test func keepPosition() throws {
        let s = Scratch(); let store = try s.store()
        let base = Date().addingTimeInterval(-1000)
        let a = try store.add("alpha", date: base)
        _ = try store.add("beta", date: base.addingTimeInterval(100))
        let again = try store.insert(ItemDraft(contentType: .text, text: "alpha", contentHash: a.contentHash), duplicateHandling: .keepPosition)
        #expect(again.isNew == false)
        #expect(again.item.copyCount == 2)
        #expect(store.count() == 2)
        #expect(try store.recent(limit: 1).first?.text == "beta")
        #expect(abs(again.item.lastUsedAt.timeIntervalSince(base)) < 0.01)
    }

    @Test func allowDuplicates() throws {
        let s = Scratch(); let store = try s.store()
        let a = try store.add("alpha")
        let b = try store.add("alpha", handling: .allowDuplicates)
        let c = try store.add("alpha", handling: .allowDuplicates)
        #expect(Set([a.id, b.id, c.id]).count == 3)
        #expect(store.count() == 3)
        #expect(try store.ftsCount() == 3)
    }

    @Test func duplicatePreservesFlagsAndTags() throws {
        let s = Scratch(); let store = try s.store()
        let a = try store.add("alpha")
        try store.setFavorite(true, ids: [a.id])
        try store.addTag("keep", to: [a.id])
        let again = try store.add("alpha")
        #expect(again.id == a.id)
        #expect(again.isFavorite)
        #expect(try store.tagNames(for: a.id) == ["keep"])
    }
}
