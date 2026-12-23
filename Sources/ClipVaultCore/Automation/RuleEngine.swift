import Foundation

/// What a rule can see about a clipboard capture.
public struct RuleContext: Sendable {
    public var text: String
    public var contentType: ContentType
    public var sourceApplication: String?
    public var sourceBundleIdentifier: String?
    public var filePaths: [String]
    public var isSensitive: Bool

    public init(text: String, contentType: ContentType, sourceApplication: String? = nil,
                sourceBundleIdentifier: String? = nil, filePaths: [String] = [], isSensitive: Bool = false) {
        self.text = text
        self.contentType = contentType
        self.sourceApplication = sourceApplication
        self.sourceBundleIdentifier = sourceBundleIdentifier
        self.filePaths = filePaths
        self.isSensitive = isSensitive
    }
}

/// The combined effect of every matching rule.
public struct RuleOutcome: Equatable, Sendable {
    public var tags: [String] = []
    public var collections: [String] = []
    public var favorite = false
    public var pin = false
    /// The capture must not be stored.
    public var skip = false
    public var transforms: [TextTransform] = []
    public var notifications: [String] = []
    public var matchedRules: [String] = []
}

/// Evaluates automation rules locally, in priority order.
public enum RuleEngine {
    private static let regexCache = NSCache<NSString, NSRegularExpression>()
    /// Regular expressions only see this much text, bounding worst-case matching time.
    static let regexWindow = 100_000

    static func regex(_ pattern: String) -> NSRegularExpression? {
        if let cached = regexCache.object(forKey: pattern as NSString) { return cached }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return nil }
        regexCache.setObject(regex, forKey: pattern as NSString)
        return regex
    }

    /// Returns a description of what is wrong with a condition, or `nil` if it is usable.
    public static func validate(_ condition: RuleCondition) -> String? {
        let value = condition.value.trimmingCharacters(in: .whitespaces)
        switch condition.kind {
        case .isSensitive: return nil
        case .matchesRegex:
            if value.isEmpty { return "Enter a regular expression." }
            do { _ = try NSRegularExpression(pattern: value) } catch { return "Invalid regular expression." }
            return nil
        case .contentType:
            return ContentType.matching(filter: value).isEmpty ? "Unknown content type." : nil
        case .textLengthAtLeast, .textLengthAtMost:
            return Int(value) == nil ? "Enter a whole number." : nil
        case .containsText, .sourceApp, .urlDomain, .fileExtension:
            return value.isEmpty ? "Enter a value." : nil
        }
    }

    public static func validate(_ action: RuleAction) -> String? {
        let value = action.value.trimmingCharacters(in: .whitespaces)
        switch action.kind {
        case .transform: return TextTransform(rawValue: value) == nil ? "Choose a transformation." : nil
        case .addTag, .addToCollection, .notify: return value.isEmpty ? "Enter a value." : nil
        case .markFavorite, .pin, .ignore, .excludeFromHistory: return nil
        }
    }

    public static func matches(_ condition: RuleCondition, _ context: RuleContext) -> Bool {
        let value = condition.value.trimmingCharacters(in: .whitespaces)
        let result: Bool
        switch condition.kind {
        case .containsText:
            result = !value.isEmpty && context.text.range(of: value, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        case .matchesRegex:
            guard let regex = regex(value) else { return false }
            let window = context.text.count > regexWindow ? String(context.text.prefix(regexWindow)) : context.text
            result = regex.firstMatch(in: window, range: NSRange(window.startIndex..., in: window)) != nil
        case .contentType:
            result = ContentType.matching(filter: value).contains(context.contentType)
        case .sourceApp:
            let needle = value.lowercased()
            result = !needle.isEmpty && ((context.sourceApplication?.lowercased().contains(needle) ?? false)
                || (context.sourceBundleIdentifier?.lowercased().contains(needle) ?? false))
        case .urlDomain:
            let wanted = value.lowercased().replacingOccurrences(of: "www.", with: "")
            guard !wanted.isEmpty, let host = SmartDetector.wholeURL(context.text)?.host?.lowercased() else {
                result = false
                break
            }
            let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            result = bare == wanted || bare.hasSuffix("." + wanted)
        case .fileExtension:
            let wanted = value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            result = !wanted.isEmpty && context.filePaths.contains { ($0 as NSString).pathExtension.lowercased() == wanted }
        case .textLengthAtLeast:
            result = Int(value).map { context.text.count >= $0 } ?? false
        case .textLengthAtMost:
            result = Int(value).map { context.text.count <= $0 } ?? false
        case .isSensitive:
            result = context.isSensitive
        }
        return condition.negate ? !result : result
    }

    public static func matches(_ rule: AutomationRule, _ context: RuleContext) -> Bool {
        guard rule.enabled, !rule.conditions.isEmpty else { return false }
        switch rule.matchMode {
        case .all: return rule.conditions.allSatisfy { matches($0, context) }
        case .any: return rule.conditions.contains { matches($0, context) }
        }
    }

    /// Runs `rules` in priority order and merges their actions.
    public static func evaluate(_ rules: [AutomationRule], context: RuleContext) -> RuleOutcome {
        var outcome = RuleOutcome()
        for rule in rules.sorted(by: { ($0.priority, $0.id) < ($1.priority, $1.id) }) where matches(rule, context) {
            outcome.matchedRules.append(rule.name)
            var stop = false
            for action in rule.actions {
                let value = action.value.trimmingCharacters(in: .whitespaces)
                switch action.kind {
                case .addTag: if !value.isEmpty, !outcome.tags.contains(value) { outcome.tags.append(value) }
                case .addToCollection: if !value.isEmpty, !outcome.collections.contains(value) { outcome.collections.append(value) }
                case .markFavorite: outcome.favorite = true
                case .pin: outcome.pin = true
                case .ignore:
                    outcome.skip = true
                    stop = true
                case .excludeFromHistory: outcome.skip = true
                case .transform:
                    if let transform = TextTransform(rawValue: value), !outcome.transforms.contains(transform) {
                        outcome.transforms.append(transform)
                    }
                case .notify: outcome.notifications.append(value.isEmpty ? rule.name : value)
                }
            }
            if stop { break }
        }
        return outcome
    }
}
