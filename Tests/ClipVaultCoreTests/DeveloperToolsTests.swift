import Foundation
import Testing
@testable import ClipVaultCore

@Suite("Text transformations")
struct TextTransformTests {
    private func apply(_ t: TextTransform, _ s: String, language: String? = nil) throws -> String { try t.apply(to: s, language: language) }

    @Test func formatJSONPreservesKeyOrderAndNumberSpelling() throws {
        let formatted = try apply(.formatJSON, Fixtures.text("sample.json"))
        let expected = """
        {
          "zebra": 1,
          "alpha": [
            1,
            2,
            {
              "x": "y"
            }
          ],
          "empty": {},
          "list": [],
          "text": "a{b}\\"c,:[d]",
          "num": 1.50
        }
        """
        #expect(formatted == expected)
    }

    @Test func minifyJSON() throws {
        let messy = "{\n  \"b\" : 1 ,\n \"a\" : [ 1 , 2 , { } , [ ] ] ,\n \"s\" : \"keep  spaces , : { }\"\n}\n"
        #expect(try apply(.minifyJSON, messy) == #"{"b":1,"a":[1,2,{},[]],"s":"keep  spaces , : { }"}"#)
    }

    @Test func formatAndMinifyRoundTrip() throws {
        let original = Fixtures.text("sample.json").trimmingCharacters(in: .whitespacesAndNewlines)
        let formatted = try apply(.formatJSON, original)
        #expect(try apply(.minifyJSON, formatted) == original)
        #expect(try apply(.formatJSON, try apply(.formatJSON, original)) == formatted, "formatting is idempotent")
        // Semantically identical to the input.
        let a = try JSONSerialization.jsonObject(with: Data(original.utf8)) as? NSDictionary
        let b = try JSONSerialization.jsonObject(with: Data(formatted.utf8)) as? NSDictionary
        #expect(a == b)
    }

    @Test func jsonEdgeCases() throws {
        #expect(try apply(.formatJSON, "{}") == "{}")
        #expect(try apply(.formatJSON, "[ ]") == "[]")
        #expect(try apply(.formatJSON, "{ \"a\" : { } }") == "{\n  \"a\": {}\n}")
        #expect(try apply(.formatJSON, "[[],[[]]]") == "[\n  [],\n  [\n    []\n  ]\n]")
        #expect(try apply(.formatJSON, "\"just a string\"") == "\"just a string\"")
        #expect(try apply(.formatJSON, "42") == "42")
        #expect(try apply(.minifyJSON, "[true, false, null, -1.5e10]") == "[true,false,null,-1.5e10]")
        #expect(try apply(.formatJSON, #"{"k":"line\nbreak \\ \" \u00e9 }]"}"#) == "{\n  \"k\": \"line\\nbreak \\\\ \\\" \\u00e9 }]\"\n}")
        #expect(try apply(.formatJSON, "{\"big\":12345678901234567890123}").contains("12345678901234567890123"))
        #expect(try apply(.formatJSON, "{\"é\":\"日本語 😀\"}") == "{\n  \"é\": \"日本語 😀\"\n}")
    }

    @Test(arguments: ["{", "{\"a\":}", "[1,2", "{'a':1}", "", "not json", "{\"a\":1,}"])
    func invalidJSONThrows(text: String) {
        #expect(throws: TransformError.self) { try TextTransform.formatJSON.apply(to: text) }
        #expect(throws: TransformError.self) { try TextTransform.minifyJSON.apply(to: text) }
    }

    @Test func escapeAndUnescapeJSON() throws {
        let raw = "say \"hi\"\n\tpath\\to \u{01} é"
        let escaped = try apply(.escapeJSON, raw)
        #expect(escaped == #"say \"hi\"\n\tpath\\to \u0001 é"#)
        #expect(try apply(.unescapeJSON, escaped) == raw)
        #expect(try apply(.unescapeJSON, "\"quoted \\u00e9\"") == "quoted é")
        #expect(throws: TransformError.self) { try TextTransform.unescapeJSON.apply(to: "bad \\x escape") }
    }

