import AppKit
import ApplicationServices
import ServiceManagement
import UserNotifications
import QuickLookThumbnailing
import ClipVaultCore

/// Synthesises ⌘V into the frontmost app. Requires the Accessibility permission,
/// which is only ever requested through an explicit user action.
@MainActor
enum PasteService {
    static var hasAccessibilityPermission: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt that adds ClipVault to the Accessibility list.
    static func requestAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Posts ⌘V. Returns `false` when the permission is missing.
    @discardableResult
    static func sendPasteKeystroke() -> Bool {
        guard hasAccessibilityPermission else { return false }
        let source = CGEventSource(stateID: .combinedSessionState)
        // Keep the user's physically held modifiers (e.g. the ⌘ from ⌘↩) out of the event.
        source?.setLocalEventsFilterDuringSuppressionState([.permitLocalMouseEvents, .permitSystemDefinedEvents],
                                                           state: .eventSuppressionStateSuppressionInterval)
        let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(KeyCombo.Key.v), keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(KeyCombo.Key.v), keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cgSessionEventTap)
        up?.post(tap: .cgSessionEventTap)
        return true
    }
}

/// Local user notifications for automation rules. A no-op when ClipVault is not
/// running from an app bundle (e.g. `swift run`), where the API is unavailable.
@MainActor
final class Notifier {
    private var authorizationRequested = false
    private var isBundled: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    func post(title: String, body: String) {
        guard isBundled else {
            Log.debug("notification skipped (not running from an app bundle): \(title)")
            return
        }
        let center = UNUserNotificationCenter.current()
        let send = {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
        if authorizationRequested {
            send()
        } else {
            authorizationRequested = true
            center.requestAuthorization(options: [.alert]) { granted, _ in if granted { send() } }
        }
    }
}

@MainActor
enum LaunchAtLogin {
    /// Login items can only be registered for a real app bundle.
    static var isAvailable: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static var isEnabled: Bool { isAvailable && SMAppService.mainApp.status == .enabled }

    static func set(_ enabled: Bool) throws {
        guard isAvailable else { return }
        if enabled {
            if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
        } else if SMAppService.mainApp.status == .enabled {
            try SMAppService.mainApp.unregister()
        }
    }
}

/// Decoded thumbnails and app icons, generated off the main thread and cached in memory.
/// Full-size images are never held here: only reduced-size decodes.
final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()
    private let icons = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 400
        cache.totalCostLimit = 96 << 20
        icons.countLimit = 200
    }

    func cached(hash: String, maxPixel: Int) -> NSImage? {
        cache.object(forKey: "\(hash)-\(maxPixel)" as NSString)
    }

    func image(hash: String, maxPixel: Int, blobs: BlobStore) async -> NSImage? {
        let key = "\(hash)-\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let decoded: CGImage? = await Task.detached(priority: .utility) {
            blobs.read(hash).flatMap { ImageTools.thumbnail(from: $0, maxPixel: maxPixel) }
        }.value
        let image = decoded.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        if let image { cache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4)) }
        return image
    }

    /// First page of a stored PDF, rendered small.
    func pdfThumbnail(hash: String, maxPixel: Int, blobs: BlobStore) async -> NSImage? {
        let key = "pdf-\(hash)-\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let rendered: CGImage? = await Task.detached(priority: .utility) {
            guard let data = blobs.read(hash), let provider = CGDataProvider(data: data as CFData),
                  let doc = CGPDFDocument(provider), let page = doc.page(at: 1) else { return nil }
            let box = page.getBoxRect(.mediaBox)
            let scale = CGFloat(maxPixel) / max(box.width, box.height, 1)
            let size = CGSize(width: max(1, box.width * scale), height: max(1, box.height * scale))
            guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.drawPDFPage(page)
            return ctx.makeImage()
        }.value
        let image = rendered.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        if let image { cache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4)) }
        return image
    }

    /// A Quick Look thumbnail for a file, falling back to its Finder icon.
    func filePreview(path: String, size: CGFloat) async -> NSImage? {
        let key = "file-\(path)-\(Int(size))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: size, height: size),
                                                   scale: 2, representationTypes: [.thumbnail, .icon])
        let image: NSImage? = await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.nsImage)
            }
        }
        let result = image ?? NSWorkspace.shared.icon(forFile: path)
        cache.setObject(result, forKey: key, cost: Int(size * size * 16))
        return result
    }

    @MainActor
    func appIcon(bundleIdentifier: String?) -> NSImage? {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }
        if let hit = icons.object(forKey: bundleIdentifier as NSString) { return hit }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 32, height: 32)
        icons.setObject(icon, forKey: bundleIdentifier as NSString)
        return icon
    }
}
