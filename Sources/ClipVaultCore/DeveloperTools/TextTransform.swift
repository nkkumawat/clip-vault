import Foundation

public enum TransformError: Error, LocalizedError, Equatable {
    case invalidJSON(String)
    case invalidBase64
    case invalidPercentEncoding

    public var errorDescription: String? {
        switch self {
        case .invalidJSON(let why): return "Not valid JSON: \(why)"
        case .invalidBase64: return "The text is not valid Base64."
        case .invalidPercentEncoding: return "The text is not valid percent-encoding."
        }
    }
}

/// Pure text transformations. They return a new string and never modify history:
/// callers copy the result or store it as a separate entry.
public enum TextTransform: String, CaseIterable, Codable, Sendable {
    case formatJSON, minifyJSON, escapeJSON, unescapeJSON
    case base64Encode, base64Decode, urlEncode, urlDecode
    case lowercase, uppercase, titleCase, camelCase, snakeCase, kebabCase
    case markdownCodeBlock, removeDuplicateLines, sortLines, trimWhitespace

    public var displayName: String {
        switch self {
        case .formatJSON: return "Format JSON (pretty-print)"
        case .minifyJSON: return "Minify JSON"
        case .escapeJSON: return "Escape as JSON string"
        case .unescapeJSON: return "Unescape JSON string"
        case .base64Encode: return "Encode Base64"
        case .base64Decode: return "Decode Base64"
        case .urlEncode: return "URL encode"
        case .urlDecode: return "URL decode"
        case .lowercase: return "lowercase"
        case .uppercase: return "UPPERCASE"
        case .titleCase: return "Title Case"
        case .camelCase: return "camelCase"
        case .snakeCase: return "snake_case"
        case .kebabCase: return "kebab-case"
        case .markdownCodeBlock: return "Markdown code block"
        case .removeDuplicateLines: return "Remove duplicate lines"
        case .sortLines: return "Sort lines"
        case .trimWhitespace: return "Trim whitespace"
        }
    }

    public enum Group: String, CaseIterable, Sendable {
        case json = "JSON", encoding = "Encoding", letterCase = "Case", lines = "Lines & Formatting"
    }

    public var group: Group {
        switch self {
        case .formatJSON, .minifyJSON, .escapeJSON, .unescapeJSON: return .json
        case .base64Encode, .base64Decode, .urlEncode, .urlDecode: return .encoding
        case .lowercase, .uppercase, .titleCase, .camelCase, .snakeCase, .kebabCase: return .letterCase
        case .markdownCodeBlock, .removeDuplicateLines, .sortLines, .trimWhitespace: return .lines
        }
    }

    public func apply(to text: String, language: String? = nil) throws -> String {
        switch self {
        case .formatJSON: return try JSONTool.format(text)
        case .minifyJSON: return try JSONTool.minify(text)
        case .escapeJSON: return JSONTool.escape(text)
        case .unescapeJSON: return try JSONTool.unescape(text)
        case .base64Encode: return Data(text.utf8).base64EncodedString()
        case .base64Decode:
            var cleaned = text.filter { !$0.isWhitespace }
                .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while cleaned.count % 4 != 0 { cleaned.append("=") }
            guard let data = Data(base64Encoded: cleaned), let string = String(data: data, encoding: .utf8) else {
                throw TransformError.invalidBase64
            }
            return string
        case .urlEncode:
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
        case .urlDecode:
            guard let decoded = text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding else {
                throw TransformError.invalidPercentEncoding
            }
            return decoded
        case .lowercase: return text.lowercased()
        case .uppercase: return text.uppercased()
        case .titleCase: return text.capitalized
        case .camelCase: return TextTransform.mapLines(text) { line in
            let words = TextTransform.words(in: line)
            guard let first = words.first else { return line }
            return first.lowercased() + words.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined()
        }
        case .snakeCase: return TextTransform.mapLines(text) { line in
            let words = TextTransform.words(in: line)
            return words.isEmpty ? line : words.map { $0.lowercased() }.joined(separator: "_")
        }
        case .kebabCase: return TextTransform.mapLines(text) { line in
            let words = TextTransform.words(in: line)
            return words.isEmpty ? line : words.map { $0.lowercased() }.joined(separator: "-")
        }
        case .markdownCodeBlock:
            // Use a fence longer than any backtick run inside the text.
            var longest = 0, run = 0
            for ch in text { run = ch == "`" ? run + 1 : 0; longest = max(longest, run) }
            let fence = String(repeating: "`", count: max(3, longest + 1))
            let tag = LanguageDetector.markdownTag(for: language)
            return "\(fence)\(tag)\n\(text.hasSuffix("\n") ? String(text.dropLast()) : text)\n\(fence)"
        case .removeDuplicateLines:
            var seen = Set<Substring>()
            return TextTransform.lines(text)
                .filter { seen.insert($0).inserted }.joined(separator: "\n")
        case .sortLines:
            return TextTransform.lines(text)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }.joined(separator: "\n")
        case .trimWhitespace:
            return TextTransform.lines(text)
                .map { line -> String in
                    var s = Substring(line)
                    while let last = s.last, last == " " || last == "\t" || last == "\r" { s.removeLast() }
                    return String(s)
                }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public static func generateUUID() -> String { UUID().uuidString.lowercased() }

    /// Splits into lines. CRLF is one grapheme in Swift, so it needs to be matched explicitly;
    /// results are re-joined with `\n`.
    static func lines(_ text: String) -> [Substring] {
        text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
    }

    private static func mapLines(_ text: String, _ body: (String) -> String) -> String {
        TextTransform.lines(text).map { body(String($0)) }.joined(separator: "\n")
    }

    /// Splits an identifier or phrase into words: `fooBar_baz qux` → foo, Bar, baz, qux.
    static func words(in text: String) -> [String] {
        var words: [String] = []
        var current = ""
        let chars = Array(text)
        for (i, ch) in chars.enumerated() {
            if !(ch.isLetter || ch.isNumber) {
                if !current.isEmpty { words.append(current); current = "" }
                continue
            }
            if ch.isUppercase, let prev = current.last {
                let nextIsLower = i + 1 < chars.count && chars[i + 1].isLowercase
                if prev.isLowercase || prev.isNumber || (prev.isUppercase && nextIsLower) {
                    words.append(current)
                    current = ""
                }
            }
            current.append(ch)
        }
        if !current.isEmpty { words.append(current) }
        return words
    }
}

/// JSON helpers that keep key order and number spelling exactly as written.
public enum JSONTool {
    /// Returns `nil` when `text` is valid JSON, otherwise a description of the problem.
    public static func validate(_ text: String) -> String? {
        do {
            _ = try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
            // Foundation tolerates trailing commas on recent systems; RFC 8259 does not.
            return hasTrailingComma(text) ? "Trailing comma before a closing bracket." : nil
        } catch {
            let ns = error as NSError
            return (ns.userInfo[NSDebugDescriptionErrorKey] as? String) ?? ns.localizedDescription
        }
    }

