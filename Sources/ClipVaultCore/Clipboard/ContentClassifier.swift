import AppKit

public struct SourceApplication: Equatable, Sendable {
    public var name: String?
    public var bundleIdentifier: String?

    public init(name: String?, bundleIdentifier: String?) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
    }
}

/// Turns a raw pasteboard snapshot into a typed, hashable draft.
public struct ContentClassifier: Sendable {
    public var captureImages = true
    public var captureFiles = true
    public var captureRichText = true

    public init(captureImages: Bool = true, captureFiles: Bool = true, captureRichText: Bool = true) {
        self.captureImages = captureImages
        self.captureFiles = captureFiles
        self.captureRichText = captureRichText
    }

    public enum Result {
        case draft(ItemDraft)
        /// Nothing usable (empty, whitespace only, or a disabled type).
        case nothing(String)
    }

    public func classify(_ snapshot: PasteboardSnapshot, source: SourceApplication? = nil, now: Date = Date()) -> Result {
        var metadata = ItemMetadata()
        metadata.pasteboardTypes = Array(snapshot.types.prefix(20))

        func make(_ type: ContentType, text: String, hashInput: String, primary: String? = nil,
                  reps: [PasteboardRepresentation] = [], language: String? = nil) -> Result {
            .draft(ItemDraft(contentType: type, text: text, contentHash: Hashing.sha256Hex(hashInput),
                             sourceApplication: source?.name, sourceBundleIdentifier: source?.bundleIdentifier,
                             createdAt: now, primaryType: primary, representations: reps,
                             language: language, metadata: metadata))
        }

        // 1. Files and folders.
        if !snapshot.fileURLs.isEmpty {
            guard captureFiles else { return .nothing("file capture is turned off") }
            let paths = snapshot.fileURLs.map(\.path)
            metadata.filePaths = paths
            return make(.file, text: paths.joined(separator: "\n"), hashInput: "file:" + paths.joined(separator: "\n"))
        }

        // Some apps offer rich text without a plain-text flavour: derive one, so the entry
        // is searchable and is treated as text rather than opaque data.
        var string = snapshot.string
        if (string ?? "").isEmpty {
            if let rtf = snapshot.data(for: PasteboardTypes.rtf), let attributed = NSAttributedString(rtf: rtf, documentAttributes: nil) {
                string = attributed.string
            } else if let html = snapshot.data(for: PasteboardTypes.html), let markup = String(data: html, encoding: .utf8) {
                string = ContentClassifier.plainText(fromHTML: markup)
            }
        }
        let hasText = !(string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        // 2. Images, when there is no competing plain text (spreadsheets offer both: text wins).
        if !hasText, let imageType = PasteboardTypes.images.first(where: { snapshot.data(for: $0) != nil }),
           let raw = snapshot.data(for: imageType) {
            guard captureImages else { return .nothing("image capture is turned off") }
            // TIFF is normalised to PNG: lossless, far smaller, and identical pixels dedupe.
            var type = imageType
            var data = raw
            if imageType == PasteboardTypes.tiff {
                guard let png = ImageTools.convert(raw, to: .png) else { return .nothing("undecodable image") }
                type = PasteboardTypes.png
                data = png
            }
            guard let size = ImageTools.dimensions(of: data) else { return .nothing("undecodable image") }
            metadata.width = size.width
            metadata.height = size.height
            metadata.imageFormat = type == PasteboardTypes.jpeg ? "JPEG" : "PNG"
            return make(.image, text: "", hashInput: "image:" + Hashing.sha256Hex(data), primary: type,
                        reps: [PasteboardRepresentation(type: type, data: data)])
        }

        // 3. PDF data without text.
        if !hasText, let pdf = snapshot.data(for: PasteboardTypes.pdf) {
            metadata.pageCount = ImageTools.pdfPageCount(pdf)
            return make(.pdf, text: "", hashInput: "pdf:" + Hashing.sha256Hex(pdf), primary: PasteboardTypes.pdf,
                        reps: [PasteboardRepresentation(type: PasteboardTypes.pdf, data: pdf)])
        }

        // 4. A colour swatch copied from a colour picker.
        if !hasText, let data = snapshot.data(for: PasteboardTypes.color),
           let color = (try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data))?.usingColorSpace(.sRGB) {
            let value = ColorValue(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent, alpha: color.alphaComponent)
            return make(.color, text: value.hex, hashInput: "text:" + value.hex,
                        reps: [PasteboardRepresentation(type: PasteboardTypes.color, data: data)])
        }

        // 5. Text in its various forms.
        if hasText, let string {
            var reps: [PasteboardRepresentation] = []
            let rtf = snapshot.data(for: PasteboardTypes.rtf)
            let html = snapshot.data(for: PasteboardTypes.html)
            if captureRichText {
                // Images that accompany text (e.g. a spreadsheet's rendering) are not kept.
                reps = snapshot.representations.filter { !PasteboardTypes.images.contains($0.type) && $0.type != PasteboardTypes.pdf }
            }
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            let hashInput = "text:" + string

            if ColorValue(parsing: trimmed) != nil {
                return make(.color, text: string, hashInput: hashInput, reps: reps)
            }
            if SmartDetector.wholeURL(trimmed) != nil {
                return make(.url, text: string, hashInput: hashInput, reps: reps)
            }
            if let language = LanguageDetector.detect(string) {
                // Prose formats are text even when they have recognisable structure.
                if language != "markdown" {
                    return make(.code, text: string, hashInput: hashInput, reps: reps, language: language)
                }
            }
            if captureRichText, rtf != nil || snapshot.data(for: PasteboardTypes.rtfd) != nil {
                return make(.richText, text: string, hashInput: hashInput, reps: reps)
            }
            if captureRichText, html != nil {
                return make(.html, text: string, hashInput: hashInput, reps: reps)
            }
            return make(.text, text: string, hashInput: hashInput, reps: reps)
        }

        // 6. A URL object without a string form.
        if let data = snapshot.data(for: PasteboardTypes.url), let value = String(data: data, encoding: .utf8),
           SmartDetector.wholeURL(value) != nil {
            return make(.url, text: value, hashInput: "text:" + value)
        }

        // 7. Anything else we were able to read.
        if !snapshot.representations.isEmpty {
            let digest = snapshot.representations.map { $0.type + ":" + Hashing.sha256Hex($0.data) }.joined(separator: "|")
            return make(.other, text: "", hashInput: "other:" + digest, reps: snapshot.representations)
        }
        if !snapshot.oversizedTypes.isEmpty { return .nothing("content exceeds the size limit") }
        return .nothing("empty clipboard")
    }
}

