import Foundation
import Testing
@testable import ClipVaultCore

@Suite("Search query parsing")
struct SearchQueryTests {
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    /// 2026-12-23 12:00 UTC
    static let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 12))!

    private func parse(_ s: String) -> SearchQuery { SearchQuery(parsing: s, calendar: Self.calendar, now: Self.now) }
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { Self.calendar.date(from: DateComponents(year: y, month: m, day: d))! }

    @Test func emptyAndFreeText() {
        #expect(parse("").isEmpty)
        #expect(parse("   ").isEmpty)
        let q = parse("hello  world")
        #expect(q.terms == ["hello", "world"])
        #expect(q.hasFreeText)
        #expect(q.freeText == "hello world")
        #expect(!q.isEmpty)
    }

    @Test func quotedPhraseIsOneTerm() {
        #expect(parse("\"hello world\" foo").terms == ["hello world", "foo"])
    }

    @Test func typeFilters() {
        #expect(parse("type:text").typeFilters == [.init(types: [.text, .richText, .html], negated: false)])
        #expect(parse("type:image").typeFilters.first?.types == [.image])
        #expect(parse("type:file").typeFilters.first?.types == [.file])
        #expect(parse("type:url").typeFilters.first?.types == [.url])
        #expect(parse("type:link").typeFilters.first?.types == [.url])
        #expect(parse("type:code").typeFilters.first?.types == [.code])
        #expect(parse("TYPE:Image").typeFilters.first?.types == [.image])
        #expect(parse("-type:image").typeFilters == [.init(types: [.image], negated: true)])
        #expect(parse("type:image").terms.isEmpty)
    }

    @Test func unknownTypeIsAProblem() {
        let q = parse("type:bogus")
        #expect(q.typeFilters.isEmpty)
        #expect(q.problems.count == 1)
    }

    @Test func appFilters() {
        #expect(parse("app:Terminal").apps == ["Terminal"])
        #expect(parse("app:\"Google Chrome\"").apps == ["Google Chrome"])
        #expect(parse("-app:Slack").excludedApps == ["Slack"])
        #expect(parse("-app:Slack").apps.isEmpty)
    }

    @Test func flags() {
        #expect(parse("is:pinned").pinned == true)
        #expect(parse("is:favorite").favorite == true)
        #expect(parse("is:favourite").favorite == true)
        #expect(parse("is:sensitive").sensitive == true)
        #expect(parse("-is:pinned").pinned == false)
        #expect(parse("is:unpinned").pinned == false)
        #expect(parse("hello").pinned == nil)
        #expect(parse("is:weird").problems.count == 1)
    }

    @Test func tagCollectionLanguage() {
        #expect(parse("tag:work").tags == ["work"])
        #expect(parse("tag:#work").tags == ["work"])
        #expect(parse("collection:development").collections == ["development"])
        #expect(parse("collection:\"Email Templates\"").collections == ["Email Templates"])
        #expect(parse("lang:Swift").languages == ["swift"])
    }

    @Test func absoluteDates() {
        #expect(parse("before:2026-12-01").before == day(2026, 12, 1))
        #expect(parse("after:2026-12-01").after == day(2026, 12, 1))
        #expect(parse("after:2026/12/01").after == day(2026, 12, 1))
        let on = parse("on:2026-12-01")
        #expect(on.after == day(2026, 12, 1))
        #expect(on.before == day(2026, 12, 2))
    }

    @Test func relativeDates() {
        #expect(parse("after:today").after == day(2026, 12, 23))
        #expect(parse("after:yesterday").after == day(2026, 12, 22))
        #expect(parse("after:7d").after == day(2026, 12, 16))
        #expect(parse("after:2w").after == day(2026, 12, 9))
        #expect(parse("before:1m").before == day(2026, 11, 23))
    }

    @Test func invalidDatesAreProblems() {
        for bad in ["before:tuesday", "after:2026-13-01", "on:2026-02-31", "before:12-01"] {
            let q = parse(bad)
            #expect(q.before == nil && q.after == nil, "\(bad)")
            #expect(q.problems.count == 1, "\(bad)")
        }
    }

    @Test func combinedFilters() {
        let q = parse("type:text app:Terminal is:favorite tag:work deploy after:2026-12-01")
        #expect(q.typeFilters.count == 1)
        #expect(q.apps == ["Terminal"])
        #expect(q.favorite == true)
        #expect(q.tags == ["work"])
        #expect(q.terms == ["deploy"])
        #expect(q.after == day(2026, 12, 1))
        #expect(q.problems.isEmpty)
    }

    @Test func nonFilterColonsAreText() {
        #expect(parse("https://example.com").terms == ["https://example.com"])
        #expect(parse("10:30").terms == ["10:30"])
        #expect(parse("foo:bar").terms == ["foo:bar"])
        #expect(parse(":leading").terms == [":leading"])
    }

    @Test func incompleteFilterIsIgnoredWhileTyping() {
        let q = parse("type:")
        #expect(q.terms.isEmpty)
        #expect(q.typeFilters.isEmpty)
        #expect(q.problems.isEmpty)
    }

    @Test func tokenizer() {
        #expect(SearchQuery.tokenize("a  b\tc") == ["a", "b", "c"])
        #expect(SearchQuery.tokenize("app:\"Google Chrome\" x") == ["app:\"Google Chrome\"", "x"])
    }
}