    @Test func base64() throws {
        #expect(try apply(.base64Encode, "hello") == "aGVsbG8=")
        #expect(try apply(.base64Decode, "aGVsbG8=") == "hello")
        #expect(try apply(.base64Decode, "aGVsbG8") == "hello", "missing padding is tolerated")
        #expect(try apply(.base64Decode, "aGVs\nbG8=\n") == "hello", "line breaks are tolerated")
        #expect(try apply(.base64Decode, try apply(.base64Encode, "héllo ✓ 日本")) == "héllo ✓ 日本")
        #expect(try apply(.base64Decode, "Pz8_Pj4-") == "???>>>", "URL-safe alphabet")
        #expect(throws: TransformError.invalidBase64) { try TextTransform.base64Decode.apply(to: "!!! not base64 !!!") }
        #expect(throws: TransformError.invalidBase64) { try TextTransform.base64Decode.apply(to: "/w==") }   // not UTF-8
    }

    @Test func urlEncoding() throws {
        #expect(try apply(.urlEncode, "a b&c=d/é?") == "a%20b%26c%3Dd%2F%C3%A9%3F")
        #expect(try apply(.urlEncode, "safe-._~AZaz09") == "safe-._~AZaz09")
        #expect(try apply(.urlDecode, "a%20b%26c+d") == "a b&c d")
        #expect(try apply(.urlDecode, try apply(.urlEncode, "x=1&y=two words")) == "x=1&y=two words")
        #expect(throws: TransformError.invalidPercentEncoding) { try TextTransform.urlDecode.apply(to: "%ZZ") }
    }

    @Test func letterCase() throws {
        #expect(try apply(.lowercase, "HeLLo") == "hello")
        #expect(try apply(.uppercase, "HeLLo") == "HELLO")
        #expect(try apply(.titleCase, "hello wide world") == "Hello Wide World")
    }

    @Test func identifierCases() throws {
        #expect(try apply(.camelCase, "hello world_foo-bar") == "helloWorldFooBar")
        #expect(try apply(.camelCase, "HTTPServer error") == "httpServerError")
        #expect(try apply(.snakeCase, "fooBar baz") == "foo_bar_baz")
        #expect(try apply(.snakeCase, "parseHTTPResponse2") == "parse_http_response2")
        #expect(try apply(.kebabCase, "FooBarBaz") == "foo-bar-baz")
        #expect(try apply(.kebabCase, "some_snake_name") == "some-snake-name")
        // Each line is converted independently; blank lines survive.
        #expect(try apply(.snakeCase, "firstName\n\nlastName") == "first_name\n\nlast_name")
        #expect(TextTransform.words(in: "fooBar_baz qux") == ["foo", "Bar", "baz", "qux"])
        #expect(TextTransform.words(in: "") == [])
    }

    @Test func markdownCodeBlock() throws {
        #expect(try apply(.markdownCodeBlock, "let x = 1", language: "swift") == "```swift\nlet x = 1\n```")
        #expect(try apply(.markdownCodeBlock, "plain\n") == "```\nplain\n```")
        #expect(try apply(.markdownCodeBlock, "a ``` b", language: "bash") == "````bash\na ``` b\n````")
        #expect(try apply(.markdownCodeBlock, "x = 1", language: "terraform").hasPrefix("```hcl\n"))
    }

    @Test func lineOperations() throws {
        #expect(try apply(.removeDuplicateLines, "a\nb\na\nc\nb") == "a\nb\nc")
        #expect(try apply(.sortLines, "b\na\n10\n9") == "9\n10\na\nb")
        #expect(try apply(.trimWhitespace, "  a  \n b\t\n\n") == "a\n b")
        #expect(try apply(.trimWhitespace, "line one \r\nline two\t ") == "line one\nline two")
        // Windows line endings are real line breaks for every line-based transform.
        #expect(try apply(.sortLines, "b\r\na\r\nc") == "a\nb\nc")
        #expect(try apply(.removeDuplicateLines, "a\r\nb\r\na") == "a\nb")
        #expect(try apply(.snakeCase, "firstName\r\nlastName") == "first_name\nlast_name")
    }

    @Test func uuidGeneration() {
        let a = TextTransform.generateUUID(), b = TextTransform.generateUUID()
        #expect(UUID(uuidString: a) != nil)
        #expect(a == a.lowercased())
        #expect(a != b)
    }

