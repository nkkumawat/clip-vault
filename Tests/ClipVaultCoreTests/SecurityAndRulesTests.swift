import Foundation
import Testing
@testable import ClipVaultCore

@Suite("Sensitive data detection")
struct SensitiveDataTests {
    private func kinds(_ text: String, passwords: Bool = true) -> Set<SensitiveKind> {
        SensitiveDataDetector.detect(in: text, includePasswords: passwords)
    }

    @Test func privateKeys() {
        #expect(kinds(FakeSecrets.privateKey) == [.privateKey])
        #expect(kinds("-----BEGIN OPENSSH " + "PRIVATE KEY-----\nabc").contains(.privateKey))
        #expect(kinds("-----BEGIN " + "PRIVATE KEY-----").contains(.privateKey))
        #expect(kinds("-----BEGIN PGP " + "PRIVATE KEY BLOCK-----").contains(.privateKey))
        #expect(!kinds("-----BEGIN PUBLIC KEY-----\nabc").contains(.privateKey))
        #expect(!kinds("-----BEGIN CERTIFICATE-----").contains(.privateKey))
    }

    @Test func jwt() {
        #expect(kinds(FakeSecrets.jwt).contains(.jwt))
        #expect(kinds("Authorization header was \(FakeSecrets.jwt) yesterday").contains(.jwt))
        #expect(!kinds("eyJ.short.token").contains(.jwt))
        #expect(!kinds("the eyJunk word").contains(.jwt))
    }

    @Test(arguments: [
        FakeSecrets.aws, FakeSecrets.github, FakeSecrets.stripe, FakeSecrets.slack,
        "AIza" + String(repeating: "aB3_-dE", count: 5),
        "glpat-" + "abcdefghij0123456789",
        "api_key = \"abcdef1234567890abcd\"",
        "export SECRET=abcdefABCDEF0123456789",
        "password: hunter2hunter2hunter2",
        "Authorization: Bearer abcdefghijklmnopqrstuvwxyz012345",
    ])
    func apiKeysAndTokens(secret: String) {
        #expect(kinds(secret).contains(.apiKey), "\(secret.prefix(12))…")
        #expect(kinds("prefix text\n\(secret)\nsuffix").contains(.apiKey))
    }

    @Test(arguments: [
        "The API key is stored in the vault", "token of appreciation", "AKIA is a prefix", "ghp_short",
        "sk_live_x", "my secret: no", "https://example.com/path/to/a/very/long/resource/name",
        "func authenticate(user: String) -> Bool",
    ])
    func ordinaryTextIsNotAnAPIKey(text: String) {
        #expect(!kinds(text, passwords: false).contains(.apiKey), "\(text)")
    }

    @Test func creditCards() {
        #expect(kinds("4111 1111 1111 1111").contains(.creditCard))
        #expect(kinds("4111-1111-1111-1111").contains(.creditCard))
        #expect(kinds("card 5555555555554444 exp 12/29").contains(.creditCard))
        #expect(kinds("378282246310005").contains(.creditCard))   // Amex, 15 digits
        #expect(kinds("6011111111111117").contains(.creditCard))
    }

    @Test(arguments: [
        "4111 1111 1111 1112",          // fails Luhn
        "1234 5678 1234 5670",          // Luhn-valid but no card network prefix
        "0000000000000000",
        "order 12345678",               // too short
        "41111111111111111111111111",   // far too long
        "+1 (415) 555-2671",
        "1700000000000",                // millisecond timestamp
        "3.14159265358979323846",
    ])
    func nonCards(text: String) {
        #expect(!kinds(text, passwords: false).contains(.creditCard), "\(text)")
    }

    @Test func luhn() {
        #expect(SensitiveDataDetector.luhn("79927398713"))
        #expect(!SensitiveDataDetector.luhn("79927398714"))
        #expect(!SensitiveDataDetector.luhn(""))
        #expect(!SensitiveDataDetector.luhn("4111x"))
    }

