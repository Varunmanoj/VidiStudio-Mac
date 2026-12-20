import SwiftUI

struct AIKeyNotice: Equatable {
    enum State: Equatable {
        case ready, missing, invalid, unchecked

        static func status(needed: Bool, present: Bool, verified: Bool, invalid: Bool = false) -> Self {
            guard present else { return .missing }
            guard needed else { return .ready }
            if invalid { return .invalid }
            return verified ? .ready : .unchecked
        }

        func message(_ provider: String) -> String? {
            switch self {
            case .ready: nil
            case .missing: "\(provider) API key missing."
            case .invalid: "\(provider) API key invalid."
            case .unchecked: "Verify your \(provider) API key."
            }
        }
    }

    var gemini: State = .ready
    var openAI: State = .ready
    var invalid: Bool { gemini == .invalid || openAI == .invalid }
    var message: String {
        if gemini == .missing && openAI == .missing { return "Gemini and OpenAI API keys missing." }
        return [gemini.message("Gemini"), openAI.message("OpenAI")].compactMap { $0 }.joined(separator: " ")
    }
}

extension StudioModel {
    func keyNotice(for project: StudioProject? = nil) -> AIKeyNotice {
        guard project?.requiresLocalYouTubePlayback != true else { return AIKeyNotice() }
        // Report every missing key. Only ask to verify configured providers used by this project.
        let providers = project.map { item in StudioSettings.analysisTasks.map { settings.provider($0.0, project: item) } }
        return AIKeyNotice(
            gemini: .status(needed: providers?.contains("gemini-developer") ?? true,
                            present: settings.hasPersonalGeminiKey, verified: verifiedGeminiKey, invalid: apiKeyVerified == false),
            openAI: .status(needed: providers?.contains("openai") ?? true,
                            present: !settings.openAIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                            verified: openAIReady, invalid: openAIKeyStatus == "invalid"))
    }
}

struct AIKeyBanner: View {
    let notice: AIKeyNotice
    let openSettings: () -> Void
    @AppStorage("dismissedAIKeyWarning") private var dismissed = false

    private func dismiss() { dismissed = true }

    var body: some View {
        if !dismissed && !notice.message.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: notice.invalid ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(notice.invalid ? Color.red : Color.orange)
                    .accessibilityHidden(true)
                Text(notice.message).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ai-key-notice")
                Spacer(minLength: 4)
                Button("AI Settings…", systemImage: "gearshape", action: openSettings)
                    .accessibilityIdentifier("ai-access-settings-action")
                Button("Dismiss API Key Warning", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("Dismiss API Key Warning")
                    .accessibilityIdentifier("dismiss-ai-key-warning")
            }
            .padding(12)
            .background((notice.invalid ? Color.red : Color.yellow).opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            .padding(.bottom, 8)
            .contextMenu {
                Button("AI Settings…", systemImage: "gearshape", action: openSettings)
                Button("Dismiss API Key Warning", systemImage: "xmark", action: dismiss)
            }
        }
    }
}
