import Foundation

/// Heuristic, fully offline source-language detection.
///
/// Each language has weighted regular-expression signals; the best total wins if
/// it clears a threshold. This is deliberately conservative: prose should stay
/// "text", and an uncertain snippet is reported as no language at all.
public enum LanguageDetector {
    public static let supported = [
        "go", "python", "javascript", "typescript", "java", "swift", "kotlin", "rust", "c", "cpp",
        "sql", "bash", "json", "yaml", "xml", "html", "css", "markdown", "dockerfile", "terraform",
    ]

    public static func displayName(for language: String?) -> String {
        switch language {
        case "go": return "Go"
        case "python": return "Python"
        case "javascript": return "JavaScript"
        case "typescript": return "TypeScript"
        case "java": return "Java"
        case "swift": return "Swift"
        case "kotlin": return "Kotlin"
        case "rust": return "Rust"
        case "c": return "C"
        case "cpp": return "C++"
        case "sql": return "SQL"
        case "bash": return "Bash"
        case "json": return "JSON"
        case "yaml": return "YAML"
        case "xml": return "XML"
        case "html": return "HTML"
        case "css": return "CSS"
        case "markdown": return "Markdown"
        case "dockerfile": return "Dockerfile"
        case "terraform": return "Terraform"
        default: return "Code"
        }
    }

    public static func markdownTag(for language: String?) -> String {
        switch language {
        case nil: return ""
        case "terraform": return "hcl"
        default: return language!
        }
    }

    private struct Signal {
        let regex: NSRegularExpression
        let weight: Int
    }

    private static func signals(_ pairs: [(String, Int)], caseInsensitive: Bool = false) -> [Signal] {
        pairs.compactMap { pattern, weight in
            var options: NSRegularExpression.Options = [.anchorsMatchLines]
            if caseInsensitive { options.insert(.caseInsensitive) }
            return (try? NSRegularExpression(pattern: pattern, options: options)).map { Signal(regex: $0, weight: weight) }
        }
    }