@Suite("Search engine")
struct SearchEngineTests {
    let scratch = Scratch()
    let store: ItemStore
    let engine: SearchEngine
    let now = Date()
    var ids: [String: Int64] = [:]

    init() throws {
        store = try scratch.store()
        engine = SearchEngine(store: store, fuzzyEnabled: true)
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
        ids["note"] = try store.add("ClipVault rocks for clipboard history", app: "Notes", bundle: "com.apple.Notes", date: ago(0.01)).id
        ids["cmd"] = try store.add("git push origin main", type: .code, app: "Terminal", bundle: "com.apple.Terminal", date: ago(1), language: "bash").id
        ids["swift"] = try store.add("let answer = 42", type: .code, app: "Xcode", bundle: "com.apple.dt.Xcode", date: ago(2), language: "swift").id
        ids["url"] = try store.add("https://github.com/clipvault/app", type: .url, app: "Google Chrome", bundle: "com.google.Chrome", date: ago(3)).id
        ids["rich"] = try store.add("Quarterly report draft", type: .richText, app: "Pages", date: ago(5)).id
        ids["html"] = try store.add("Lunch menu 100% organic", type: .html, app: "Safari", date: ago(10)).id
        ids["color"] = try store.add("#FF8800", type: .color, app: "Figma", date: ago(20)).id
        ids["old"] = try store.add("ancient terminal wisdom ab", app: "Terminal", bundle: "com.apple.Terminal", date: ago(40)).id
        ids["secret"] = try store.add("hunter2-Secret!", app: "Notes", date: ago(0.5), sensitive: true).id
        ids["image"] = try store.addImage(TestImages.png(), date: ago(4)).id
        var fileMeta = ItemMetadata(); fileMeta.filePaths = ["/tmp/budget.xlsx"]
        ids["file"] = try store.insert(ItemDraft(contentType: .file, text: "/tmp/budget.xlsx", contentHash: Hashing.sha256Hex("file:/tmp/budget.xlsx"),
                                                 sourceApplication: "Finder", createdAt: ago(6), metadata: fileMeta)).item.id
        ids["pdf"] = try store.insert(ItemDraft(contentType: .pdf, text: "", contentHash: "pdfhash", createdAt: ago(7), primaryType: PasteboardTypes.pdf,
                                                representations: [.init(type: PasteboardTypes.pdf, data: TestImages.pdf())])).item.id
        try store.addTag("work", to: [ids["cmd"]!, ids["rich"]!])
        try store.addTag("workshop", to: [ids["swift"]!])
        let dev = try store.createCollection("Development")
        try store.add(items: [ids["cmd"]!, ids["swift"]!], toCollection: dev.id)
        try store.setPinned(true, ids: [ids["old"]!])
        try store.setFavorite(true, ids: [ids["url"]!, ids["rich"]!])
    }