    @Test(arguments: ["Tr0ub4dor&3xY!", "x9$Kq2!mPz7@", "correct-Horse7_Battery!", "aB3$eF6&hI9*kL2@"])
    func likelyPasswords(text: String) {
        #expect(kinds(text) == [.password], "\(text)")
        #expect(kinds("  \(text)\n") == [.password], "surrounding whitespace is ignored")
        #expect(kinds(text, passwords: false).isEmpty)
    }

    @Test(arguments: [
        "hello", "password", "getUserById", "user_id_42", "MAX_RETRY_COUNT", "kebab-case-name",
        "https://example.com/a1B2c3", "john.doe@example.com", "v1.2.3", "1.2.3-beta.4", "file_name_v2.txt",
        "example.co.uk", "/usr/local/bin/tool2", "~/Documents/Report2.pdf", "#FF8800aa", "hello world 123A!",
        "123e4567-e89b-12d3-a456-426614174000", "2026-12-23", "12345678", "ALLCAPSWORD", "lowercaseonlyword",
        "This is a normal sentence with Numbers 123 and punctuation!",
    ])
    func notPasswords(text: String) {
        #expect(!kinds(text).contains(.password), "\(text)")
    }

    @Test func confidenceLevels() {
        #expect(!SensitiveKind.password.isHighConfidence)
        for kind in SensitiveKind.allCases where kind != .password { #expect(kind.isHighConfidence) }
        #expect(SensitiveKind.allCases.allSatisfy { !$0.displayName.isEmpty })
    }

    @Test func passwordGuessIsOnlyAFallback() {
        // A string that matches a real pattern is reported as that, not also as a password.
        #expect(kinds(FakeSecrets.github) == [.apiKey])
    }

    @Test func entropy() {
        #expect(SensitiveDataDetector.entropy("") == 0)
        #expect(SensitiveDataDetector.entropy("aaaaaaaa") == 0)
        #expect(abs(SensitiveDataDetector.entropy("abababab") - 1) < 0.0001)
        #expect(abs(SensitiveDataDetector.entropy("abcdefgh") - 3) < 0.0001)
    }

    @Test func masking() {
        let masked = SensitiveDataDetector.mask("supersecretvalue")
        #expect(masked == "su" + String(repeating: "•", count: 12) + "ue")
        #expect(!masked.contains("secret"))
        #expect(SensitiveDataDetector.mask("abc") == "••••")
        #expect(SensitiveDataDetector.mask("12345678") == "••••••••")
        let long = SensitiveDataDetector.mask(String(repeating: "x", count: 500))
        #expect(long.count == 22, "length is capped so it does not leak the secret's size")
    }

    @Test func defaultExclusionsCoverCommonPasswordManagers() {
        let ids = SensitiveDataDetector.defaultExcludedBundleIdentifiers
        for expected in ["com.1password.1password", "com.bitwarden.desktop", "com.apple.keychainaccess"] {
            #expect(ids.contains(expected))
        }
        #expect(Set(ids).count == ids.count)
    }

    @Test func hugeInputIsBounded() {
        let big = String(repeating: "lorem ipsum dolor ", count: 50_000) + FakeSecrets.aws
        // The secret lies beyond the scanned window: detection stays fast and simply does not see it.
        let clock = ContinuousClock()
        var found: Set<SensitiveKind> = []
        let elapsed = clock.measure { found = kinds(big) }
        #expect(found.isEmpty)
        #expect(elapsed < .seconds(2))
    }
}

@Suite("Automation rules")
struct RuleEngineTests {
    private func ctx(_ text: String = "", type: ContentType = .text, app: String? = nil, bundle: String? = nil,
                     files: [String] = [], sensitive: Bool = false) -> RuleContext {
        RuleContext(text: text, contentType: type, sourceApplication: app, sourceBundleIdentifier: bundle, filePaths: files, isSensitive: sensitive)
    }
    private func m(_ kind: RuleCondition.Kind, _ value: String = "", negate: Bool = false, _ c: RuleContext) -> Bool {
        RuleEngine.matches(RuleCondition(kind, value, negate: negate), c)
    }

