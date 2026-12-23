import Foundation
import os

/// Diagnostic logging. Clipboard *content* is never logged: only types, sizes,
/// identifiers and error descriptions.
public enum Log {
    private static let logger = Logger(subsystem: "com.clipvault.app", category: "app")
    private static let lock = NSLock()
    private static var fileHandle: FileHandle?
    private static var _debugEnabled = false

    public static var logFileURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/ClipVault/clipvault.log")
    }

    /// When enabled, messages are also appended to `logFileURL`.
    public static var debugEnabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _debugEnabled }
        set {
            lock.lock(); defer { lock.unlock() }
            _debugEnabled = newValue
            if !newValue {
                try? fileHandle?.close()
                fileHandle = nil
            }
        }
    }

    public static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        write("INFO", message)
    }

    public static func debug(_ message: @autoclosure () -> String) {
        guard debugEnabled else { return }
        let text = message()
        logger.debug("\(text, privacy: .public)")
        write("DEBUG", text)
    }

    public static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        write("ERROR", message)
    }

    private static func write(_ level: String, _ message: String) {
        lock.lock(); defer { lock.unlock() }
        guard _debugEnabled else { return }
        if fileHandle == nil {
            let url = logFileURL
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int, size > 5_000_000 {
                try? FileManager.default.removeItem(at: url)
            }
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            fileHandle = try? FileHandle(forWritingTo: url)
            _ = try? fileHandle?.seekToEnd()
        }
        let line = "\(ISO8601DateFormatter().string(from: Date())) [\(level)] \(message)\n"
        fileHandle?.write(Data(line.utf8))
    }
}
