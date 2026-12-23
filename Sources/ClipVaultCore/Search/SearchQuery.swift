import Foundation

/// A search string broken into structured filters and free-text terms.
///
/// Supported filters: `type:`, `app:`, `is:pinned|favorite|sensitive`, `before:`, `after:`,
/// `on:`, `tag:`, `collection:`, `lang:`. Values may be quoted: `app:"Google Chrome"`.
/// A leading `-` negates a filter: `-type:image`.
public struct SearchQuery: Equatable, Sendable {
    public struct TypeFilter: Equatable, Sendable {
        public var types: [ContentType]
        public var negated: Bool
    }

    public var terms: [String] = []
    public var typeFilters: [TypeFilter] = []
    public var apps: [String] = []
    public var excludedApps: [String] = []
    public var tags: [String] = []
    public var collections: [String] = []
    public var languages: [String] = []
    public var pinned: Bool?
    public var favorite: Bool?
    public var sensitive: Bool?
    /// Items used strictly before this instant.
    public var before: Date?
    /// Items used at or after this instant.
    public var after: Date?
    /// Filters that could not be understood, reported back to the user.
    public var problems: [String] = []

    public init() {}

    public var isEmpty: Bool { self == SearchQuery() }
    public var hasFreeText: Bool { !terms.isEmpty }
    public var freeText: String { terms.joined(separator: " ") }

    public static let filterKeys = ["type", "app", "is", "before", "after", "on", "tag", "collection", "lang"]

    public init(parsing input: String, calendar: Calendar = .current, now: Date = Date()) {
        for token in SearchQuery.tokenize(input) {
            var body = token
            var negated = false
            if body.hasPrefix("-"), body.count > 1, body.contains(":") {
                negated = true
                body.removeFirst()
            }
            guard let colon = body.firstIndex(of: ":"), colon != body.startIndex else {
                terms.append(SearchQuery.unquote(token))
                continue
            }
            let key = body[..<colon].lowercased()
            let value = SearchQuery.unquote(String(body[body.index(after: colon)...]))
            guard SearchQuery.filterKeys.contains(key) else {
                // Not a filter (for example a URL or a time like 10:30): treat as text.
                terms.append(SearchQuery.unquote(token))
                continue
            }
            guard !value.isEmpty else { continue }   // still being typed

            switch key {
            case "type":
                let types = ContentType.matching(filter: value)
                if types.isEmpty { problems.append("Unknown type “\(value)”") } else { typeFilters.append(TypeFilter(types: types, negated: negated)) }
            case "app":
                if negated { excludedApps.append(value) } else { apps.append(value) }
            case "tag": tags.append(ItemStore.normalize(name: value))
            case "collection": collections.append(value)
            case "lang": languages.append(value.lowercased())
            case "is":
                switch value.lowercased() {
                case "pinned", "pin": pinned = !negated
                case "favorite", "favourite", "fav", "starred": favorite = !negated
                case "sensitive", "secret": sensitive = !negated
                case "unpinned": pinned = negated
                default: problems.append("Unknown flag “is:\(value)”")
                }
            case "before", "after", "on":
                guard let day = SearchQuery.parseDay(value, calendar: calendar, now: now) else {
                    problems.append("Unrecognised date “\(value)”")
                    continue
                }
                let nextDay = calendar.date(byAdding: .day, value: 1, to: day) ?? day
                switch key {
                case "before": before = min(before ?? .distantFuture, day)
                case "after": after = max(after ?? .distantPast, day)
                default:
                    after = max(after ?? .distantPast, day)
                    before = min(before ?? .distantFuture, nextDay)
                }
            default: break
            }
        }
    }