    @Test func everyTransformIsDescribedGroupedAndPure() throws {
        #expect(TextTransform.allCases.count == 18)
        for t in TextTransform.allCases {
            #expect(!t.displayName.isEmpty)
            #expect(TextTransform(rawValue: t.rawValue) == t)
        }
        #expect(Set(TextTransform.allCases.map(\.group)) == Set(TextTransform.Group.allCases))
        // Transforms never mutate their input (value semantics) and are deterministic.
        let input = "Some Input Text"
        for t in [TextTransform.lowercase, .uppercase, .snakeCase, .base64Encode, .urlEncode, .trimWhitespace, .sortLines] {
            #expect(try t.apply(to: input) == (try t.apply(to: input)))
        }
        #expect(input == "Some Input Text")
    }

    @Test func jsonToolHelpers() {
        #expect(JSONTool.validate("{\"a\":1}") == nil)
        #expect(JSONTool.validate("42") == nil)
        #expect(JSONTool.validate("{\"a\":") != nil)
        #expect(JSONTool.isJSONContainer(" {\"a\": [1]} \n"))
        #expect(JSONTool.isJSONContainer("[]"))
        #expect(!JSONTool.isJSONContainer("42"))
        #expect(!JSONTool.isJSONContainer("\"string\""))
        #expect(!JSONTool.isJSONContainer("[1,2"))
        #expect(!JSONTool.isJSONContainer("{not json}"))
        #expect(!JSONTool.isJSONContainer(""))
        // Strict RFC 8259: trailing commas are invalid, but commas inside strings are fine.
        #expect(JSONTool.validate("[1, 2, ]") != nil)
        #expect(JSONTool.validate("{\"a\": 1 ,\n}") != nil)
        #expect(JSONTool.validate("{\"a\": \",}\", \"b\": \"x\\\",]\"}") == nil)
        #expect(!JSONTool.isJSONContainer("[1,]"))
    }
}

@Suite("Colors")
struct ColorValueTests {
    @Test func hexForms() throws {
        let short = try #require(ColorValue(parsing: "#fff"))
        #expect(short.hex == "#FFFFFF")
        let full = try #require(ColorValue(parsing: "#1e90ff"))
        #expect(full.hex == "#1E90FF")
        #expect(full.rgbString == "rgb(30, 144, 255)")
        #expect(full.hslString == "hsl(210, 100%, 56%)")
        #expect(full.alpha == 1)
        let withAlpha = try #require(ColorValue(parsing: "#1E90FF80"))
        #expect(withAlpha.hex == "#1E90FF80")
        #expect(withAlpha.rgbString == "rgba(30, 144, 255, 0.5)")
        #expect(withAlpha.hslString == "hsla(210, 100%, 56%, 0.5)")
        let shortAlpha = try #require(ColorValue(parsing: "#f008"))
        #expect(shortAlpha.hex == "#FF000088")
        #expect(ColorValue(parsing: "  #ABCDEF \n")?.hex == "#ABCDEF")
    }

    @Test func rgbAndHslFunctions() throws {
        #expect(ColorValue(parsing: "rgb(30, 144, 255)")?.hex == "#1E90FF")
        #expect(ColorValue(parsing: "RGB(30,144,255)")?.hex == "#1E90FF")
        #expect(ColorValue(parsing: "rgb(30 144 255)")?.hex == "#1E90FF")
        #expect(ColorValue(parsing: "rgba(255, 0, 0, 0.5)")?.rgbString == "rgba(255, 0, 0, 0.5)")
        #expect(ColorValue(parsing: "hsl(0, 100%, 50%)")?.hex == "#FF0000")
        #expect(ColorValue(parsing: "hsl(120, 100%, 50%)")?.hex == "#00FF00")
        #expect(ColorValue(parsing: "hsl(240, 100%, 50%)")?.hex == "#0000FF")
        #expect(ColorValue(parsing: "hsl(0, 0%, 50%)")?.hex == "#808080")
        #expect(ColorValue(parsing: "hsl(210, 100%, 56%)")?.hex == "#1F8FFF")
        #expect(ColorValue(parsing: "hsla(0, 100%, 50%, 50%)")?.alpha == 0.5)
    }

