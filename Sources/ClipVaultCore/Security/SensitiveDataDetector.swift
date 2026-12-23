import Foundation

public enum SensitiveKind: String, CaseIterable, Codable, Sendable {
    case privateKey, jwt, apiKey, creditCard, password

    public var displayName: String {
        switch self {
        case .privateKey: return "Private key"
        case .jwt: return "JWT token"
        case .apiKey: return "API key or access token"
        case .creditCard: return "Card-like number"
        case .password: return "Possible password"
        }
    }

    /// `password` is a guess from the text's shape, so it is treated more gently
    /// than the pattern-backed kinds (it is masked but not auto-expired by default).
    public var isHighConfidence: Bool { self != .password }
}

/// Pattern- and heuristic-based detection of secrets in copied text.
///
/// This is best effort. It will miss secrets it has no pattern for and can flag
/// harmless text; it is a safety net, not a guarantee.
public enum SensitiveDataDetector {
    private static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static let privateKey = regex(#"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?-----"#)
    private static let jwt = regex(#"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"#)
    private static let apiKeys: [NSRegularExpression] = [
        regex(#"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#),                                   // AWS access key id
        regex(#"\bgh[pousr]_[A-Za-z0-9]{36,}\b"#),                                  // GitHub tokens
        regex(#"\bgithub_pat_[A-Za-z0-9_]{40,}\b"#),
        regex(#"\bxox[baprs]-[A-Za-z0-9-]{10,}\b"#),                                // Slack
        regex(#"\b(?:sk|rk|pk)_(?:live|test)_[A-Za-z0-9]{16,}\b"#),                 // Stripe
        regex(#"\bsk-(?:proj-|ant-)?[A-Za-z0-9_-]{20,}\b"#),                        // OpenAI / Anthropic style
        regex(#"\bAIza[0-9A-Za-z_-]{35}\b"#),                                       // Google API key
        regex(#"\bglpat-[A-Za-z0-9_-]{20,}\b"#),                                    // GitLab
        regex(#"\bnpm_[A-Za-z0-9]{36}\b"#),
        regex(#"\bSG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}\b"#),                  // SendGrid
        regex(#"(?i)\b(?:api[_-]?key|secret|token|passwd|password|access[_-]?key|auth)\b["']?\s*[:=]\s*["']?[A-Za-z0-9_\-./+=]{12,}"#),
        regex(#"(?i)\bBearer\s+[A-Za-z0-9_\-.=+/]{20,}"#),
    ]
    private static let cardCandidate = regex(#"(?<![\d.])(?:\d[ -]?){12,18}\d(?![\d.])"#)

    public static func detect(in text: String, includePasswords: Bool = true) -> Set<SensitiveKind> {
        var kinds = Set<SensitiveKind>()
        let sample = text.count > 200_000 ? String(text.prefix(200_000)) : text
        let range = NSRange(sample.startIndex..., in: sample)

        if privateKey.firstMatch(in: sample, range: range) != nil { kinds.insert(.privateKey) }
        if jwt.firstMatch(in: sample, range: range) != nil { kinds.insert(.jwt) }
        if apiKeys.contains(where: { $0.firstMatch(in: sample, range: range) != nil }) { kinds.insert(.apiKey) }
        if containsCardNumber(sample) { kinds.insert(.creditCard) }
        if includePasswords, kinds.isEmpty, looksLikePassword(sample) { kinds.insert(.password) }
        return kinds
    }

    static func containsCardNumber(_ text: String) -> Bool {
        let ns = text as NSString
        for match in cardCandidate.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let digits = ns.substring(with: match.range).filter(\.isNumber)
            if (13...19).contains(digits.count), luhn(digits), hasCardPrefix(digits) { return true }
        }
        return false
    }

    /// Major card network prefixes: avoids flagging arbitrary Luhn-valid numbers.
    private static func hasCardPrefix(_ digits: String) -> Bool {
        guard let two = Int(digits.prefix(2)), let four = Int(digits.prefix(4)) else { return false }
        if digits.hasPrefix("4") { return true }                          // Visa
        if (51...55).contains(two) || (2221...2720).contains(four) { return true } // Mastercard
        if two == 34 || two == 37 { return true }                         // Amex
        if four == 6011 || two == 65 || two == 62 { return true }         // Discover / UnionPay
        if two == 35 || two == 36 || two == 38 || two == 30 { return true } // JCB / Diners
        if two == 60 || two == 81 || two == 82 || two == 50 { return true } // RuPay / Maestro
        return false
    }

    public static func luhn(_ digits: String) -> Bool {
        var sum = 0
        var double = false
        for ch in digits.reversed() {
            guard var d = ch.wholeNumberValue else { return false }
            if double {
                d *= 2
                if d > 9 { d -= 9 }
            }
            sum += d
            double.toggle()
        }
        return sum % 10 == 0 && !digits.isEmpty
    }

    /// A single token with no whitespace, mixed character classes and high entropy.
    static func looksLikePassword(_ text: String) -> Bool {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (8...72).contains(s.count), !s.contains(where: \.isWhitespace) else { return false }
        // Structured text (JSON, code, markup, lists, key=value) is not a password, however
        // dense it looks. Passwords containing these characters are missed on purpose:
        // a wrong "password" flag on ordinary text is the worse error for a guess.
        if s.contains(where: { "\"'`{}[]()<>,;|\\=".contains($0) }) { return false }
        // Things that are clearly something else.
        if s.contains("://") || s.hasPrefix("/") || s.hasPrefix("~") || s.hasPrefix("#") { return false }
        if s.range(of: #"^[\w.+-]+@[\w-]+\.[\w.-]+$"#, options: .regularExpression) != nil { return false }
        if s.range(of: #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-"#, options: .regularExpression) != nil { return false }
        if s.range(of: #"^[\w-]+(\.[\w-]+)+$"#, options: .regularExpression) != nil { return false }  // file.name, domain.tld
        if s.range(of: #"^v?\d+(\.\d+)+"#, options: .regularExpression) != nil { return false }          // versions

        let hasLower = s.contains(where: \.isLowercase)
        let hasUpper = s.contains(where: \.isUppercase)
        let hasDigit = s.contains(where: \.isNumber)
        let hasSymbol = s.contains(where: { !$0.isLetter && !$0.isNumber })
        let classes = [hasLower, hasUpper, hasDigit, hasSymbol].filter { $0 }.count
        guard classes >= 3, hasDigit else { return false }
        // camelCase / snake_case identifiers and paths are common false positives.
        if !hasSymbol && s.count < 12 { return false }
        if hasSymbol, s.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "/" || $0 == "." || $0 == ":" }),
           entropy(s) < 3.6 { return false }
        return entropy(s) >= 3.0
    }

    /// Shannon entropy in bits per character.
    public static func entropy(_ text: String) -> Double {
        guard !text.isEmpty else { return 0 }
        var counts: [Character: Int] = [:]
        for ch in text { counts[ch, default: 0] += 1 }
        let n = Double(text.count)
        return counts.values.reduce(0) { acc, c in
            let p = Double(c) / n
            return acc - p * log2(p)
        }
    }

    /// A display-safe stand-in for sensitive text: keeps the shape, hides the content.
    public static func mask(_ text: String) -> String {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count > 8 else { return String(repeating: "•", count: max(4, s.count)) }
        return "\(s.prefix(2))\(String(repeating: "•", count: min(18, s.count - 4)))\(s.suffix(2))"
    }

    /// Applications excluded from capture by default (password managers and credential tools).
    public static let defaultExcludedBundleIdentifiers: [String] = [
        "com.agilebits.onepassword7", "com.1password.1password", "com.agilebits.onepassword-osx",
        "com.bitwarden.desktop", "com.apple.keychainaccess", "com.apple.Passwords",
        "com.lastpass.LastPass", "com.dashlane.dashlanephonefinal", "org.keepassxc.keepassxc",
        "in.sinew.Enpass-Desktop", "com.nordpass.macos.NordPass", "me.proton.pass.electron",
        "com.keepersecurity.passwordmanager", "com.strongbox.mac", "com.roboform.mac",
    ]
}
