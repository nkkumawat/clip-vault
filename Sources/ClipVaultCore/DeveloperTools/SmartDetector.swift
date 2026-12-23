import Foundation

public enum EntityKind: String, CaseIterable, Sendable {
    case email, phone, url, ipAddress, uuid, json, jwt, apiKey, creditCard, hexColor, date, address, sql, code

    public var displayName: String {
        switch self {
        case .email: return "Email"
        case .phone: return "Phone"
        case .url: return "URL"
        case .ipAddress: return "IP address"
        case .uuid: return "UUID"
        case .json: return "JSON"
        case .jwt: return "JWT"
        case .apiKey: return "API key"
        case .creditCard: return "Card number"
        case .hexColor: return "Color"
        case .date: return "Date"
        case .address: return "Address"
        case .sql: return "SQL"
        case .code: return "Code"
        }
    }
}

public struct DetectedEntity: Equatable, Hashable, Sendable {
    public let kind: EntityKind
    public let value: String
}

/// Something the user can do with detected content. The UI executes the effect.
public struct ContextAction: Identifiable, Equatable, Sendable {
    public enum Effect: Equatable, Sendable {
        case copy(String)
        case open(URL)
        case transform(TextTransform)
        case validateJSON
    }

    public let title: String
    public let symbol: String
    public let effect: Effect
    public var id: String { title }
}

