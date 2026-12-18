import CryptoKit
import Foundation
import Observation

/// Shared by Settings and every editor. Only a fingerprint of the last accepted key survives relaunch.
@MainActor @Observable
final class DeveloperKeyVerification {
    static let shared = DeveloperKeyVerification()
    static let openAI = DeveloperKeyVerification(identifier: "verifiedOpenAIKey")
    private let identifier: String
    private let defaults: UserDefaults
    private var verified: Data?
    private(set) var revision = UUID()

    init(defaults: UserDefaults = .standard, identifier: String = "verifiedGeminiDeveloperKey") {
        self.identifier = identifier
        self.defaults = defaults
        verified = defaults.data(forKey: identifier)
    }

    private func fingerprint(_ key: String) -> Data? {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : Data(SHA256.hash(data: Data(key.utf8)))
    }

    func accepts(_ key: String) -> Bool {
        guard let verified else { return false }
        return verified == fingerprint(key)
    }

    // A newer manual request supersedes a launch check without revoking a valid key.
    func beginCheck() { revision = UUID() }

    @discardableResult func invalidate() -> UUID {
        revision = UUID()
        verified = nil
        defaults.removeObject(forKey: identifier)
        return revision
    }

    func accept(_ key: String, revision: UUID) {
        guard revision == self.revision, let fingerprint = fingerprint(key) else { return }
        verified = fingerprint
        defaults.set(fingerprint, forKey: identifier)
    }
}