    @Test func roundTrips() throws {
        for hex in ["#000000", "#FFFFFF", "#FF8800", "#123456", "#C0FFEE", "#7F7F7F"] {
            let color = try #require(ColorValue(parsing: hex))
            #expect(color.hex == hex)
            #expect(ColorValue(parsing: color.rgbString)?.hex == hex, "rgb round trip for \(hex)")
            // HSL is rounded to whole degrees/percent, so allow a small error per channel.
            let viaHSL = try #require(ColorValue(parsing: color.hslString))
            #expect(abs(viaHSL.red - color.red) < 0.02 && abs(viaHSL.green - color.green) < 0.02 && abs(viaHSL.blue - color.blue) < 0.02, "hsl round trip for \(hex)")
        }
    }

    @Test(arguments: ["facade", "hello", "#12345", "#gggggg", "rgb(300, 0, 0)", "rgb(1,2)", "hsl(400, 10%, 10%)", "hsl(10, 200%, 10%)",
                      "color: #fff", "#fff and more", "", "123456", "rgb(1,2,3) x", String(repeating: "#", count: 50)])
    func rejectsNonColors(text: String) {
        #expect(ColorValue(parsing: text) == nil, "\(text)")
    }

    @Test func bareHexOnlyWhenAllowed() {
        #expect(ColorValue(parsing: "facade") == nil)
        #expect(ColorValue(parsing: "facade", allowBareHex: true)?.hex == "#FACADE")
        #expect(ColorValue(parsing: "hello!", allowBareHex: true) == nil)
    }

    @Test func componentsAreClamped() {
        let c = ColorValue(red: 2, green: -1, blue: 0.5, alpha: 7)
        #expect(c.red == 1 && c.green == 0 && c.blue == 0.5 && c.alpha == 1)
    }
}

@Suite("Language detection")
struct LanguageDetectorTests {
    @Test(arguments: LanguageDetector.supported)
    func detectsFixture(language: String) {
        #expect(LanguageDetector.detect(Fixtures.code(language)) == language)
    }

    @Test func coversAllTwentyLanguages() {
        #expect(LanguageDetector.supported.count == 20)
        #expect(Set(LanguageDetector.supported).count == 20)
        for language in LanguageDetector.supported {
            #expect(LanguageDetector.displayName(for: language) != "Code", "\(language) needs a display name")
        }
        #expect(LanguageDetector.displayName(for: nil) == "Code")
        #expect(LanguageDetector.displayName(for: "cpp") == "C++")
        #expect(LanguageDetector.markdownTag(for: "terraform") == "hcl")
        #expect(LanguageDetector.markdownTag(for: "swift") == "swift")
        #expect(LanguageDetector.markdownTag(for: nil) == "")
    }

    @Test(arguments: [
        ("SELECT * FROM users WHERE id = 1", "sql"),
        ("insert into logs (level, msg) values ('info', 'x')", "sql"),
        ("{\"a\": 1}", "json"),
        ("[1, 2, 3]", "json"),
        ("git status && git push origin main 2>&1 | grep error", "bash"),
        ("def add(a, b):\n    return a + b\n\nprint(add(1, 2))", "python"),
        ("<div class=\"x\"><span>hi</span></div>", "html"),
        ("<config><item key=\"a\">1</item></config>", "xml"),
        ("console.log('hi');\nconst x = () => 42;", "javascript"),
        ("fn main() {\n    let mut x = 5;\n    println!(\"{}\", x);\n}", "rust"),
        ("func add(a: Int, b: Int) -> Int {\n    guard let c = Optional(a) else { return b }\n    return c + b\n}", "swift"),
    ] as [(String, String)])
    func shortSnippets(snippet: String, language: String) {
        #expect(LanguageDetector.detect(snippet) == language)
    }

