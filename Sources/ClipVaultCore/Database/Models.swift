import Foundation

public enum ContentType: String, Codable, CaseIterable, Sendable {
    case text, richText = "richtext", html, image, file, url, color, code, pdf, other

    public var displayName: String {
        switch self {
        case .text: return "Text"
        case .richText: return "Rich Text"
        case .html: return "HTML"
        case .image: return "Image"
        case .file: return "File"
        case .url: return "Link"
        case .color: return "Color"
        case .code: return "Code"
        case .pdf: return "PDF"
        case .other: return "Other"
        }
    }

    public var symbolName: String {
        switch self {
        case .text: return "text.alignleft"
        case .richText: return "textformat"
        case .html: return "chevron.left.forwardslash.chevron.right"
        case .image: return "photo"
        case .file: return "doc"
        case .url: return "link"
        case .color: return "paintpalette"
        case .code: return "curlybraces"
        case .pdf: return "doc.richtext"
        case .other: return "square.dashed"
        }
    }

    /// Types whose main payload is text the user can transform.
    public var isTextual: Bool {
        switch self {
        case .text, .richText, .html, .url, .color, .code: return true
        case .image, .file, .pdf, .other: return false
        }
    }

    /// Resolves the names accepted by the `type:` search filter.
    public static func matching(filter: String) -> [ContentType] {
        switch filter.lowercased() {
        case "text", "txt": return [.text, .richText, .html]
        case "rich", "richtext", "rtf": return [.richText]
        case "html": return [.html]
        case "image", "images", "img", "picture": return [.image]
        case "file", "files", "folder": return [.file]
        case "url", "link", "links": return [.url]
        case "color", "colour": return [.color]
        case "code", "snippet": return [.code]
        case "pdf": return [.pdf]
        case "other": return [.other]
        default: return []
        }
    }
}

/// Free-form facts about an item, stored as JSON in `metadata_json`.
public struct ItemMetadata: Codable, Equatable, Sendable {
    public var width: Int?
    public var height: Int?
    public var imageFormat: String?
    public var filePaths: [String]?
    public var pageCount: Int?
    public var sensitiveKinds: [String]?
    /// Set when the item was produced by a transformation of another item.
    public var derivedFrom: Int64?
    public var derivedBy: String?
    public var pasteboardTypes: [String]?

    public init() {}

    public var json: String {
        guard let data = try? JSONEncoder().encode(self), let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }

    public static func parse(_ json: String?) -> ItemMetadata {
        guard let json, let data = json.data(using: .utf8),
              let value = try? JSONDecoder().decode(ItemMetadata.self, from: data) else { return ItemMetadata() }
        return value
    }
}

public struct ClipItem: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var contentType: ContentType
    /// Searchable text. For long entries this is a prefix: see `isTextTruncated`.
    public var text: String
    public var textLength: Int
    public var contentHash: String
    public var sourceApplication: String?
    public var sourceBundleIdentifier: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var lastUsedAt: Date
    public var copyCount: Int
    public var isFavorite: Bool
    public var isPinned: Bool
    public var isSensitive: Bool
    public var expiresAt: Date?
    /// Blob hash of the primary binary payload (image, PDF), if any.
    public var storagePath: String?
    public var byteSize: Int
    public var language: String?
    public var metadata: ItemMetadata

    public var isTextTruncated: Bool { text.count < textLength }

    /// A single-line summary for lists and menus.
    public var title: String {
        switch contentType {
        case .image:
            if let w = metadata.width, let h = metadata.height { return "Image \(w)×\(h)" }
            return "Image"
        case .pdf:
            return "PDF" + (metadata.pageCount.map { " · \($0) page\($0 == 1 ? "" : "s")" } ?? "")
        case .file:
            let names = (metadata.filePaths ?? []).map { ($0 as NSString).lastPathComponent }
            if names.count == 1 { return names[0] }
            if names.count > 1 { return "\(names[0]) + \(names.count - 1) more" }
            return "File"
        default:
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return line.isEmpty ? contentType.displayName : String(line.prefix(300))
        }
    }
}

/// A captured clipboard entry that has not been stored yet.
public struct ItemDraft: Sendable {
    public var contentType: ContentType
    public var text: String
    public var contentHash: String
    public var sourceApplication: String?
    public var sourceBundleIdentifier: String?
    public var createdAt: Date
    /// Pasteboard type of the primary binary payload inside `representations`.
    public var primaryType: String?
    public var representations: [PasteboardRepresentation]
    public var language: String?
    public var metadata: ItemMetadata
    public var isSensitive: Bool
    public var expiresAt: Date?
    public var isFavorite: Bool
    public var isPinned: Bool

    public init(contentType: ContentType, text: String, contentHash: String,
                sourceApplication: String? = nil, sourceBundleIdentifier: String? = nil,
                createdAt: Date = Date(), primaryType: String? = nil,
                representations: [PasteboardRepresentation] = [], language: String? = nil,
                metadata: ItemMetadata = ItemMetadata(), isSensitive: Bool = false,
                expiresAt: Date? = nil, isFavorite: Bool = false, isPinned: Bool = false) {
        self.contentType = contentType
        self.text = text
        self.contentHash = contentHash
        self.sourceApplication = sourceApplication
        self.sourceBundleIdentifier = sourceBundleIdentifier
        self.createdAt = createdAt
        self.primaryType = primaryType
        self.representations = representations
        self.language = language
        self.metadata = metadata
        self.isSensitive = isSensitive
        self.expiresAt = expiresAt
        self.isFavorite = isFavorite
        self.isPinned = isPinned
    }
}

public struct PasteboardRepresentation: Equatable, Sendable {
    public var type: String
    public var data: Data
    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }
}

public struct ClipCollection: Identifiable, Equatable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    public var createdAt: Date
    public var itemCount: Int
}

public struct ClipTag: Identifiable, Equatable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    public var createdAt: Date
    public var itemCount: Int
}

public enum DuplicateHandling: String, CaseIterable, Codable, Sendable {
    /// Re-copying an existing entry moves it to the top (default).
    case moveToTop
    /// Re-copying leaves the existing entry where it is.
    case keepPosition
    /// Every copy creates a new entry, even if identical.
    case allowDuplicates

    public var displayName: String {
        switch self {
        case .moveToTop: return "Move existing entry to top"
        case .keepPosition: return "Keep existing entry in place"
        case .allowDuplicates: return "Allow duplicate entries"
        }
    }
}

public struct StorageUsage: Equatable, Sendable {
    public var itemCount: Int
    public var databaseBytes: Int64
    public var blobBytes: Int64
    public var blobCount: Int
    public var totalBytes: Int64 { databaseBytes + blobBytes }
}