/// Deterministic, offline recognition of useful things inside copied text.
public enum SmartDetector {
    private static func regex(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: o) }

    private static let email = regex(#"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}"#)
    private static let ipv4 = regex(#"(?<![\d.])(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?![\d.])"#)
    private static let ipv6 = regex(#"(?<![\w:])(?:[0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}(?![\w:])|(?<![\w:])(?:[0-9a-fA-F]{1,4}:){1,6}:(?:[0-9a-fA-F]{1,4}:?){1,6}(?![\w:])"#)
    private static let uuid = regex(#"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"#)
    private static let hexColor = regex(#"(?<![\w&])#(?:[0-9a-fA-F]{8}|[0-9a-fA-F]{6}|[0-9a-fA-F]{3})\b"#)
    private static let dataDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue
        | NSTextCheckingResult.CheckingType.phoneNumber.rawValue
        | NSTextCheckingResult.CheckingType.date.rawValue
        | NSTextCheckingResult.CheckingType.address.rawValue)

    /// A string that is, as a whole, a web-style URL.
    public static func wholeURL(_ text: String) -> URL? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 4096, !s.contains(where: \.isWhitespace) else { return nil }
        let lower = s.lowercased()
        let hasScheme = ["http://", "https://", "ftp://", "ssh://", "file://", "mailto:", "ws://", "wss://"].contains { lower.hasPrefix($0) }
        if hasScheme {
            guard let url = URL(string: s) ?? URL(string: s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "") else { return nil }
            if lower.hasPrefix("mailto:") { return url }
            return (url.host?.isEmpty == false || url.isFileURL) ? url : nil
        }
        if lower.hasPrefix("www."), s.contains("."), let url = URL(string: "https://" + s), url.host != nil { return url }
        return nil
    }

    public static func detect(in text: String, limit: Int = 12) -> [DetectedEntity] {
        let sample = text.count > 20_000 ? String(text.prefix(20_000)) : text
        let trimmed = sample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let ns = sample as NSString
        let range = NSRange(location: 0, length: ns.length)
        var seen = Set<DetectedEntity>()
        var out: [DetectedEntity] = []
        func add(_ kind: EntityKind, _ value: String) {
            let entity = DetectedEntity(kind: kind, value: value)
            if out.count < limit, seen.insert(entity).inserted { out.append(entity) }
        }
        func addAll(_ kind: EntityKind, _ regex: NSRegularExpression, max: Int = 3) {
            for m in regex.matches(in: sample, range: range).prefix(max) { add(kind, ns.substring(with: m.range)) }
        }

        if JSONTool.isJSONContainer(trimmed) { add(.json, trimmed) }
        let sensitive = SensitiveDataDetector.detect(in: sample, includePasswords: false)
        if sensitive.contains(.jwt) { add(.jwt, "JWT") }
        if sensitive.contains(.apiKey) || sensitive.contains(.privateKey) { add(.apiKey, "secret") }
        if sensitive.contains(.creditCard) { add(.creditCard, "card") }

        var emailRanges: [NSRange] = []
        for m in email.matches(in: sample, range: range).prefix(3) {
            add(.email, ns.substring(with: m.range))
            emailRanges.append(m.range)
        }
        if let detector = dataDetector {
            for m in detector.matches(in: sample, range: range).prefix(12) {
                let value = ns.substring(with: m.range)
                switch m.resultType {
                case .link:
                    guard let url = m.url, url.scheme != "mailto",
                          !emailRanges.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) else { continue }
                    add(.url, url.absoluteString)
                case .phoneNumber:
                    // NSDataDetector happily reports long digit runs: keep plausible phone lengths only.
                    let digits = value.filter(\.isNumber).count
                    if (7...15).contains(digits), !sensitive.contains(.creditCard) { add(.phone, m.phoneNumber ?? value) }
                case .date:
                    if value.count >= 6, value.contains(where: \.isNumber) { add(.date, value) }
                case .address:
                    add(.address, value)
                default: break
                }
            }
        }
        addAll(.ipAddress, ipv4)
        addAll(.ipAddress, ipv6, max: 2)
        addAll(.uuid, uuid)
        addAll(.hexColor, hexColor)
        if let language = LanguageDetector.detect(sample) {
            if language == "sql" { add(.sql, "SQL") } else if language != "json" { add(.code, language) }
        }
        return out
    }

    /// Actions offered for an item, most relevant first.
    public static func actions(for text: String, contentType: ContentType) -> [ContextAction] {
        var actions: [ContextAction] = []
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func add(_ title: String, _ symbol: String, _ effect: ContextAction.Effect) {
            if !actions.contains(where: { $0.title == title }) { actions.append(ContextAction(title: title, symbol: symbol, effect: effect)) }
        }

        if let color = ColorValue(parsing: trimmed) {
            add("Copy HEX", "number", .copy(color.hex))
            add("Copy RGB", "paintpalette", .copy(color.rgbString))
            add("Copy HSL", "circle.lefthalf.filled", .copy(color.hslString))
        }

        for entity in detect(in: text) {
            switch entity.kind {
            case .url:
                guard let url = URL(string: entity.value) else { continue }
                add("Open URL", "safari", .open(url))
                if let host = url.host { add("Copy Domain", "globe", .copy(host)) }
                if var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.query != nil || parts.fragment != nil {
                    parts.query = nil
                    parts.fragment = nil
                    if let clean = parts.url { add("Copy URL Without Query", "scissors", .copy(clean.absoluteString)) }
                }
            case .email:
                add("Copy Email", "envelope", .copy(entity.value))
                if let url = URL(string: "mailto:\(entity.value)") { add("New Email", "square.and.pencil", .open(url)) }
            case .phone:
                add("Copy Number", "phone", .copy(entity.value))
            case .json:
                add("Format JSON", "text.alignleft", .transform(.formatJSON))
                add("Minify JSON", "arrow.down.right.and.arrow.up.left", .transform(.minifyJSON))
                add("Validate JSON", "checkmark.seal", .validateJSON)
            case .ipAddress:
                add("Copy IP Address", "network", .copy(entity.value))
            case .uuid:
                add("Copy UUID", "number.square", .copy(entity.value))
            case .hexColor:
                if let color = ColorValue(parsing: entity.value), ColorValue(parsing: trimmed) == nil {
                    add("Copy \(entity.value) as RGB", "paintpalette", .copy(color.rgbString))
                }
            case .code, .sql:
                add("Copy as Markdown Code Block", "chevron.left.forwardslash.chevron.right", .transform(.markdownCodeBlock))
            case .jwt, .apiKey, .creditCard, .date, .address:
                break
            }
        }
        // Text that is not valid JSON but looks like an attempt still gets a validator.
        if contentType.isTextual, !actions.contains(where: { $0.effect == .validateJSON }),
           trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            add("Validate JSON", "checkmark.seal", .validateJSON)
        }
        return actions
    }
}