    @Test func containsText() {
        #expect(m(.containsText, "hello", ctx("Say HELLO there")))
        #expect(m(.containsText, "cafe", ctx("un café")), "diacritic-insensitive")
        #expect(!m(.containsText, "bye", ctx("Say hello")))
        #expect(!m(.containsText, "", ctx("anything")))
    }

    @Test func regex() {
        #expect(m(.matchesRegex, "^\\d{3}-\\d{4}$", ctx("555-1234")))
        #expect(m(.matchesRegex, "^second", ctx("first\nsecond line")), "anchors match at line starts")
        #expect(!m(.matchesRegex, "^\\d+$", ctx("abc")))
        #expect(!m(.matchesRegex, "(unclosed", ctx("(unclosed")), "an invalid pattern never matches")
        #expect(!m(.matchesRegex, "(unclosed", negate: true, ctx("x")), "…not even when negated")
    }

    @Test func contentType() {
        #expect(m(.contentType, "url", ctx(type: .url)))
        #expect(m(.contentType, "link", ctx(type: .url)))
        #expect(m(.contentType, "text", ctx(type: .richText)))
        #expect(m(.contentType, "IMAGE", ctx(type: .image)))
        #expect(!m(.contentType, "image", ctx(type: .text)))
        #expect(!m(.contentType, "nonsense", ctx(type: .text)))
    }

    @Test func sourceApp() {
        #expect(m(.sourceApp, "terminal", ctx(app: "Terminal")))
        #expect(m(.sourceApp, "com.apple.Terminal", ctx(app: "Term", bundle: "com.apple.Terminal")))
        #expect(!m(.sourceApp, "Terminal", ctx(app: "Safari", bundle: "com.apple.Safari")))
        #expect(!m(.sourceApp, "Terminal", ctx()))
        #expect(!m(.sourceApp, "", ctx(app: "Terminal")))
    }

    @Test func urlDomain() {
        #expect(m(.urlDomain, "github.com", ctx("https://github.com/a/b", type: .url)))
        #expect(m(.urlDomain, "github.com", ctx("https://www.github.com/a", type: .url)))
        #expect(m(.urlDomain, "www.github.com", ctx("https://github.com/a", type: .url)))
        #expect(m(.urlDomain, "github.com", ctx("https://gist.github.com/x", type: .url)), "subdomains match")
        #expect(m(.urlDomain, "GitHub.com", ctx("https://github.com", type: .url)))
        #expect(!m(.urlDomain, "github.com", ctx("https://notgithub.com/x", type: .url)))
        #expect(!m(.urlDomain, "github.com", ctx("https://github.com.evil.example/x", type: .url)))
        #expect(!m(.urlDomain, "github.com", ctx("visit github.com today")), "only whole-URL content has a domain")
    }

    @Test func fileExtension() {
        #expect(m(.fileExtension, "pdf", ctx(type: .file, files: ["/tmp/a.txt", "/tmp/Report.PDF"])))
        #expect(m(.fileExtension, ".pdf", ctx(type: .file, files: ["/tmp/report.pdf"])))
        #expect(!m(.fileExtension, "pdf", ctx(type: .file, files: ["/tmp/pdf", "/tmp/a.pdf.zip"])))
        #expect(!m(.fileExtension, "pdf", ctx("report.pdf")))
    }

    @Test func textLength() {
        #expect(m(.textLengthAtLeast, "5", ctx("12345")))
        #expect(!m(.textLengthAtLeast, "6", ctx("12345")))
        #expect(m(.textLengthAtMost, "5", ctx("12345")))
        #expect(!m(.textLengthAtMost, "4", ctx("12345")))
        #expect(!m(.textLengthAtLeast, "many", ctx("12345")))
    }

    @Test func sensitiveAndNegation() {
        #expect(m(.isSensitive, "", ctx(sensitive: true)))
        #expect(!m(.isSensitive, "", ctx(sensitive: false)))
        #expect(m(.isSensitive, "", negate: true, ctx(sensitive: false)))
        #expect(m(.containsText, "x", negate: true, ctx("abc")))
        #expect(!m(.containsText, "a", negate: true, ctx("abc")))
    }

