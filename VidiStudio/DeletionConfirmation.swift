import AppKit

@MainActor
enum DeletionConfirmation {
    static func askToDeleteAPIKey(for provider: String) -> Bool {
        ask("Delete " + provider + " API Key?",
            message: "Remove the saved " + provider + " API key from this Mac?",
            action: "Delete API Key")
    }

    static func ask(_ title: String, message: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Cancel")
        let remove = alert.addButton(withTitle: action)
        remove.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