    @Test(arguments: [
        "Hello world",
        "Meeting at 10:30 tomorrow, don't forget the slides.",
        "Name: John\nAge: 30\nCity: Paris",
        "Dear team,\n\nPlease select the best option from the list and update the table by Friday.\n\nThanks",
        "1. Buy milk\n2. Call mom",
        "TODO: fix this later",
        "john.doe@example.com",
        "+1 415 555 2671",
        "The function of this class is to import data from the old system.",
        "I let him go and then we went for a run in the park - it was great!",
        "x",
        "",
        "    ",
        "42",
        "https://example.com/path?query=1",
        "/usr/local/bin",
        "Error: something went wrong (code 42)",
    ])
    func proseIsNotCode(text: String) {
        #expect(LanguageDetector.detect(text) == nil, "\(text)")
    }

    @Test func fixtureProseIsNotCode() {
        #expect(LanguageDetector.detect(Fixtures.text("prose.txt")) == nil)
    }

    @Test func largeInputIsHandledQuickly() {
        let big = String(repeating: Fixtures.code("swift") + "\n", count: 2000)
        let clock = ContinuousClock()
        var result: String?
        let elapsed = clock.measure { result = LanguageDetector.detect(big) }
        #expect(result == "swift")
        #expect(elapsed < .seconds(1))
    }
}

@Suite("Syntax highlighting")
struct SyntaxHighlighterTests {
    private func kinds(_ text: String, _ language: String) -> [(String, SyntaxTokenKind)] {
        let ns = text as NSString
        return SyntaxHighlighter.tokens(for: text, language: language).map { (ns.substring(with: $0.range), $0.kind) }
    }
    private func has(_ tokens: [(String, SyntaxTokenKind)], _ text: String, _ kind: SyntaxTokenKind) -> Bool {
        tokens.contains { $0.0 == text && $0.1 == kind }
    }

    @Test func swift() {
        let t = kinds("// note\nfunc greet() -> String { let n = 42; return \"hi func\" }", "swift")
        #expect(has(t, "// note", .comment))
        #expect(has(t, "func", .keyword))
        #expect(has(t, "let", .keyword))
        #expect(has(t, "return", .keyword))
        #expect(has(t, "42", .number))
        #expect(has(t, "\"hi func\"", .string), "keywords inside strings are not keywords")
        #expect(has(t, "String", .type))
        #expect(t.filter { $0.0 == "func" }.count == 1)
    }

    @Test func json() {
        let t = kinds("{\"name\": \"value\", \"n\": -1.5, \"ok\": true, \"none\": null}", "json")
        #expect(has(t, "\"name\"", .type))
        #expect(has(t, "\"value\"", .string))
        #expect(has(t, "-1.5", .number))
        #expect(has(t, "true", .keyword))
        #expect(has(t, "null", .keyword))
    }

    @Test func sqlIsCaseInsensitive() {
        let t = kinds("select name FROM users -- trailing\nwhere id = 7 and note = 'x'", "sql")
        #expect(has(t, "select", .keyword))
        #expect(has(t, "FROM", .keyword))
        #expect(has(t, "-- trailing", .comment))
        #expect(has(t, "7", .number))
        #expect(has(t, "'x'", .string))
    }

    @Test func pythonBashAndMarkup() {
        let py = kinds("# c\ndef f(x):\n    return 'a' + str(1)", "python")
        #expect(has(py, "# c", .comment) && has(py, "def", .keyword) && has(py, "'a'", .string) && has(py, "1", .number))
        let sh = kinds("echo \"$HOME\" # done\nif [ -f x ]; then exit 1; fi", "bash")
        #expect(has(sh, "# done", .comment) && has(sh, "if", .keyword) && has(sh, "fi", .keyword))
        let html = kinds("<!-- c --><a href=\"x\">t</a>", "html")
        #expect(has(html, "<!-- c -->", .comment) && has(html, "<a", .keyword) && has(html, "href", .type) && has(html, "\"x\"", .string))
    }

    @Test(arguments: LanguageDetector.supported)
    func everyLanguageProducesOrderedNonOverlappingTokens(language: String) {
        let text = Fixtures.code(language)
        let tokens = SyntaxHighlighter.tokens(for: text, language: language)
        #expect(!tokens.isEmpty, "\(language) produced no tokens")
        let length = (text as NSString).length
        var end = 0
        for token in tokens {
            #expect(token.range.location >= end, "\(language): tokens overlap or are out of order")
            #expect(token.range.length > 0)
            #expect(NSMaxRange(token.range) <= length)
            end = NSMaxRange(token.range)
        }
    }

