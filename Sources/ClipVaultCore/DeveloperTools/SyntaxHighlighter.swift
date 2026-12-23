import Foundation

public enum SyntaxTokenKind: String, Sendable {
    case keyword, string, comment, number, type
}

public struct SyntaxToken: Equatable, Sendable {
    public let range: NSRange
    public let kind: SyntaxTokenKind
}

/// A small regex-based tokenizer for previews. It aims for readable colouring,
/// not full parsing, and only looks at the first `maxLength` UTF-16 units.
public enum SyntaxHighlighter {
    public static let maxLength = 30_000

    private struct Grammar {
        let regex: NSRegularExpression
        let kinds: [SyntaxTokenKind]
    }

    private static let lock = NSLock()
    private static var cache: [String: Grammar] = [:]

    private static let doubleQuoted = #""(?:\\.|[^"\\\n])*""#
    private static let singleQuoted = #"'(?:\\.|[^'\\\n])*'"#
    private static let backtick = #"`(?:\\.|[^`\\])*`"#
    private static let number = #"\b(?:0[xX][0-9a-fA-F_]+|\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#
    private static let typeName = #"\b[A-Z][A-Za-z0-9_]*\b"#
    private static let slashComments = #"//[^\n]*|/\*[\s\S]*?\*/"#
    private static let hashComment = #"#[^\n]*"#

    private static let keywords: [String: String] = [
        "go": "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var nil true false",
        "python": "False None True and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield self",
        "javascript": "async await break case catch class const continue debugger default delete do else export extends finally for from function if import in instanceof let new of return static super switch this throw try typeof var void while yield null undefined true false",
        "typescript": "abstract any as async await boolean break case catch class const continue declare default delete do else enum export extends finally for from function if implements import in instanceof interface keyof let namespace never new number of private protected public readonly return static string super switch this throw try type typeof unknown var void while yield null undefined true false",
        "java": "abstract assert boolean break byte case catch char class const continue default do double else enum extends final finally float for if implements import instanceof int interface long native new package private protected public return short static super switch synchronized this throw throws transient try var void volatile while null true false",
        "swift": "actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough fileprivate final for func guard if import in indirect init inout internal is lazy let mutating nonisolated open operator override private protocol public repeat rethrows return self some static struct subscript super switch throw throws try typealias var weak where while nil true false",
        "kotlin": "abstract as break by catch class companion const continue data do else enum false final finally for fun if import in interface internal is lateinit null object open override package private protected public return sealed super suspend this throw true try typealias val var when while",
        "rust": "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while",
        "c": "auto break case char const continue default do double else enum extern float for goto if inline int long register return short signed sizeof static struct switch typedef union unsigned void volatile while NULL",
        "cpp": "alignas auto bool break case catch char class const constexpr continue default delete do double else enum explicit extern false float for friend if inline int long mutable namespace new noexcept nullptr operator override private protected public return short signed sizeof static struct switch template this throw true try typedef typename union unsigned using virtual void volatile while",
        "sql": "add all alter and as asc begin between by case check column commit constraint create cross database default delete desc distinct drop else end exists foreign from full group having if in index inner insert into is join key left like limit not null offset on or order outer primary references right rollback select set table then union unique update values view when where with",
        "bash": "case do done elif else esac export fi for function if in local readonly return select then until while echo cd exit source alias unset",
        "terraform": "resource data module provider variable output locals terraform for_each count depends_on lifecycle true false null",
        "dockerfile": "FROM RUN CMD LABEL EXPOSE ENV ADD COPY ENTRYPOINT VOLUME USER WORKDIR ARG ONBUILD STOPSIGNAL HEALTHCHECK SHELL AS",
        "css": "important inherit initial unset none auto",
    ]