    private func find(_ q: String, scope: SearchScope = .all, limit: Int = 100, offset: Int = 0, engine: SearchEngine? = nil) throws -> [Int64] {
        try (engine ?? self.engine).search(SearchQuery(parsing: q), scope: scope, limit: limit, offset: offset).map(\.id)
    }
    private func id(_ k: String) -> Int64 { ids[k]! }

    @Test func emptyQueryReturnsEverythingPinnedFirstThenRecent() throws {
        let all = try find("")
        #expect(all.count == 12)
        #expect(all.first == id("old"), "pinned item leads even though it is the oldest")
        #expect(Array(all[1...3]) == [id("note"), id("secret"), id("cmd")])
    }

    @Test func substringAndCaseInsensitive() throws {
        #expect(try find("vault") == [id("note"), id("url")])
        #expect(try find("CLIPVAULT") == [id("note"), id("url")])
        #expect(try find("ipboar") == [id("note")])
        #expect(try find("nomatchwhatsoeverzzz", engine: SearchEngine(store: store, fuzzyEnabled: false)).isEmpty)
    }

    @Test func multipleTermsAreANDed() throws {
        #expect(try find("git main") == [id("cmd")])
        #expect(try find("git swift", engine: SearchEngine(store: store, fuzzyEnabled: false)).isEmpty)
        #expect(try find("\"push origin\"") == [id("cmd")])
    }

    @Test func shortTermsUseLIKE() throws {
        #expect(try find("42") == [id("swift")])
        #expect(try find("ab") == [id("old")])
        // A short term combined with an indexed term.
        #expect(try find("wisdom ab") == [id("old")])
    }

    @Test func likeWildcardsAreEscaped() throws {
        #expect(try find("%") == [id("html")])
        #expect(try find("_").isEmpty)
        #expect(try find("100%") == [id("html")])
    }

    @Test func searchesApplicationName() throws {
        #expect(Set(try find("Terminal", engine: SearchEngine(store: store, fuzzyEnabled: false))) == [id("cmd"), id("old")])
    }

    @Test func typeFilter() throws {
        #expect(Set(try find("type:code")) == [id("cmd"), id("swift")])
        #expect(try find("type:url") == [id("url")])
        #expect(try find("type:image") == [id("image")])
        #expect(try find("type:file") == [id("file")])
        #expect(Set(try find("type:text")) == [id("note"), id("rich"), id("html"), id("old"), id("secret")])
        #expect(try find("-type:image").count == 11)
        #expect(!(try find("-type:image")).contains(id("image")))
    }

    @Test func appFilter() throws {
        #expect(Set(try find("app:Terminal")) == [id("cmd"), id("old")])
        #expect(try find("app:\"Google Chrome\"") == [id("url")])
        #expect(try find("app:com.apple.dt") == [id("swift")], "matches the bundle identifier too")
        #expect(try find("app:chrome") == [id("url")])
        let withoutTerminal = try find("-app:Terminal")
        #expect(withoutTerminal.count == 10)
        #expect(withoutTerminal.contains(id("pdf")), "items with no source app are kept by a negated app filter")
    }

    @Test func flagFilters() throws {
        #expect(try find("is:pinned") == [id("old")])
        #expect(Set(try find("is:favorite")) == [id("url"), id("rich")])
        #expect(try find("is:sensitive") == [id("secret")])
        #expect(try find("-is:pinned").count == 11)
    }

    @Test func dateFilters() throws {
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
        let cutoff = fmt.string(from: now.addingTimeInterval(-15 * 86_400))
        #expect(Set(try find("before:\(cutoff)")) == [id("color"), id("old")])
        #expect(try find("after:\(cutoff)").count == 10)
        #expect(Set(try find("after:today")).isSubset(of: [id("note"), id("secret")]))
        #expect(try find("before:\(cutoff) after:\(cutoff)").isEmpty)
    }

    @Test func tagFilterIsExactNotPrefix() throws {
        #expect(Set(try find("tag:work")) == [id("cmd"), id("rich")])
        #expect(try find("tag:WORKSHOP") == [id("swift")])
        #expect(try find("tag:missing").isEmpty)
    }

