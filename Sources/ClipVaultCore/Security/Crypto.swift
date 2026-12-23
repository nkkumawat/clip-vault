import Foundation
import CryptoKit
import Security

public enum Hashing {
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    public static func sha256Hex(_ string: String) -> String { sha256Hex(Data(string.utf8)) }
}

public enum CryptoError: Error, LocalizedError {
    case malformed
    case keyUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .malformed: return "Encrypted data is malformed or was encrypted with a different key."
        case .keyUnavailable(let why): return "The encryption key is unavailable: \(why)"
        }
    }
}

/// AES-256-GCM sealing for clipboard content at rest.
///
/// Sealed values carry a marker (`CVE1` for binary, `cve1:` for text) so readers
/// can tell sealed and plain values apart. That keeps the store readable if an
/// encryption migration is interrupted half way.
public struct Cipher: Sendable {
    public static let blobMagic = Data("CVE1".utf8)
    public static let textPrefix = "cve1:"

    private let key: SymmetricKey

    public init(keyData: Data) { key = SymmetricKey(data: keyData) }

    public static func generateKeyData() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    public static func isSealed(_ data: Data) -> Bool { data.starts(with: blobMagic) }
    public static func isSealed(text: String) -> Bool { text.hasPrefix(textPrefix) }

    public func seal(_ data: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key).combined else { throw CryptoError.malformed }
        return Cipher.blobMagic + combined
    }

    public func open(_ data: Data) throws -> Data {
        guard Cipher.isSealed(data) else { throw CryptoError.malformed }
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(Cipher.blobMagic.count))
            return try AES.GCM.open(box, using: key)
        } catch {
            throw CryptoError.malformed
        }
    }

    public func seal(text: String) throws -> String {
        guard let combined = try AES.GCM.seal(Data(text.utf8), using: key).combined else { throw CryptoError.malformed }
        return Cipher.textPrefix + combined.base64EncodedString()
    }

    public func open(text: String) throws -> String {
        guard Cipher.isSealed(text: text),
              let raw = Data(base64Encoded: String(text.dropFirst(Cipher.textPrefix.count))) else {
            throw CryptoError.malformed
        }
        do {
            let plain = try AES.GCM.open(try AES.GCM.SealedBox(combined: raw), using: key)
            guard let string = String(data: plain, encoding: .utf8) else { throw CryptoError.malformed }
            return string
        } catch {
            throw CryptoError.malformed
        }
    }
}

public protocol KeyStoring: AnyObject {
    func loadKey() throws -> Data?
    func saveKey(_ key: Data) throws
    func deleteKey() throws
}

/// Stores the database encryption key in the user's login Keychain.
public final class KeychainKeyStore: KeyStoring {
    private let service: String
    private let account: String

    public init(service: String = "com.clipvault.app", account: String = "database-encryption-key") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func loadKey() throws -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw CryptoError.keyUnavailable(Self.describe(status)) }
        return out as? Data
    }

    public func saveKey(_ key: Data) throws {
        SecItemDelete(baseQuery as CFDictionary)
        var query = baseQuery
        query[kSecValueData as String] = key
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        query[kSecAttrLabel as String] = "ClipVault database encryption key"
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw CryptoError.keyUnavailable(Self.describe(status)) }
    }

    public func deleteKey() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CryptoError.keyUnavailable(Self.describe(status))
        }
    }

    private static func describe(_ status: OSStatus) -> String {
        (SecCopyErrorMessageString(status, nil) as String?) ?? "Keychain error \(status)"
    }
}

public final class InMemoryKeyStore: KeyStoring {
    private var key: Data?
    public init(key: Data? = nil) { self.key = key }
    public func loadKey() throws -> Data? { key }
    public func saveKey(_ key: Data) throws { self.key = key }
    public func deleteKey() throws { key = nil }
}
