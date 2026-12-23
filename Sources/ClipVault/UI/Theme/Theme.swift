import SwiftUI
import AppKit
import ClipVaultCore

/// Shared metrics, colours and formatters. Colours come from system semantic
/// colours so light, dark, increased-contrast and accent settings are all honoured.
enum Theme {
    static let cornerRadius: CGFloat = 7
    static let sidebarWidth: CGFloat = 176
    static let headerHeight: CGFloat = 52
    static let footerHeight: CGFloat = 30

    static func rowHeight(_ density: LayoutDensity) -> CGFloat { density == .compact ? 30 : 44 }

    static let separator = Color(nsColor: .separatorColor)
    static let secondaryText = Color(nsColor: .secondaryLabelColor)
    static let tertiaryText = Color(nsColor: .tertiaryLabelColor)
    static let subtleFill = Color.primary.opacity(0.06)
    static let hoverFill = Color.primary.opacity(0.045)

    static func mono(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }

    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil ? dark : light
        }
    }

    /// Syntax colours tuned for contrast on both light and dark vibrancy.
    static func syntaxColor(_ kind: SyntaxTokenKind) -> NSColor {
        switch kind {
        case .keyword: return dynamic(light: NSColor(srgbRed: 0.61, green: 0.14, blue: 0.58, alpha: 1), dark: NSColor(srgbRed: 0.99, green: 0.37, blue: 0.64, alpha: 1))
        case .string: return dynamic(light: NSColor(srgbRed: 0.77, green: 0.10, blue: 0.09, alpha: 1), dark: NSColor(srgbRed: 0.99, green: 0.42, blue: 0.36, alpha: 1))
        case .comment: return dynamic(light: NSColor(srgbRed: 0.36, green: 0.42, blue: 0.47, alpha: 1), dark: NSColor(srgbRed: 0.50, green: 0.55, blue: 0.59, alpha: 1))
        case .number: return dynamic(light: NSColor(srgbRed: 0.11, green: 0.00, blue: 0.81, alpha: 1), dark: NSColor(srgbRed: 0.82, green: 0.75, blue: 0.41, alpha: 1))
        case .type: return dynamic(light: NSColor(srgbRed: 0.04, green: 0.31, blue: 0.43, alpha: 1), dark: NSColor(srgbRed: 0.36, green: 0.85, blue: 0.80, alpha: 1))
        }
    }
}

enum Formatters {
    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()
    private static let absolute: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()
    private static let timeOnly: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f
    }()
    private static let bytes: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    /// A compact timestamp for list rows.
    static func short(_ date: Date, style: DateStyle, now: Date = Date()) -> String {
        switch style {
        case .relative:
            let seconds = now.timeIntervalSince(date)
            if seconds < 60 { return "now" }
            return relative.localizedString(for: date, relativeTo: now)
        case .absolute:
            return Calendar.current.isDate(date, inSameDayAs: now) ? timeOnly.string(from: date) : absolute.string(from: date)
        case .iso:
            return iso.string(from: date)
        }
    }

    static func full(_ date: Date, style: DateStyle) -> String {
        style == .iso ? iso.string(from: date) : absolute.string(from: date)
    }

    static func size(_ bytes: Int) -> String { Formatters.bytes.string(fromByteCount: Int64(bytes)) }
    static func size(_ bytes: Int64) -> String { Formatters.bytes.string(fromByteCount: bytes) }
}

extension ClipItem {
    /// The row title, masked when the item is sensitive and not revealed.
    func displayTitle(revealed: Bool) -> String {
        isSensitive && !revealed ? SensitiveDataDetector.mask(title) : title
    }

    var subtitle: String {
        switch contentType {
        case .code: return LanguageDetector.displayName(for: language)
        case .image: return [metadata.imageFormat, Formatters.size(byteSize)].compactMap { $0 }.joined(separator: " · ")
        case .file:
            let paths = metadata.filePaths ?? []
            return paths.first.map { ($0 as NSString).deletingLastPathComponent } ?? ""
        case .url: return SmartDetector.wholeURL(text)?.host ?? "Link"
        case .color: return "Color"
        default:
            return textLength > 0 ? "\(textLength) character\(textLength == 1 ? "" : "s")" : contentType.displayName
        }
    }
}
