import Foundation

// AI_CONNECTION

private enum KeychainStore {
    struct Credential { func containsValue() -> Bool { true } }
    static let vertex = Credential()
}

@MainActor private struct Editor {
    struct Settings {
        var apiKey = ""
        var vertexConnected = true
    }
    var settings = Settings()
    let verification: DeveloperKeyVerification
    var activeAIConnection: AIConnection = .developer
    var vertexProjectRestricted = false
    var aiServiceIssue: String?
    // REQUIRES_KEY
    // CONFIGURED
    // READY
    // BLOCKED
    func checkVertexOnly() {
        precondition(readyAIConnections.contains(.googleSignIn) && !readyAIConnections.contains(.developer))
    }
    func check(_ expected: Bool) {
        precondition(readyAIConnections.contains(.developer) == expected)
        precondition(readyAIConnections.isEmpty != expected)
        precondition(isAIProcessingBlocked != expected)
    }
}

@main private struct DeveloperEditorTests {
    @MainActor static func main() {
        let suite = "DeveloperEditorTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = DeveloperKeyVerification(defaults: defaults)
        var editor = Editor(verification: state)
        editor.check(false) // Empty, even with both Vertex credentials configured.
        editor.settings.apiKey = "first-test-credential"
        editor.check(false)
        let first = state.invalidate()
        state.accept(editor.settings.apiKey, revision: first)
        editor.check(true)
        let anotherWindow = editor
        let pending = state.invalidate()
        editor.check(false)
        anotherWindow.check(false)
        editor.settings.apiKey = "replacement-test-credential"
        let replacement = state.invalidate()
        state.accept("first-test-credential", revision: pending)
        editor.check(false)
        state.invalidate() // Removal or rejection before a response arrives.
        state.accept(editor.settings.apiKey, revision: replacement)
        editor.check(false)
        state.accept(editor.settings.apiKey, revision: state.revision)
        editor.check(true)
        anotherWindow.check(false)
        let reopened = DeveloperKeyVerification(defaults: defaults)
        precondition(reopened.accepts(editor.settings.apiKey) && !reopened.accepts("first-test-credential"))
        state.invalidate()
        precondition(!DeveloperKeyVerification(defaults: defaults).accepts(editor.settings.apiKey))
        editor.settings.apiKey = ""
        editor.activeAIConnection = .googleSignIn
        precondition(!editor.isAIProcessingBlocked)
        editor.checkVertexOnly()
    }
}
