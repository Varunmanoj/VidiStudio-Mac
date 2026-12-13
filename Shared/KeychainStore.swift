import Foundation
import Security

/// Stores the Gemini API key in the macOS Keychain, the OS-managed credential store.
///
/// The key is therefore owned by the user's login keychain rather than the application
/// bundle or its config file: it survives app updates and reinstalls, is protected by the
/// system, and is never written to `config.json` in plaintext. The engine receives the key
/// through the `VIDISTUDIO_API_KEY` process environment variable instead of reading it
/// from disk.
enum KeychainStore {
    static var hasVertexSignIn: Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.vidistudio.vertex-oauth",
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }
    static let vertex = KeychainCredential(service: "com.vidistudio.vertex-express", account: "vertex-express-key", label: "VidiStudio Vertex AI Express API Key")
    static let elevenlabs = KeychainCredential(service: "com.vidistudio.elevenlabs-api", account: "elevenlabs-api-key", label: "VidiStudio ElevenLabs API Key")
    static let openAI = KeychainCredential(service: "com.vidistudio.openai-api", account: "openai-api-key", label: "VidiStudio OpenAI API Key")
    static let sarvam = KeychainCredential(service: "com.vidistudio.sarvam-api", account: "sarvam-api-key", label: "VidiStudio Sarvam API Key")
    /// Stable identifiers so every build of the app addresses the same Keychain item.
    static let service = "com.vidistudio.gemini-api"
    static let account = "gemini-api-key"

    private static let gemini = KeychainCredential(service: service, account: account, label: "VidiStudio Gemini API Key")

    /// Returns the stored API key, or `nil` when none is present.
    static func read() -> String? { gemini.read() }

    /// Returns true when a non-empty key is available without requiring the key itself.
    static func containsValue() -> Bool { gemini.containsValue() }

    /// Stores (or clears, for an empty value) the API key. Returns true on success.
    @discardableResult
    static func write(_ value: String) -> Bool { gemini.write(value) }

    /// Removes the stored API key from the Keychain.
    static func delete() { gemini.delete() }
}

/// One generic-password Keychain item with an in-memory cache.
final class KeychainCredential: @unchecked Sendable {
    let service: String
    let account: String
    let label: String
    private let lock = NSLock()
    /// `nil` means "not read yet"; `.some(nil)` means "known to be absent".
    private var cache: String??

    init(service: String, account: String, label: String) {
        self.service = service
        self.account = account
        self.label = label
    }

    func read() -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let cache { return cache }
        let value = loadFromKeychain()
        cache = .some(value)
        return value
    }

    func containsValue() -> Bool {
        guard let value = read() else { return false }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @discardableResult
    func write(_ value: String) -> Bool {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let desired: String? = normalized.isEmpty ? nil : normalized
        lock.lock()
        defer { lock.unlock() }
        if let cache, cache == desired { return true }
        if let desired {
            guard saveToKeychain(desired) else { return false }
        } else {
            guard removeFromKeychain() else { return false }
        }
        cache = .some(desired)
        return true
    }

    func delete() {
        lock.lock()
        defer { lock.unlock() }
        _ = removeFromKeychain()
        cache = .some(nil)
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private func loadFromKeychain() -> String? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        return value
    }

    private func saveToKeychain(_ value: String) -> Bool {
        let data = Data(value.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrLabel as String: label,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let updateStatus = SecItemUpdate(baseQuery() as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        if updateStatus != errSecItemNotFound {
            // The stored item can belong to a different code signature — an earlier build or an
            // external tool. Replace it so this build owns it and macOS stops prompting on access.
            SecItemDelete(baseQuery() as CFDictionary)
        }
        var add = baseQuery()
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        add[kSecAttrLabel as String] = label
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    private func removeFromKeychain() -> Bool {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