    @Test func matchModes() {
        let conditions = [RuleCondition(.containsText, "alpha"), RuleCondition(.sourceApp, "Terminal")]
        let all = AutomationRule(name: "all", matchMode: .all, conditions: conditions, actions: [])
        let any = AutomationRule(name: "any", matchMode: .any, conditions: conditions, actions: [])
        #expect(RuleEngine.matches(all, ctx("alpha", app: "Terminal")))
        #expect(!RuleEngine.matches(all, ctx("alpha", app: "Safari")))
        #expect(RuleEngine.matches(any, ctx("alpha", app: "Safari")))
        #expect(RuleEngine.matches(any, ctx("beta", app: "Terminal")))
        #expect(!RuleEngine.matches(any, ctx("beta", app: "Safari")))
    }

    @Test func disabledAndEmptyRulesNeverMatch() {
        var rule = AutomationRule(name: "r", conditions: [RuleCondition(.containsText, "a")], actions: [RuleAction(.pin)])
        #expect(RuleEngine.matches(rule, ctx("a")))
        rule.enabled = false
        #expect(!RuleEngine.matches(rule, ctx("a")))
        let empty = AutomationRule(name: "empty", conditions: [], actions: [RuleAction(.ignore)])
        #expect(!RuleEngine.matches(empty, ctx("a")), "a rule without conditions must not match everything")
        #expect(RuleEngine.evaluate([rule, empty], context: ctx("a")) == RuleOutcome())
    }

    @Test func evaluationMergesActionsInPriorityOrder() {
        let always = [RuleCondition(.textLengthAtLeast, "0")]
        let rules = [
            AutomationRule(id: 3, name: "third", conditions: always, actions: [RuleAction(.addTag, "c"), RuleAction(.notify, "")], priority: 2),
            AutomationRule(id: 1, name: "first", conditions: always, actions: [RuleAction(.addTag, "a"), RuleAction(.markFavorite), RuleAction(.transform, "uppercase")], priority: 0),
            AutomationRule(id: 2, name: "second", conditions: always,
                           actions: [RuleAction(.addTag, " b "), RuleAction(.addTag, "a"), RuleAction(.addToCollection, "Box"), RuleAction(.pin),
                                     RuleAction(.transform, "uppercase"), RuleAction(.transform, "bogus"), RuleAction(.notify, "Heads up")], priority: 1),
            AutomationRule(id: 4, name: "no match", conditions: [RuleCondition(.containsText, "zzz")], actions: [RuleAction(.addTag, "never")], priority: -5),
        ]
        let outcome = RuleEngine.evaluate(rules, context: ctx("hello"))
        #expect(outcome.matchedRules == ["first", "second", "third"])
        #expect(outcome.tags == ["a", "b", "c"])
        #expect(outcome.collections == ["Box"])
        #expect(outcome.favorite && outcome.pin)
        #expect(!outcome.skip)
        #expect(outcome.transforms == [.uppercase])
        #expect(outcome.notifications == ["Heads up", "third"], "an empty message falls back to the rule name")
    }

    @Test func samePriorityFallsBackToID() {
        let always = [RuleCondition(.textLengthAtLeast, "0")]
        let rules = [AutomationRule(id: 9, name: "later", conditions: always, actions: []),
                     AutomationRule(id: 2, name: "earlier", conditions: always, actions: [])]
        #expect(RuleEngine.evaluate(rules, context: ctx("x")).matchedRules == ["earlier", "later"])
    }

