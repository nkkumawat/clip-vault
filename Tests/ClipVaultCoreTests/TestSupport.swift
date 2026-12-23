import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import ClipVaultCore

/// Per-test scratch space: a temp directory and a private UserDefaults suite,
/// both removed when the value is released.
final class Scratch {
    let dir: URL
    let suite: String
    let defaults: UserDefaults
    let settings: AppSettings

    init() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipvault-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // An absolute path as the suite name keeps the plist inside the scratch directory
        // instead of ~/Library/Preferences, so removing the directory removes it too.
        suite = dir.appendingPathComponent("defaults").path
        defaults = UserDefaults(suiteName: suite)!
        settings = AppSettings(defaults: defaults)
    }

    deinit {
        // Flush first: a write still pending in cfprefsd would otherwise recreate the directory.
        defaults.synchronize()
        try? FileManager.default.removeItem(at: dir)
    }

    /// In-memory database with blobs on disk inside the scratch directory.
    func store(cipher: Cipher? = nil) throws -> ItemStore {
        try ItemStore(db: Database(path: Database.inMemoryPath),
                      blobs: BlobStore(root: dir.appendingPathComponent("blobs-\(UUID().uuidString)")), cipher: cipher)
    }

    /// A store whose database is a real file under `name/`.
    func diskStore(_ name: String = "data") throws -> ItemStore {
        let root = dir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return try ItemStore(db: Database(path: root.appendingPathComponent("clipvault.sqlite").path),
                             blobs: BlobStore(root: root.appendingPathComponent("blobs")))
    }
}

enum Fixtures {
    static var root: URL { Bundle.module.url(forResource: "Fixtures", withExtension: nil)! }

    static func text(_ path: String) -> String {
        try! String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    static func data(_ path: String) -> Data {
        try! Data(contentsOf: root.appendingPathComponent(path))
    }

    static func code(_ language: String) -> String { text("code/\(language).txt") }
}

enum TestImages {
    static func cgImage(width: Int = 8, height: Int = 6, red: CGFloat = 1, green: CGFloat = 0, blue: CGFloat = 0) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    static func encode(_ image: CGImage, _ type: UTType) -> Data {
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    static func png(width: Int = 8, height: Int = 6, red: CGFloat = 1, green: CGFloat = 0, blue: CGFloat = 0) -> Data {
        encode(cgImage(width: width, height: height, red: red, green: green, blue: blue), .png)
    }

    static func jpeg(width: Int = 8, height: Int = 6) -> Data { encode(cgImage(width: width, height: height), .jpeg) }
    static func tiff(width: Int = 8, height: Int = 6) -> Data { encode(cgImage(width: width, height: height), .tiff) }

    static func pdf(pages: Int = 1) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for _ in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 10, y: 10, width: 20, height: 20))
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }
}

extension ItemStore {
    /// Inserts a text-like entry with explicit attributes.
    @discardableResult
    func add(_ text: String, type: ContentType = .text, app: String? = nil, bundle: String? = nil,
             date: Date = Date(), language: String? = nil, sensitive: Bool = false, expires: Date? = nil,
             handling: DuplicateHandling = .moveToTop) throws -> ClipItem {
        try insert(ItemDraft(contentType: type, text: text, contentHash: Hashing.sha256Hex("text:" + text),
                             sourceApplication: app, sourceBundleIdentifier: bundle, createdAt: date,
                             language: language, isSensitive: sensitive, expiresAt: expires),
                   duplicateHandling: handling).item
    }

    @discardableResult
    func addImage(_ data: Data, date: Date = Date(), handling: DuplicateHandling = .moveToTop) throws -> ClipItem {
        var meta = ItemMetadata()
        let size = ImageTools.dimensions(of: data)
        meta.width = size?.width
        meta.height = size?.height
        return try insert(ItemDraft(contentType: .image, text: "", contentHash: Hashing.sha256Hex("image:" + Hashing.sha256Hex(data)),
                                    createdAt: date, primaryType: PasteboardTypes.png,
                                    representations: [PasteboardRepresentation(type: PasteboardTypes.png, data: data)],
                                    metadata: meta),
                          duplicateHandling: handling).item
    }

    func rawText(id: Int64) throws -> String {
        try db.scalarString("SELECT text_content FROM clipboard_items WHERE id = ?", [id]) ?? ""
    }

    func ftsCount() throws -> Int { Int(try db.scalarInt("SELECT COUNT(*) FROM items_fts")) }
}

extension CaptureOutcome {
    var skipReason: SkipReason? {
        if case .skipped(let reason) = self { return reason }
        return nil
    }
    var isNew: Bool? {
        if case .stored(_, let isNew, _) = self { return isNew }
        return nil
    }
    var derived: [ClipItem] {
        if case .stored(_, _, let derived) = self { return derived }
        return []
    }
}

/// Split secret-shaped test strings so the source file itself holds no token-like literal.
enum FakeSecrets {
    static let aws = "AKIA" + "IOSFODNN7EXAMPLE"
    static let github = "ghp_" + String(repeating: "aB3dE6", count: 6)
    static let stripe = "sk_" + "live_" + "4eC39HqLyjWDarjtT1zdp7dc"
    static let slack = "xoxb" + "-123456789012-abcdefghijklmnop"
    static let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9" + ".eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4ifQ" + ".SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
    static let privateKey = "-----BEGIN RSA " + "PRIVATE KEY-----\nMIIEowIBAAKCAQEA\n-----END RSA PRIVATE KEY-----"
}