    /// Splits on whitespace, keeping quoted sections (and `key:"quoted value"`) together.
    static func tokenize(_ input: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        for ch in input {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch.isWhitespace && !inQuotes {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    static func unquote(_ s: String) -> String {
        s.replacingOccurrences(of: "\"", with: "")
    }

    /// Accepts `yyyy-MM-dd`, `yyyy/MM/dd`, `today`, `yesterday`, and `7d` / `2w` / `3m` (ago).
    static func parseDay(_ value: String, calendar: Calendar, now: Date) -> Date? {
        let v = value.lowercased()
        let today = calendar.startOfDay(for: now)
        switch v {
        case "today": return today
        case "yesterday": return calendar.date(byAdding: .day, value: -1, to: today)
        case "tomorrow": return calendar.date(byAdding: .day, value: 1, to: today)
        default: break
        }
        if let unit = v.last, let n = Int(v.dropLast()), n >= 0 {
            switch unit {
            case "d": return calendar.date(byAdding: .day, value: -n, to: today)
            case "w": return calendar.date(byAdding: .day, value: -7 * n, to: today)
            case "m": return calendar.date(byAdding: .month, value: -n, to: today)
            case "y": return calendar.date(byAdding: .year, value: -n, to: today)
            default: break
            }
        }
        let parts = v.split(whereSeparator: { $0 == "-" || $0 == "/" }).compactMap { Int($0) }
        guard parts.count == 3, parts[0] > 1970, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        var components = DateComponents()
        components.year = parts[0]
        components.month = parts[1]
        components.day = parts[2]
        guard let date = calendar.date(from: components),
              calendar.component(.day, from: date) == parts[2] else { return nil }
        return date
    }
}

/// What the sidebar has selected. Combined with the typed query.
public enum SearchScope: Hashable, Sendable {
    case all, pinned, favorites
    case collection(Int64)
    case tag(Int64)
    case images, links, files, code, text

    public var displayName: String {
        switch self {
        case .all: return "All Items"
        case .pinned: return "Pinned"
        case .favorites: return "Favorites"
        case .collection: return "Collection"
        case .tag: return "Tag"
        case .images: return "Images"
        case .links: return "Links"
        case .files: return "Files"
        case .code: return "Code"
        case .text: return "Text"
        }
    }

    public var symbolName: String {
        switch self {
        case .all: return "tray.full"
        case .pinned: return "pin"
        case .favorites: return "star"
        case .collection: return "folder"
        case .tag: return "tag"
        case .images: return "photo"
        case .links: return "link"
        case .files: return "doc"
        case .code: return "curlybraces"
        case .text: return "text.alignleft"
        }
    }

    var contentTypes: [ContentType]? {
        switch self {
        case .images: return [.image]
        case .links: return [.url]
        case .files: return [.file, .pdf]
        case .code: return [.code]
        case .text: return [.text, .richText, .html, .color]
        default: return nil
        }
    }
}

public enum Fuzzy {
    /// Scores how well `pattern` matches `text` as an ordered subsequence.
    /// Higher is better; `nil` means not every pattern character was found.
    /// Consecutive matches and matches at word starts are rewarded.
    public static func score(pattern: String, in text: String) -> Int? {
        let p = Array(pattern.lowercased().unicodeScalars.filter { !$0.properties.isWhitespace })
        guard !p.isEmpty else { return 0 }
        var score = 0
        var pi = 0
        var streak = 0
        var previousWasBoundary = true
        var firstMatch = -1
        var index = 0
        for scalar in text.lowercased().unicodeScalars {
            let isBoundary = !(scalar.properties.isAlphabetic || scalar.properties.numericType != nil)
            if pi < p.count, scalar == p[pi] {
                if firstMatch < 0 { firstMatch = index }
                streak += 1
                score += 1 + streak * 2 + (previousWasBoundary ? 6 : 0)
                pi += 1
            } else {
                streak = 0
            }
            previousWasBoundary = isBoundary
            index += 1
            if pi == p.count { break }
        }
        guard pi == p.count else { return nil }
        // A match spread over a very long span is noise.
        let span = index - firstMatch
        guard span <= p.count * 6 + 8 else { return nil }
        return score - span / 4
    }
}