    @Test func unknownOrMissingLanguageYieldsNothing() {
        #expect(SyntaxHighlighter.tokens(for: "let x = 1", language: nil).isEmpty)
        #expect(SyntaxHighlighter.tokens(for: "let x = 1", language: "klingon").isEmpty)
        #expect(SyntaxHighlighter.tokens(for: "", language: "swift").isEmpty)
    }

    @Test func onlyAPrefixOfHugeTextIsTokenized() {
        let big = String(repeating: "let x = 1\n", count: 10_000)
        let tokens = SyntaxHighlighter.tokens(for: big, language: "swift")
        #expect(!tokens.isEmpty)
        #expect(tokens.allSatisfy { NSMaxRange($0.range) <= SyntaxHighlighter.maxLength })
    }
}

@Suite("Smart detection")
struct SmartDetectorTests {
    private func kinds(_ text: String) -> Set<EntityKind> { Set(SmartDetector.detect(in: text).map(\.kind)) }
    private func values(_ text: String, _ kind: EntityKind) -> [String] { SmartDetector.detect(in: text).filter { $0.kind == kind }.map(\.value) }

    @Test func entitiesInMixedText() {
        let text = "Contact john.doe@example.com or see https://example.com/docs?page=2. Server 192.168.1.10, request 123e4567-e89b-12d3-a456-426614174000, brand #ff8800."
        #expect(values(text, .email) == ["john.doe@example.com"])
        #expect(values(text, .url) == ["https://example.com/docs?page=2"])
        #expect(values(text, .ipAddress) == ["192.168.1.10"])
        #expect(values(text, .uuid) == ["123e4567-e89b-12d3-a456-426614174000"])
        #expect(values(text, .hexColor) == ["#ff8800"])
    }

    @Test func individualKinds() {
        #expect(kinds("{\"a\": [1, 2]}").contains(.json))
        #expect(kinds(FakeSecrets.jwt).contains(.jwt))
        #expect(kinds("key \(FakeSecrets.aws)").contains(.apiKey))
        #expect(kinds("4111 1111 1111 1111").contains(.creditCard))
        #expect(kinds("Call +1 (415) 555-2671 today").contains(.phone))
        #expect(kinds("Due on March 5, 2027 at noon").contains(.date))
        #expect(kinds("SELECT id FROM users WHERE active = 1").contains(.sql))
        #expect(kinds(Fixtures.code("swift")).contains(.code))
        #expect(kinds("::1 is loopback; 2001:0db8:85a3:0000:0000:8a2e:0370:7334 is documentation").contains(.ipAddress))
    }

    @Test func avoidsObviousFalsePositives() {
        #expect(kinds("just some ordinary words").isEmpty)
        #expect(kinds("").isEmpty)
        #expect(!kinds("version 1.2.3.4.5 released").contains(.ipAddress))
        #expect(!kinds("999.1.1.1").contains(.ipAddress))
        #expect(!kinds("issue #1234 and channel #general").contains(.hexColor))
        #expect(!kinds("4111 1111 1111 1111").contains(.phone), "a card number is not also a phone number")
        #expect(!kinds("john@example.com").contains(.url), "an email is not reported as a mailto link too")
    }

    @Test func resultsAreDeduplicatedAndLimited() {
        let repeated = "a@example.com a@example.com a@example.com"
        #expect(values(repeated, .email) == ["a@example.com"])
        let many = (1...30).map { "user\($0)@example.com 10.0.0.\($0) #aabb\(String(format: "%02d", $0))" }.joined(separator: " ")
        #expect(SmartDetector.detect(in: many, limit: 5).count == 5)
        #expect(SmartDetector.detect(in: many).count <= 12)
    }