extension ContentClassifier {
    private static let htmlNonText = try! NSRegularExpression(pattern: "<(script|style|head)[^>]*>[\\s\\S]*?</\\1>|<!--[\\s\\S]*?-->", options: [.caseInsensitive])
    private static let htmlBreak = try! NSRegularExpression(pattern: "<(br|/p|/div|/li|/tr|/h[1-6])[^>]*>", options: [.caseInsensitive])
    private static let htmlTag = try! NSRegularExpression(pattern: "<[^>]+>")

    /// A plain-text reading of HTML by stripping markup. Deliberately not a renderer:
    /// nothing is loaded or executed, so clipboard HTML can never trigger network access.
    static func plainText(fromHTML html: String) -> String {
        var text = html
        for (regex, replacement) in [(htmlNonText, ""), (htmlBreak, "\n"), (htmlTag, "")] {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
        }
        for (entity, value) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Rebuilds pasteboard content from a stored item.
public enum PasteboardContentBuilder {
    /// - Parameter plainTextOnly: drop formatting and write only the plain string.
    public static func content(for item: ClipItem, store: ItemStore, plainTextOnly: Bool = false) throws -> PasteboardContent {
        switch item.contentType {
        case .file:
            let urls = (item.metadata.filePaths ?? []).map { URL(fileURLWithPath: $0) }
            if plainTextOnly { return PasteboardContent(string: try store.fullText(id: item.id)) }
            return PasteboardContent(fileURLs: urls)
        case .image, .pdf, .other:
            return PasteboardContent(representations: try store.representations(itemID: item.id))
        case .text, .richText, .html, .url, .color, .code:
            let text = try store.fullText(id: item.id)
            if plainTextOnly { return PasteboardContent(string: text) }
            let reps = try store.representations(itemID: item.id).filter { $0.type != PasteboardTypes.string }
            return PasteboardContent(string: text, representations: reps)
        }
    }
}
