import Foundation

public struct RuleCondition: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case containsText, matchesRegex, contentType, sourceApp, urlDomain, fileExtension
        case textLengthAtLeast, textLengthAtMost, isSensitive

        public var displayName: String {
            switch self {
            case .containsText: return "Contains text"
            case .matchesRegex: return "Matches regular expression"
            case .contentType: return "Content type is"
            case .sourceApp: return "Source application is"
            case .urlDomain: return "URL domain is"
            case .fileExtension: return "File extension is"
            case .textLengthAtLeast: return "Text length at least"
            case .textLengthAtMost: return "Text length at most"
            case .isSensitive: return "Looks sensitive"
            }
        }

        public var needsValue: Bool { self != .isSensitive }

        public var placeholder: String {
            switch self {
            case .containsText: return "text to look for"
            case .matchesRegex: return "regular expression"
            case .contentType: return "text, image, file, url, code…"
            case .sourceApp: return "app name or bundle identifier"
            case .urlDomain: return "example.com"
            case .fileExtension: return "pdf"
            case .textLengthAtLeast, .textLengthAtMost: return "number of characters"
            case .isSensitive: return ""
            }
        }
    }

    public var id: UUID
    public var kind: Kind
    public var value: String
    public var negate: Bool

    public init(_ kind: Kind, _ value: String = "", negate: Bool = false, id: UUID = UUID()) {
        self.id = id
        self.kind = kind
        self.value = value
        self.negate = negate
    }
}

public struct RuleAction: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case addTag, addToCollection, markFavorite, pin, ignore, excludeFromHistory, transform, notify

        public var displayName: String {
            switch self {
            case .addTag: return "Add tag"
            case .addToCollection: return "Add to collection"
            case .markFavorite: return "Mark as favorite"
            case .pin: return "Pin"
            case .ignore: return "Ignore capture (stop processing rules)"
            case .excludeFromHistory: return "Exclude from history"
            case .transform: return "Save a transformed copy"
            case .notify: return "Show notification"
            }
        }

        public var needsValue: Bool {
            switch self {
            case .addTag, .addToCollection, .transform, .notify: return true
            case .markFavorite, .pin, .ignore, .excludeFromHistory: return false
            }
        }
    }

    public var id: UUID
    public var kind: Kind
    public var value: String

    public init(_ kind: Kind, _ value: String = "", id: UUID = UUID()) {
        self.id = id
        self.kind = kind
        self.value = value
    }
}

public struct AutomationRule: Identifiable, Equatable, Sendable {
    public enum MatchMode: String, Codable, CaseIterable, Sendable {
        case all, any
        public var displayName: String { self == .all ? "All conditions" : "Any condition" }
    }

    /// 0 until the rule has been saved.
    public var id: Int64
    public var name: String
    public var matchMode: MatchMode
    public var conditions: [RuleCondition]
    public var actions: [RuleAction]
    public var priority: Int
    public var enabled: Bool

    public init(id: Int64 = 0, name: String, matchMode: MatchMode = .all, conditions: [RuleCondition],
                actions: [RuleAction], priority: Int = 0, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.matchMode = matchMode
        self.conditions = conditions
        self.actions = actions
        self.priority = priority
        self.enabled = enabled
    }

    struct ConditionEnvelope: Codable {
        var match: MatchMode
        var conditions: [RuleCondition]
    }

    var conditionsJSON: String {
        let data = (try? JSONEncoder().encode(ConditionEnvelope(match: matchMode, conditions: conditions))) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    var actionsJSON: String {
        let data = (try? JSONEncoder().encode(actions)) ?? Data()
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    /// Ready-made rules offered in Settings. None are installed automatically.
    public static let examples: [AutomationRule] = [
        AutomationRule(name: "Tag Terminal copies as development",
                       conditions: [RuleCondition(.sourceApp, "Terminal")],
                       actions: [RuleAction(.addTag, "development")]),
        AutomationRule(name: "Collect links",
                       conditions: [RuleCondition(.contentType, "url")],
                       actions: [RuleAction(.addToCollection, "Links")]),
        AutomationRule(name: "Tag email addresses as contact",
                       conditions: [RuleCondition(.matchesRegex, "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}")],
                       actions: [RuleAction(.addTag, "contact")]),
        AutomationRule(name: "Never save API keys",
                       conditions: [RuleCondition(.matchesRegex, "\\b(sk_live_|ghp_|AKIA|xox[baprs]-)[A-Za-z0-9_-]{8,}")],
                       actions: [RuleAction(.ignore)]),
        AutomationRule(name: "Ignore password managers", matchMode: .any,
                       conditions: [RuleCondition(.sourceApp, "1Password"), RuleCondition(.sourceApp, "Bitwarden")],
                       actions: [RuleAction(.ignore)]),
    ]
}