    @Test func collectionFilter() throws {
        #expect(Set(try find("collection:development")) == [id("cmd"), id("swift")])
        #expect(Set(try find("collection:dev")) == [id("cmd"), id("swift")])
        #expect(try find("collection:development answer") == [id("swift")])
    }

    @Test func languageFilter() throws {
        #expect(try find("lang:swift") == [id("swift")])
        #expect(try find("lang:bash") == [id("cmd")])
    }

    @Test func combinedFilters() throws {
        #expect(try find("type:text app:Terminal") == [id("old")])
        #expect(try find("type:code app:Terminal tag:work git") == [id("cmd")])
        #expect(try find("is:favorite tag:work") == [id("rich")])
        #expect(try find("is:favorite type:image").isEmpty)
    }

    @Test func fuzzyFallback() throws {
        // "clpbrd" is not a substring of anything, but is an ordered subsequence of "clipboard".
        #expect(try find("clpbrd") == [id("note")])
        #expect(try find("clpbrd", engine: SearchEngine(store: store, fuzzyEnabled: false)).isEmpty)
        // Fuzzy respects structural filters.
        #expect(try find("clpbrd type:code").isEmpty)
    }

    @Test func scopes() throws {
        #expect(try find("", scope: .pinned) == [id("old")])
        #expect(Set(try find("", scope: .favorites)) == [id("url"), id("rich")])
        #expect(try find("", scope: .images) == [id("image")])
        #expect(try find("", scope: .links) == [id("url")])
        #expect(Set(try find("", scope: .files)) == [id("file"), id("pdf")])
        #expect(Set(try find("", scope: .code)) == [id("cmd"), id("swift")])
        #expect(Set(try find("", scope: .text)) == [id("note"), id("rich"), id("html"), id("color"), id("old"), id("secret")])
        let dev = try #require(try store.collections().first)
        #expect(Set(try find("", scope: .collection(dev.id))) == [id("cmd"), id("swift")])
        #expect(try find("answer", scope: .collection(dev.id)) == [id("swift")])
        let work = try #require(try store.tags().first { $0.name == "work" })
        #expect(Set(try find("", scope: .tag(work.id))) == [id("cmd"), id("rich")])
        #expect(engine.count(scope: .code) == 2)
        #expect(engine.count(scope: .all) == 12)
    }

    @Test func pagination() throws {
        let all = try find("")
        let first = try find("", limit: 5)
        let second = try find("", limit: 5, offset: 5)
        let third = try find("", limit: 5, offset: 10)
        #expect(first + second + third == all)
        #expect(third.count == 2)
    }

    @Test func ftsSpecialCharactersDoNotBreakQueries() throws {
        for q in ["\"", "a\"b", "foo* OR bar", "(paren", "NEAR(x y)", "col:umn", "-", "^start"] {
            _ = try find(q)
        }
    }
}

@Suite("Fuzzy matching")
struct FuzzyTests {
    @Test func subsequenceMatching() {
        #expect(Fuzzy.score(pattern: "clp", in: "clipboard") != nil)
        #expect(Fuzzy.score(pattern: "CLP", in: "clipboard") != nil)
        #expect(Fuzzy.score(pattern: "xyz", in: "clipboard") == nil)
        #expect(Fuzzy.score(pattern: "draobpilc", in: "clipboard") == nil, "order matters")
        #expect(Fuzzy.score(pattern: "", in: "anything") == 0)
    }

    @Test func consecutiveAndWordStartMatchesScoreHigher() throws {
        let tight = try #require(Fuzzy.score(pattern: "clip", in: "clipboard"))
        let loose = try #require(Fuzzy.score(pattern: "clip", in: "calliope"))
        #expect(tight > loose)
        let boundary = try #require(Fuzzy.score(pattern: "gs", in: "git status"))
        let inner = try #require(Fuzzy.score(pattern: "gs", in: "bags"))
        #expect(boundary > inner)
    }

    @Test func widelySpreadMatchesAreRejected() {
        let text = "c" + String(repeating: "x", count: 100) + "l" + String(repeating: "x", count: 100) + "p"
        #expect(Fuzzy.score(pattern: "clp", in: text) == nil)
    }
}
