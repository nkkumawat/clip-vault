import Foundation

/// Turns at-rest encryption on and off and keeps the key in the Keychain.
///
/// Scope: item text and all blob payloads are sealed with AES-256-GCM. Metadata
/// (timestamps, source app, content type, sizes, tag and collection names) stays
/// in plaintext so the app can filter and sort without decrypting everything.
public final class EncryptionManager: @unchecked Sendable {
    public let store: ItemStore
    public let keyStore: KeyStoring
    /// Recorded with the data so a restored or moved store knows its own state.
    static let stateKey = "encryption.enabled"

    public init(store: ItemStore, keyStore: KeyStoring = KeychainKeyStore()) {
        self.store = store
        self.keyStore = keyStore
    }

    /// Whether the data on disk is (meant to be) encrypted.
    public var isEnabled: Bool { store.setting(EncryptionManager.stateKey) == "1" }

    /// Loads the key at launch if the store is encrypted. Throws if the key is missing.
    public func unlockIfNeeded() throws {
        guard isEnabled else {
            store.cipher = nil
            return
        }
        guard let key = try keyStore.loadKey() else {
            throw CryptoError.keyUnavailable("no key was found in the Keychain for this encrypted history")
        }
        store.cipher = Cipher(keyData: key)
    }

    public func enable() throws {
        guard !isEnabled else { return }
        let key = try keyStore.loadKey() ?? Cipher.generateKeyData()
        try keyStore.saveKey(key)
        try store.reencryptAll(to: Cipher(keyData: key))
        try store.setSetting(EncryptionManager.stateKey, "1")
        Log.info("encryption enabled")
    }

    public func disable() throws {
        guard isEnabled else { return }
        if store.cipher == nil { try unlockIfNeeded() }
        try store.reencryptAll(to: nil)
        try store.setSetting(EncryptionManager.stateKey, nil)
        try keyStore.deleteKey()
        Log.info("encryption disabled")
    }
}