    private static func grammar(for language: String) -> Grammar? {
        lock.lock(); defer { lock.unlock() }
        if let cached = cache[language] { return cached }

        var parts: [(String, SyntaxTokenKind)] = []
        var options: NSRegularExpression.Options = [.anchorsMatchLines]
        func keywordPattern(_ lang: String) -> String {
            let words = (keywords[lang] ?? "").split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
            return #"\b(?:"# + words.joined(separator: "|") + #")\b"#
        }

        switch language {
        case "go", "javascript", "typescript":
            parts = [(slashComments, .comment), ("\(doubleQuoted)|\(singleQuoted)|\(backtick)", .string),
                     (number, .number), (keywordPattern(language), .keyword), (typeName, .type)]
        case "java", "swift", "kotlin", "rust", "c", "cpp":
            parts = [(slashComments, .comment), (#""""[\s\S]*?"""|"# + "\(doubleQuoted)|\(singleQuoted)", .string),
                     (number, .number), (keywordPattern(language), .keyword), (#"[@#]\w+"#, .type), (typeName, .type)]
        case "python":
            parts = [(hashComment, .comment), (#""""[\s\S]*?"""|'''[\s\S]*?'''|"# + "\(doubleQuoted)|\(singleQuoted)", .string),
                     (number, .number), (keywordPattern(language), .keyword), (#"@[\w.]+"#, .type), (typeName, .type)]
        case "bash":
            parts = [(#"(?<![\w$])#[^\n]*"#, .comment), ("\(doubleQuoted)|\(singleQuoted)", .string),
                     (#"\$\{[^}]*\}|\$\w+"#, .type), (number, .number), (keywordPattern(language), .keyword)]
        case "dockerfile":
            parts = [(hashComment, .comment), ("\(doubleQuoted)|\(singleQuoted)", .string),
                     (#"^\s*(?:"# + (keywords[language] ?? "").split(separator: " ").joined(separator: "|") + #")\b"#, .keyword),
                     (#"\$\{[^}]*\}|\$\w+"#, .type)]
        case "terraform":
            parts = [(#"#[^\n]*|"# + slashComments, .comment), (doubleQuoted, .string), (number, .number), (keywordPattern(language), .keyword)]
        case "sql":
            options.insert(.caseInsensitive)
            parts = [(#"--[^\n]*|/\*[\s\S]*?\*/"#, .comment), ("\(singleQuoted)|\(doubleQuoted)", .string),
                     (number, .number), (keywordPattern(language), .keyword)]
        case "json":
            parts = [(doubleQuoted + #"(?=\s*:)"#, .type), (doubleQuoted, .string),
                     (#"-?\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#, .number), (#"\b(?:true|false|null)\b"#, .keyword)]
        case "yaml":
            parts = [(#"(?<![\w"'])#[^\n]*"#, .comment), (#"^\s*(?:- )?[\w."'/-]+(?=:(?:\s|$))"#, .type),
                     ("\(doubleQuoted)|\(singleQuoted)", .string), (number, .number), (#"\b(?:true|false|null|yes|no)\b"#, .keyword)]
        case "xml", "html":
            parts = [(#"<!--[\s\S]*?-->"#, .comment), ("\(doubleQuoted)|\(singleQuoted)", .string),
                     (#"</?[A-Za-z_][\w:.-]*|/?>"#, .keyword), (#"\b[\w:-]+(?==)"#, .type)]
        case "css":
            parts = [(#"/\*[\s\S]*?\*/"#, .comment), ("\(doubleQuoted)|\(singleQuoted)", .string),
                     (#"#[0-9a-fA-F]{3,8}\b|\b\d+(?:\.\d+)?(?:px|rem|em|vh|vw|%|s|ms|deg)?"#, .number),
                     (#"[\w-]+(?=\s*:)"#, .type), (#"@[\w-]+|[.#][\w-]+"#, .keyword)]
        case "markdown":
            parts = [(#"^```[\s\S]*?^```|`[^`\n]+`"#, .string), (#"^#{1,6} [^\n]*"#, .keyword),
                     (#"\[[^\]\n]+\]\([^)\n]+\)"#, .type), (#"\*\*[^*\n]+\*\*"#, .number), (#"^> [^\n]*"#, .comment)]
        default:
            return nil
        }

        let pattern = parts.map { "(\($0.0))" }.joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let grammar = Grammar(regex: regex, kinds: parts.map(\.1))
        cache[language] = grammar
        return grammar
    }

    public static func tokens(for text: String, language: String?) -> [SyntaxToken] {
        guard let language, let grammar = grammar(for: language) else { return [] }
        let ns = text as NSString
        let range = NSRange(location: 0, length: min(ns.length, maxLength))
        var tokens: [SyntaxToken] = []
        grammar.regex.enumerateMatches(in: text, range: range) { match, _, _ in
            guard let match else { return }
            for (i, kind) in grammar.kinds.enumerated() where match.range(at: i + 1).location != NSNotFound {
                tokens.append(SyntaxToken(range: match.range(at: i + 1), kind: kind))
                break
            }
        }
        return tokens
    }
}