    /// True when a `,` outside a string is followed (ignoring whitespace) by `}` or `]`.
    private static func hasTrailingComma(_ text: String) -> Bool {
        var inString = false, escaped = false, pendingComma = false
        for ch in text.unicodeScalars {
            if inString {
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
                continue
            }
            if ch == " " || ch == "\n" || ch == "\r" || ch == "\t" { continue }
            if pendingComma, ch == "}" || ch == "]" { return true }
            pendingComma = ch == ","
            if ch == "\"" { inString = true }
        }
        return false
    }

    public static func isJSONContainer(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = t.first, let last = t.last else { return false }
        guard (first == "{" && last == "}") || (first == "[" && last == "]") else { return false }
        return validate(t) == nil
    }

    public static func format(_ text: String, indent: String = "  ") throws -> String {
        try rewrite(text, indent: indent)
    }

    public static func minify(_ text: String) throws -> String {
        try rewrite(text, indent: nil)
    }

    private static func rewrite(_ text: String, indent: String?) throws -> String {
        if let problem = validate(text) { throw TransformError.invalidJSON(problem) }
        let chars = Array(text)
        var out = ""
        out.reserveCapacity(chars.count)
        var depth = 0
        var i = 0

        func pad() {
            guard let indent else { return }
            out.append("\n")
            out.append(String(repeating: indent, count: max(0, depth)))
        }
        func nextSignificant(after index: Int) -> Character? {
            var j = index + 1
            while j < chars.count, chars[j].isWhitespace { j += 1 }
            return j < chars.count ? chars[j] : nil
        }

        while i < chars.count {
            let ch = chars[i]
            if ch == "\"" {
                // Copy string literals verbatim, including escapes.
                out.append(ch)
                i += 1
                var escaped = false
                while i < chars.count {
                    let c = chars[i]
                    out.append(c)
                    i += 1
                    if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { break }
                }
                continue
            }
            if ch.isWhitespace { i += 1; continue }
            switch ch {
            case "{", "[":
                out.append(ch)
                let closer: Character = ch == "{" ? "}" : "]"
                if nextSignificant(after: i) == closer {
                    out.append(closer)
                    i += 1
                    while i < chars.count, chars[i] != closer { i += 1 }
                } else {
                    depth += 1
                    pad()
                }
            case "}", "]":
                depth -= 1
                pad()
                out.append(ch)
            case ",":
                out.append(ch)
                pad()
            case ":":
                out.append(indent == nil ? ":" : ": ")
            default:
                out.append(ch)
            }
            i += 1
        }
        return out
    }

    /// Escapes text for use inside a JSON string literal (without surrounding quotes).
    public static func escape(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 { out += String(format: "\\u%04x", scalar.value) } else { out.unicodeScalars.append(scalar) }
            }
        }
        return out
    }

    public static func unescape(_ text: String) throws -> String {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !(body.count >= 2 && body.hasPrefix("\"") && body.hasSuffix("\"")) { body = "\"\(body)\"" }
        guard let value = try? JSONSerialization.jsonObject(with: Data(body.utf8), options: [.fragmentsAllowed]) as? String else {
            throw TransformError.invalidJSON("not a JSON string literal")
        }
        return value
    }
}
