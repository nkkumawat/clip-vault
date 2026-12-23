import Foundation

/// Content-addressed storage for binary clipboard payloads (images, RTF, PDF…).
///
/// A blob's name is the SHA-256 of its plaintext, so identical payloads are
/// stored exactly once no matter how many history entries reference them.
public final class BlobStore: @unchecked Sendable {
    public let root: URL
    private let lock = NSLock()
    private var _cipher: Cipher?
    private let fm = FileManager.default

    public var cipher: Cipher? {
        get { lock.lock(); defer { lock.unlock() }; return _cipher }
        set { lock.lock(); _cipher = newValue; lock.unlock() }
    }

    public init(root: URL, cipher: Cipher? = nil) throws {
        self.root = root
        self._cipher = cipher
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    public func url(for hash: String) -> URL {
        root.appendingPathComponent(String(hash.prefix(2)), isDirectory: true).appendingPathComponent(hash)
    }

    public func exists(_ hash: String) -> Bool { fm.fileExists(atPath: url(for: hash).path) }

    /// Stores `data` and returns its hash. Writing an existing blob is a no-op.
    @discardableResult
    public func write(_ data: Data) throws -> String {
        let hash = Hashing.sha256Hex(data)
        let target = url(for: hash)
        if fm.fileExists(atPath: target.path) { return hash }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = try cipher.map { try $0.seal(data) } ?? data
        try payload.write(to: target, options: [.atomic])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        return hash
    }

    public func read(_ hash: String) -> Data? {
        guard let raw = try? Data(contentsOf: url(for: hash), options: [.mappedIfSafe]) else { return nil }
        guard Cipher.isSealed(raw) else { return raw }
        // A sealed blob needs the key; a plain blob that merely starts with the
        // marker bytes is verified against its content address.
        if let cipher, let plain = try? cipher.open(raw) { return plain }
        return Hashing.sha256Hex(raw) == hash ? raw : nil
    }

    /// Removes a blob. With `secure`, the file is overwritten with zeros first.
    /// On APFS/SSD this is best effort: the filesystem may keep older blocks.
    public func delete(_ hash: String, secure: Bool = false) {
        let target = url(for: hash)
        if secure, let size = (try? fm.attributesOfItem(atPath: target.path)[.size]) as? Int, size > 0,
           let handle = try? FileHandle(forWritingTo: target) {
            let chunk = Data(count: min(size, 1 << 20))
            var remaining = size
            while remaining > 0 {
                let n = min(remaining, chunk.count)
                handle.write(chunk.prefix(n))
                remaining -= n
            }
            try? handle.synchronize()
            try? handle.close()
        }
        try? fm.removeItem(at: target)
    }

    public func allHashes() -> [String] {
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        var out: [String] = []
        for dir in dirs where dir.hasDirectoryPath {
            let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            out.append(contentsOf: names.filter { $0.count == 64 })
        }
        return out
    }

    public func usage() -> (count: Int, bytes: Int64) {
        var count = 0
        var bytes: Int64 = 0
        for hash in allHashes() {
            count += 1
            bytes += ((try? fm.attributesOfItem(atPath: url(for: hash).path)[.size]) as? Int64) ?? 0
        }
        return (count, bytes)
    }

    /// Rewrites every blob for a new cipher (`nil` = plaintext), then adopts it.
    public func reencrypt(to newCipher: Cipher?) throws {
        for hash in allHashes() {
            guard let plain = read(hash) else {
                throw CryptoError.keyUnavailable("blob \(hash.prefix(8)) could not be decrypted")
            }
            let payload = try newCipher.map { try $0.seal(plain) } ?? plain
            try payload.write(to: url(for: hash), options: [.atomic])
        }
        cipher = newCipher
    }

    public func removeAll() {
        for hash in allHashes() { delete(hash) }
    }
}
