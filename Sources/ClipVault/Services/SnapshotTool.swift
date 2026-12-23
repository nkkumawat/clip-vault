import AppKit

/// Developer aid: renders ClipVault's own windows to PNG files.
///
/// Enabled only when the `CLIPVAULT_SNAPSHOT_DIR` environment variable is set at launch.
/// It draws the app's views into an offscreen bitmap, so it needs no Screen Recording
/// permission and never captures anything outside ClipVault. Window vibrancy is not
/// reproduced: the window background colour is used instead.
@MainActor
enum SnapshotTool {
    static var directory: URL? {
        guard let path = ProcessInfo.processInfo.environment["CLIPVAULT_SNAPSHOT_DIR"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func capture(_ view: NSView?, name: String) {
        guard let view, let directory, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.lockFocus()
        NSColor.windowBackgroundColor.setFill()
        view.bounds.fill()
        rep.draw(in: view.bounds)
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? png.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