    private static let table: [String: [Signal]] = [
        "go": signals([
            (#"^package \w+\s*$"#, 5), (#"\bfunc \w+\("#, 3), (#"\bfunc \(\w+ \*?\w+\) \w+\("#, 5), (#"\w+ := "#, 3),
            (#"\bfmt\.\w+\("#, 4), (#"^import \($"#, 4), (#"\berr != nil\b"#, 5), (#"\bgo func\b|\bchan \w+|\bdefer \w+"#, 3),
            (#"^type \w+ (struct|interface) \{"#, 5),
        ]),
        "python": signals([
            (#"^\s*def \w+\(.*\)\s*(->.*)?:\s*$"#, 5), (#"^\s*(import \w+|from [\w.]+ import \w+)"#, 3),
            (#"^\s*class \w+(\(.*\))?:\s*$"#, 4), (#"\bself\.\w+"#, 3), (#"^\s*(elif .*|else|try|except.*|finally):\s*$"#, 3),
            (#"\bprint\("#, 1), (#"__name__|__init__"#, 5), (#"^\s*(if|for|while|with) .*:\s*$"#, 2),
            (#"^\s*@\w+(\.\w+)*(\(.*\))?\s*$"#, 1), (#"\bNone\b|\bTrue\b|\bFalse\b"#, 1),
        ]),
        "javascript": signals([
            (#"\b(const|let) \w+ = "#, 2), (#"=>\s*[\{(\w]"#, 2), (#"\bfunction\s*\w*\s*\("#, 3), (#"console\.(log|error|warn)\("#, 5),
            (#"\brequire\(['"]"#, 4), (#"\b(document|window)\.\w+"#, 3), (#"^import .* from ['"]"#, 4),
            (#"===|!=="#, 2), (#"module\.exports|export default"#, 4), (#"\bawait \w+|\basync \("#, 1),
        ]),
        "typescript": signals([
            (#":\s*(string|number|boolean|any|void|unknown|never)(\[\])?\s*[;,=)\{]"#, 5), (#"\binterface \w+ (extends \w+ )?\{"#, 4),
            (#"^(export )?type \w+ = "#, 4), (#"\bas (string|number|any|unknown|const)\b"#, 3),
            (#"\b(public|private|readonly) \w+: \w+"#, 4), (#"<\w+(\[\])?>\("#, 1),
        ]),
        "java": signals([
            (#"\bpublic (static )?(final )?(class|interface|enum) \w+"#, 4), (#"System\.out\.print(ln)?\("#, 6),
            (#"^import (java|javax|org|com)\.[\w.]+;"#, 5), (#"\b(private|protected|public) (static )?(final )?[\w<>\[\]]+ \w+( =|;|\()"#, 3),
            (#"@Override\b"#, 4), (#"\bString\[\] args\b"#, 5), (#"\bnew \w+(<[\w, ]*>)?\("#, 1), (#"\bthrows \w+Exception\b"#, 3),
        ]),
        "swift": signals([
            (#"\bfunc \w+(<.*>)?\(.*\)( async)?( throws)?( -> [\w\[\]?<>:, .]+)?\s*\{"#, 3),
            (#"^import (Foundation|SwiftUI|UIKit|AppKit|Combine|XCTest|CoreData)\b"#, 7), (#"\b(guard|if) let \w+"#, 4),
            (#"@(State|Published|MainActor|objc|Binding|ObservedObject|Environment)\b"#, 5), (#"\b(struct|class|enum|extension) \w+: \w+"#, 3),
            (#"\bvar \w+: [\w\[\]?<>]+"#, 3), (#"\blet \w+(: [\w\[\]?<>]+)? = "#, 2), (#"\bself\.\w+|\bnil\b"#, 1),
            (#"\bprotocol \w+|\bfileprivate\b|\binout\b"#, 3),
        ]),
        "kotlin": signals([
            (#"\bfun \w+(<.*>)?\("#, 5), (#"\bval \w+(: [\w<>?]+)? = "#, 3), (#"\bdata class \w+"#, 6), (#"\boverride fun\b"#, 4),
            (#"^import (kotlin|kotlinx|android|androidx)\."#, 6), (#"\bwhen \(.*\) \{"#, 3), (#"\bcompanion object\b|\blateinit var\b"#, 5),
            (#"\w+\?\.\w+|\?:"#, 1),
        ]),
        "rust": signals([
            (#"\bfn \w+(<.*>)?\("#, 4), (#"\blet mut \w+"#, 5), (#"\bimpl(<.*>)? \w+"#, 4), (#"\buse (std|crate|super|self)::"#, 5),
            (#"\b(println|format|vec|panic|assert_eq)!\("#, 5), (#"\bpub (fn|struct|enum|mod|trait|use)\b"#, 4),
            (#"-> (Result|Option|Self|Vec)<?"#, 3), (#"&mut \w+|&str\b|&self\b"#, 3), (#"#\[(derive|cfg|test)"#, 5),
        ]),
        "c": signals([
            (#"#include <[\w/]+\.h>"#, 5), (#"\bint main\s*\("#, 4), (#"\b(printf|scanf|malloc|free|sizeof|strlen|memcpy)\("#, 3),
            (#"^\s*#(define|ifdef|ifndef|endif)\b"#, 3), (#"\b(char|int|void|float|double|long|unsigned) \*?\w+\s*\([^)]*\)\s*\{"#, 3),
            (#"\btypedef struct\b|\bstruct \w+ \*"#, 4), (#"->\w+"#, 1),
        ]),
        "cpp": signals([
            (#"#include <(iostream|vector|string|map|memory|algorithm|unordered_map|set)>"#, 7), (#"\bstd::\w+"#, 5),
            (#"\b(cout|cerr) <<|\bcin >>"#, 5), (#"\btemplate\s*<"#, 5), (#"\bnullptr\b|\bconstexpr\b|\bnamespace \w+"#, 4),
            (#"\b(public|private|protected):\s*$"#, 4), (#"\bclass \w+( : (public|private) \w+)? \{"#, 2),
        ]),
        "sql": signals([
            (#"^\s*SELECT\b[\s\S]{1,2000}?\bFROM\b"#, 7), (#"\bINSERT INTO\s+[\w."`]+"#, 7), (#"\bUPDATE\s+[\w."`]+\s+SET\b"#, 7),
            (#"\bCREATE\s+(OR REPLACE\s+)?(TABLE|INDEX|VIEW|DATABASE|UNIQUE INDEX)\b"#, 7), (#"\bDELETE FROM\s+[\w."`]+"#, 7),
            (#"\bALTER TABLE\s+[\w."`]+"#, 7), (#"\b(LEFT |RIGHT |INNER |OUTER |CROSS )?JOIN\s+[\w."`]+\s+(AS\s+)?\w*\s*ON\b"#, 4),
            (#"\bGROUP BY\b|\bORDER BY\b"#, 2), (#"\bWHERE\s+[\w."`]+\s*(=|<|>|IN|LIKE|IS)\b"#, 2), (#"^\s*WITH \w+ AS \("#, 6),
        ], caseInsensitive: true),
        "bash": signals([
            (#"\A#!.*\b(ba|z|da|k)?sh\b"#, 9),
            (#"^\s*(sudo|brew|npm|npx|yarn|pnpm|pip3?|git|docker|kubectl|curl|wget|chmod|chown|ssh|scp|apt(-get)?|systemctl) [\w./-]"#, 4),
            (#"^\s*(if \[\[? |then\s*$|fi\s*$|done\s*$|esac\s*$|for \w+ in )"#, 4), (#" \| (grep|awk|sed|xargs|sort|head|tail|wc|jq|cut|tee)\b"#, 4),
            (#"\$\{\w+[:#%/-]?[^}]*\}|\$\(\w+"#, 3), (#"^\s*export \w+="#, 4), (#" (&&|\|\|) \w+"#, 1), (#"\s--?[a-zA-Z][\w-]*"#, 1),
            (#"^\s*(echo|cd|mkdir|rm|cp|mv|ls|cat|touch|source) [\w.~/"'$-]"#, 2), (#"2>&1|>/dev/null"#, 4),
        ]),
        "css": signals([
            (#"[.#]?[\w-]+(\s*[,>+~]\s*[.#]?[\w-]+)*\s*\{\s*[\w-]+\s*:[^{}]+\}"#, 5),
            (#"\b(color|margin|padding|display|font-size|font-family|background(-color)?|border(-radius)?|width|height|position|flex)\s*:\s*[^;\n]+;"#, 3),
            (#"@(media|import|keyframes|font-face|supports)\b"#, 4), (#"!important"#, 3), (#"\d(px|rem|em|vh|vw|%);"#, 2),
        ]),
        "markdown": signals([
            (#"^#{1,6} \S"#, 3), (#"\[[^\]\n]+\]\([^)\n]+\)"#, 3), (#"^```"#, 4), (#"\*\*[^*\n]+\*\*"#, 2),
            (#"^\s*[-*+] \S"#, 1), (#"^> \S"#, 1), (#"^\d+\. \S"#, 1), (#"^\|.+\|\s*$"#, 2), (#"^(-{3,}|\*{3,})\s*$"#, 1),
        ]),
        "dockerfile": signals([
            (#"^FROM [\w./:@-]+( AS \w+)?\s*$"#, 6), (#"^(RUN|CMD|ENTRYPOINT) .+"#, 3), (#"^(COPY|ADD) \S+ \S+"#, 3),
            (#"^(WORKDIR|EXPOSE|ENV|ARG|USER|VOLUME|LABEL|HEALTHCHECK) \S+"#, 3),
        ]),
        "terraform": signals([
            (#"^(resource|data) "[\w-]+" "[\w-]+" \{"#, 8), (#"^(module|provider|variable|output) "[\w-]+" \{"#, 7),
            (#"^terraform \{"#, 7), (#"^locals \{"#, 5), (#"\b(var|local|module|data)\.\w+"#, 2), (#"^\s*\w+\s+=\s+.+$"#, 1),
        ]),
    ]

    private static let threshold = 6

    /// Returns a language identifier from `supported`, or `nil` if the text does not look like code.
    public static func detect(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return nil }
        let sample = String(trimmed.prefix(6000))

        if JSONTool.isJSONContainer(trimmed.count <= 2_000_000 ? trimmed : sample), trimmed.count > 2 { return "json" }
        if let markup = detectMarkup(sample) { return markup }

        let range = NSRange(sample.startIndex..., in: sample)
        var scores: [String: Int] = [:]
        for (language, signals) in table {
            var total = 0
            for signal in signals where signal.regex.firstMatch(in: sample, range: range) != nil {
                total += signal.weight
            }
            scores[language] = total
        }

        // TypeScript and C++ are supersets: they inherit their base language's evidence
        // but need some evidence of their own.
        let tsOwn = scores["typescript"] ?? 0
        scores["typescript"] = tsOwn >= 4 ? tsOwn + (scores["javascript"] ?? 0) : 0
        let cppOwn = scores["cpp"] ?? 0
        scores["cpp"] = cppOwn >= 4 ? cppOwn + (scores["c"] ?? 0) : 0

        if let best = scores.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), best.value >= threshold {
            // Markdown that merely embeds code should not beat a clear code result.
            return best.key
        }
        if looksLikeYAML(sample) { return "yaml" }
        return nil
    }

    private static let htmlHint = try! NSRegularExpression(
        pattern: #"<!DOCTYPE html|<(html|head|body|div|span|p|a|img|script|style|ul|li|table|h[1-6]|form|input|button|br|meta|link)\b"#,
        options: [.caseInsensitive])
    private static let tagPair = try! NSRegularExpression(pattern: #"<([A-Za-z_][\w:.-]*)(\s[^<>]*)?>[\s\S]*</\1\s*>|<[A-Za-z_][\w:.-]*(\s[^<>]*)?/>"#)

    private static func detectMarkup(_ sample: String) -> String? {
        guard sample.hasPrefix("<"), sample.hasSuffix(">") || sample.count >= 6000 else { return nil }
        let range = NSRange(sample.startIndex..., in: sample)
        if htmlHint.firstMatch(in: sample, range: range) != nil { return "html" }
        if sample.hasPrefix("<?xml") || tagPair.firstMatch(in: sample, range: range) != nil { return "xml" }
        return nil
    }

    private static let yamlLine = try! NSRegularExpression(pattern: #"^\s*(- )?[\w."'/-]+:( .*)?$|^\s*- \S.*$|^---\s*$|^\s*#.*$"#)
    private static let yamlKey = try! NSRegularExpression(pattern: #"^\s*(- )?[\w."'/-]+:( .*)?$"#)

    private static func looksLikeYAML(_ sample: String) -> Bool {
        let lines = sample.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count >= 3 else { return false }
        var yamlish = 0, keys = 0, nested = false
        for line in lines {
            let r = NSRange(line.startIndex..., in: line)
            if yamlLine.firstMatch(in: line, range: r) != nil { yamlish += 1 }
            if yamlKey.firstMatch(in: line, range: r) != nil {
                keys += 1
                if line.hasPrefix(" ") || line.hasSuffix(":") { nested = true }
            }
        }
        // Require structure (nesting or a document marker) so "Name: value" prose lists are not YAML.
        return yamlish == lines.count && keys >= 3 && (nested || lines.first == "---")
    }
}