    @Test func wholeURL() {
        #expect(SmartDetector.wholeURL("https://example.com")?.host == "example.com")
        #expect(SmartDetector.wholeURL("  http://example.com/a?b=c#d \n") != nil)
        #expect(SmartDetector.wholeURL("www.example.com/path")?.absoluteString == "https://www.example.com/path")
        #expect(SmartDetector.wholeURL("mailto:a@example.com") != nil)
        #expect(SmartDetector.wholeURL("ftp://files.example.com/x") != nil)
        #expect(SmartDetector.wholeURL("file:///tmp/a.txt") != nil)
        for no in ["not a url", "example", "example.com", "https://", "see https://example.com", "http://exa mple.com", "", "javascript:alert(1)"] {
            #expect(SmartDetector.wholeURL(no) == nil, "\(no)")
        }
    }

    private func actions(_ text: String, _ type: ContentType = .text) -> [ContextAction] { SmartDetector.actions(for: text, contentType: type) }
    private func effect(_ list: [ContextAction], _ title: String) -> ContextAction.Effect? { list.first { $0.title == title }?.effect }

    @Test func urlActions() {
        let list = actions("https://www.example.com/path/page?utm=1&x=2#frag", .url)
        #expect(effect(list, "Open URL") == .open(URL(string: "https://www.example.com/path/page?utm=1&x=2#frag")!))
        #expect(effect(list, "Copy Domain") == .copy("www.example.com"))
        #expect(effect(list, "Copy URL Without Query") == .copy("https://www.example.com/path/page"))
        // No query: nothing to strip.
        #expect(effect(actions("https://example.com/plain", .url), "Copy URL Without Query") == nil)
    }

    @Test func emailActions() {
        let list = actions("jane@example.org")
        #expect(effect(list, "Copy Email") == .copy("jane@example.org"))
        #expect(effect(list, "New Email") == .open(URL(string: "mailto:jane@example.org")!))
        #expect(effect(list, "Open URL") == nil)
    }

    @Test func jsonActions() {
        let list = actions("{\"a\": 1}", .code)
        #expect(effect(list, "Format JSON") == .transform(.formatJSON))
        #expect(effect(list, "Minify JSON") == .transform(.minifyJSON))
        #expect(effect(list, "Validate JSON") == .validateJSON)
        // Broken JSON still offers validation so the user can see what is wrong.
        let broken = actions("{\"a\": ", .text)
        #expect(effect(broken, "Validate JSON") == .validateJSON)
        #expect(effect(broken, "Format JSON") == nil)
    }

    @Test func colorActions() {
        let list = actions("#1E90FF", .color)
        #expect(effect(list, "Copy HEX") == .copy("#1E90FF"))
        #expect(effect(list, "Copy RGB") == .copy("rgb(30, 144, 255)"))
        #expect(effect(list, "Copy HSL") == .copy("hsl(210, 100%, 56%)"))
        #expect(Array(list.prefix(3).map(\.title)) == ["Copy HEX", "Copy RGB", "Copy HSL"], "colour actions come first")
    }

    @Test func otherActions() {
        #expect(effect(actions("Call +1 (415) 555-2671"), "Copy Number") != nil)
        #expect(effect(actions("host 10.1.2.3 is down"), "Copy IP Address") == .copy("10.1.2.3"))
        #expect(effect(actions("id 123e4567-e89b-12d3-a456-426614174000"), "Copy UUID") == .copy("123e4567-e89b-12d3-a456-426614174000"))
        #expect(effect(actions(Fixtures.code("swift"), .code), "Copy as Markdown Code Block") == .transform(.markdownCodeBlock))
        #expect(actions("nothing special here").isEmpty)
        let ids = actions("https://example.com/?a=1 jane@example.org #ff0000 10.0.0.1").map(\.id)
        #expect(Set(ids).count == ids.count, "action ids are unique")
    }
}

@Suite("Join styles")
struct JoinStyleTests {
    @Test func joining() {
        let parts = ["first", " second \n", "multi\nline"]
        #expect(JoinStyle.newline.join(parts) == "first\n second \n\nmulti\nline")
        #expect(JoinStyle.comma.join(parts) == "first, second, multi\nline")
        #expect(JoinStyle.markdownList.join(parts) == "- first\n- second\n- multi\n  line")
        #expect(JoinStyle.newline.join([]) == "")
        #expect(JoinStyle.markdownList.join(["only"]) == "- only")
        #expect(JoinStyle.allCases.allSatisfy { !$0.displayName.isEmpty })
    }
}