    @Test func ignoreStopsProcessingButExcludeDoesNot() {
        let always = [RuleCondition(.textLengthAtLeast, "0")]
        let tagRule = AutomationRule(id: 2, name: "tag", conditions: always, actions: [RuleAction(.addTag, "t")], priority: 1)
        let ignore = AutomationRule(id: 1, name: "ignore", conditions: always, actions: [RuleAction(.ignore), RuleAction(.addTag, "same-rule")], priority: 0)
        let stopped = RuleEngine.evaluate([tagRule, ignore], context: ctx("x"))
        #expect(stopped.skip)
        #expect(stopped.matchedRules == ["ignore"])
        #expect(!stopped.tags.contains("t"))

        let exclude = AutomationRule(id: 1, name: "exclude", conditions: always, actions: [RuleAction(.excludeFromHistory)], priority: 0)
        let continued = RuleEngine.evaluate([tagRule, exclude], context: ctx("x"))
        #expect(continued.skip)
        #expect(continued.matchedRules == ["exclude", "tag"])
        #expect(continued.tags == ["t"])
    }

    @Test func validation() {
        #expect(RuleEngine.validate(RuleCondition(.containsText, "x")) == nil)
        #expect(RuleEngine.validate(RuleCondition(.containsText, "  ")) != nil)
        #expect(RuleEngine.validate(RuleCondition(.matchesRegex, "a+b")) == nil)
        #expect(RuleEngine.validate(RuleCondition(.matchesRegex, "(a")) != nil)
        #expect(RuleEngine.validate(RuleCondition(.matchesRegex, "")) != nil)
        #expect(RuleEngine.validate(RuleCondition(.contentType, "image")) == nil)
        #expect(RuleEngine.validate(RuleCondition(.contentType, "hologram")) != nil)
        #expect(RuleEngine.validate(RuleCondition(.textLengthAtLeast, "10")) == nil)
        #expect(RuleEngine.validate(RuleCondition(.textLengthAtMost, "ten")) != nil)
        #expect(RuleEngine.validate(RuleCondition(.isSensitive)) == nil)
        #expect(RuleEngine.validate(RuleCondition(.urlDomain, "")) != nil)

        #expect(RuleEngine.validate(RuleAction(.addTag, "x")) == nil)
        #expect(RuleEngine.validate(RuleAction(.addTag, "")) != nil)
        #expect(RuleEngine.validate(RuleAction(.transform, "uppercase")) == nil)
        #expect(RuleEngine.validate(RuleAction(.transform, "nope")) != nil)
        #expect(RuleEngine.validate(RuleAction(.ignore)) == nil)
        #expect(RuleEngine.validate(RuleAction(.markFavorite)) == nil)
    }

    @Test func bundledExamplesAreValidAndBehave() {
        for rule in AutomationRule.examples {
            #expect(rule.conditions.allSatisfy { RuleEngine.validate($0) == nil }, "\(rule.name)")
            #expect(rule.actions.allSatisfy { RuleEngine.validate($0) == nil }, "\(rule.name)")
        }
        let examples = AutomationRule.examples
        #expect(RuleEngine.evaluate(examples, context: ctx("ls -la", app: "Terminal")).tags == ["development"])
        #expect(RuleEngine.evaluate(examples, context: ctx("https://example.com", type: .url)).collections == ["Links"])
        #expect(RuleEngine.evaluate(examples, context: ctx("mail me: a.b@example.org")).tags == ["contact"])
        #expect(RuleEngine.evaluate(examples, context: ctx(FakeSecrets.github)).skip)
        #expect(RuleEngine.evaluate(examples, context: ctx("anything", app: "1Password 7")).skip)
        #expect(RuleEngine.evaluate(examples, context: ctx("an ordinary note", app: "Notes")) == RuleOutcome())
    }

    @Test func ruleJSONRoundTrip() throws {
        let rule = AutomationRule(name: "r", matchMode: .any, conditions: [RuleCondition(.matchesRegex, "a\"b\\d", negate: true)],
                                  actions: [RuleAction(.notify, "héllo")])
        let envelope = try JSONDecoder().decode(AutomationRule.ConditionEnvelope.self, from: Data(rule.conditionsJSON.utf8))
        #expect(envelope.match == .any)
        #expect(envelope.conditions == rule.conditions)
        #expect(try JSONDecoder().decode([RuleAction].self, from: Data(rule.actionsJSON.utf8)) == rule.actions)
    }
}
