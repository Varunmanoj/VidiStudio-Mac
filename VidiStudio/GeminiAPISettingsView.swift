import SwiftUI

private struct GeminiModelRow: Identifiable {
    let id: String
    let label: String
}

private enum GeminiModelGroup: Int, CaseIterable, Identifiable {
    case flash
    case flashLite
    case pro
    case gemini4
    case omni
    case speech
    case other

    var id: Self { self }

    var title: String {
        switch self {
        case .flash: "Flash"
        case .flashLite: "Flash-Lite"
        case .pro: "Pro"
        case .gemini4: "Gemini 4"
        case .omni: "Omni"
        case .speech: "Speech and transcription"
        case .other: "Other models"
        }
    }
}

private struct GeminiModelMenuGroup: Identifiable {
    let group: GeminiModelGroup
    let options: [GeminiModelOption]

    var id: GeminiModelGroup { group }
}

struct VertexModelPolicy: Decodable {
    struct Group: Decodable {
        let title: String
        let capability: String
        let pattern: String
    }
    struct ProjectModelRow: Decodable, Identifiable {
        let id: String
        let stage: String
        let label: String
        let fallback: String?
        let signInOnly: Bool?
    }
    struct ProjectGroup: Decodable, Identifiable {
        var id: String { title }
        let title: String
        let signInOnly: Bool
        let rows: [ProjectModelRow]
    }
    let projectModelGroups: [ProjectGroup]
    let groups: [Group]
    let stages: [String: String]
    let preferred: [String: [String]]
    let expressModels: [String]

    // Keep rolling aliases out of new selections. Never rewrite an existing result.
    static func isRollingAlias(_ id: String) -> Bool {
        id.lowercased().split(separator: "/").last?.split(separator: "-").contains("latest") == true
    }

    static let bundled: VertexModelPolicy? = {
        struct Defaults: Decodable { let vertexModelPolicy: VertexModelPolicy }
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("Engine/_internal/ai-defaults.json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode(Defaults.self, from: data))?.vertexModelPolicy
    }()
}

private enum GeminiOutputLanguages {
    static let options: [GeminiModelRow] = {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("Engine/_internal/ai-defaults.json"),
              let data = try? Data(contentsOf: url),
              let defaults = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let languages = defaults["outputLanguageOptions"] as? [String: String] else { return [] }
        return languages.map { GeminiModelRow(id: $0.key, label: $0.value) }
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }()
}

struct GeminiAPISettingsView: View {
    @Bindable var studio: StudioModel
    @Environment(\.openURL) private var openURL
    @State private var keyDebounceTask: Task<Void, Never>?
    @State private var advancedExpanded = false
    @State private var apiKey: String
    @State private var copyFeedback: String?

    private func copyKey() {
        guard hasApiKey else { return }
        let message = APIKeyClipboard.copy(apiKey) ? "Gemini API key copied." : "Couldn’t copy the Gemini API key."
        copyFeedback = message
        AccessibilityNotification.Announcement(message).post()
    }

    @ViewBuilder private var keyMenu: some View {
        Button("Copy Gemini API Key", systemImage: "doc.on.doc", action: copyKey).disabled(!hasApiKey)
        Button("Delete Gemini API Key…", systemImage: "trash", role: .destructive, action: requestKeyDeletion)
            .disabled(!hasApiKey || studio.busy)
    }

    init(studio: StudioModel) {
        self.studio = studio
        _apiKey = State(initialValue: studio.settings.apiKey)
    }

    private var hasApiKey: Bool { APIKeyClipboard.canCopy(apiKey) }

    private var keyStatusLabel: String {
        guard hasApiKey else { return "No API Key Entered" }
        if studio.busy || studio.refreshingGeminiCatalog { return "Checking API key…" }
        if let failure = studio.apiKeyCheckFailureMessage { return "API Key Check Incomplete. " + failure }
        if studio.apiKeyVerified == true { return "API Key Verified. " + (studio.apiKeyVerificationMessage ?? "") }
        if studio.apiKeyVerified == false { return "Invalid API Key. " + (studio.apiKeyVerificationMessage ?? "Google rejected this key.") }
        return "API Key Not Checked"
    }
    private var keyStatusSymbol: String {
        guard hasApiKey else { return "key" }
        if studio.busy { return "clock" }
        if studio.apiKeyCheckFailureMessage != nil { return "exclamationmark.triangle.fill" }
        if studio.apiKeyVerified == true { return "checkmark.circle.fill" }
        if studio.apiKeyVerified == false { return "xmark.circle.fill" }
        return "key"
    }
    private var keyStatusColor: Color {
        guard hasApiKey, !studio.busy, studio.apiKeyCheckFailureMessage == nil else { return .secondary }
        return studio.apiKeyVerified == true ? .green : studio.apiKeyVerified == false ? .red : .secondary
    }

    private let apiKeyPage = URL(string: "https://aistudio.google.com/api-keys")!
    private func choiceMenu(_ selection: Binding<String>, options: [(String, String)]) -> some View {
        ForEach(options, id: \.0) { option in
            Toggle(option.1, systemImage: "cpu", isOn: Binding(get: { selection.wrappedValue == option.0 }, set: { if $0 { selection.wrappedValue = option.0 } }))
        }
    }

    var body: some View {
        OpenAISettingsSections(studio: studio)
        developerSettings
    }

    private func requestKeyDeletion() {
        guard hasApiKey, !studio.busy, DeletionConfirmation.askToDeleteAPIKey(for: "Gemini"),
              hasApiKey, !studio.busy else { return }
        keyDebounceTask?.cancel()
        studio.deleteGeminiApiKey()
        apiKey = ""
    }

    @ViewBuilder private var developerSettings: some View {
        Section {
            HStack(spacing: 8) {
                SecureField("API key", text: $apiKey)
                    .accessibilityIdentifier("gemini-api-key")
                    .accessibilityHint("Enter the key from your Google AI Studio account.")
                    .onSubmit {
                        keyDebounceTask?.cancel()
                        studio.checkGeminiApiKey()
                    }
                    .onAppear { apiKey = studio.settings.apiKey }
                    .onChange(of: apiKey) { _, newValue in
                        copyFeedback = nil
                        // Populating the field from Keychain is not an edit.
                        guard newValue != studio.settings.apiKey else { return }
                        studio.setDeveloperApiKey(newValue)
                        keyDebounceTask?.cancel()
                        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else {
                            studio.apiKeyVerified = nil
                            studio.apiKeyVerificationMessage = nil
                            return
                        }
                        keyDebounceTask = Task {
                            try? await Task.sleep(nanoseconds: 700_000_000)
                            if !Task.isCancelled && ConnectivityService.shared.available(.gemini) {
                                studio.checkGeminiApiKey()
                            }
                        }
                    }

                APIKeyStatusIcon(symbol: keyStatusSymbol, color: keyStatusColor, label: keyStatusLabel)
                    .accessibilityIdentifier("gemini-key-status")

                APIKeyCopyButton(provider: "Gemini", action: copyKey)
                    .disabled(!hasApiKey)
                    .contextMenu { keyMenu }
                if hasApiKey {
                    Button(role: .destructive, action: requestKeyDeletion) {
                        Image(systemName: "trash")
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.borderless)
                    .disabled(studio.busy)
                    .help("Delete API key from Keychain")
                    .accessibilityLabel("Delete Gemini API key")
                    .accessibilityIdentifier("gemini-key-delete-icon")
                    .contextMenu { keyMenu }
                }
            }
            HStack(spacing: 8) {
                Button(studio.geminiModelsLoaded ? "Check API Key & Reload Models" : "Check API Key & Plan", systemImage: "arrow.clockwise") {
                    keyDebounceTask?.cancel()
                    studio.checkGeminiApiKey()
                }
                .disabled(studio.busy)
                .accessibilityHint("Checks the validity of your Gemini API key and detects available models and plan tier.")
                .requiresInternet(hasApiKey ? .gemini : nil)
                Button("Open API Keys in Google AI Studio", systemImage: "arrow.up.right.square") {
                    openURL(apiKeyPage)
                }
                .accessibilityHint("Opens the Google AI Studio API Keys page in your web browser.")

            }

            if let copyFeedback { Text(copyFeedback).font(.caption).foregroundStyle(.secondary) }
            if hasApiKey, let failure = studio.apiKeyCheckFailureMessage {
                Text(failure).font(.caption).foregroundStyle(.secondary)
            }
        } header: { Label("Connect to Gemini", systemImage: "sparkle").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
        .onChange(of: studio.apiKeyVerificationMessage) { _, result in
            if let result {
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                    userInfo: [.announcement: result, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
        }
        .onChange(of: studio.apiKeyCheckFailureMessage) { _, result in
            if let result {
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                    userInfo: [.announcement: "API Key Check Incomplete. " + result, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
        }

        GeminiFilesSettingsSection(studio: studio)
        if hasApiKey {
            Section {
                HStack {
                    Text("Plan Tier")
                        .fontWeight(.medium)
                    Spacer()
                    if studio.busy {
                        ProgressView().controlSize(.small)
                    } else if studio.apiKeyVerified == false {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 8, height: 8)
                            Text("Invalid Key")
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.red)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.red.opacity(0.12), in: Capsule())
                    } else if studio.apiKeyVerified == nil {
                        Text("Not Checked").foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(studio.settings.geminiPlan == "paid" ? Color.blue : Color.secondary)
                                .frame(width: 8, height: 8)
                            Text(studio.settings.geminiPlan == "paid" ? "Paid Plan" : "Free Plan")
                                .fontWeight(.semibold)
                                .foregroundStyle(studio.settings.geminiPlan == "paid" ? Color.blue : Color.primary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(studio.settings.geminiPlan == "paid" ? Color.blue.opacity(0.12) : Color.secondary.opacity(0.12), in: Capsule())
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Account Plan: \(studio.apiKeyVerified == nil ? "Not Checked" : (studio.apiKeyVerified == false ? "Invalid Key" : (studio.settings.geminiPlan == "paid" ? "Paid Plan" : "Free Plan")))")

                if studio.apiKeyVerified == false {
                    Text("The plan tier cannot be determined because the API key is invalid.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if studio.apiKeyVerified == nil {
                    Text("Check the entered API key before showing account information.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(studio.settings.geminiPlan == "paid"
                        ? "Paid plan: higher limits and enterprise data privacy."
                        : "Free plan: standard limits and quota.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: { Text("Account Plan").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
        }

        ForEach((VertexModelPolicy.bundled?.projectModelGroups ?? []).filter { !$0.signInOnly }) { group in
            Section {
                ForEach(group.rows) { row in
                    modelPicker(row)
                }
            } header: {
                Label("Gemini · " + group.title, systemImage: "sparkle").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2)
            }
        }
        Section {
            DisclosureGroup("Advanced", isExpanded: $advancedExpanded) {
                LabeledContent("API version", value: studio.settings.apiVersion)
                    .accessibilityIdentifier("gemini-api-version")
                Picker("Video processing", selection: $studio.settings.videoProcessing) {
                    Text("Agentic").tag("agentic")
                    Text("Static").tag("static")
                }
                .pickerStyle(.menu)
                .contextMenu {
                    choiceMenu($studio.settings.videoProcessing, options: [("agentic", "Agentic"), ("static", "Static")])
                }
                .disabled(!studio.verifiedGeminiKey)
                .accessibilityIdentifier("gemini-video-processing")
                .accessibilityHint("Choose Static for fixed video sampling or Agentic for model-directed video analysis.")
                latestModelsAction
                    .accessibilityIdentifier("gemini-use-latest")
                    .contextMenu { latestModelsAction }
            }
        }
    }

    private var canSelectLatest: Bool {
        studio.canChooseDeveloperModels && studio.availableGeminiModels.contains { !VertexModelPolicy.isRollingAlias($0.name) }
    }

    private var latestModelsAction: some View {
        Button("Use latest available models", systemImage: "arrow.clockwise") {
            guard canSelectLatest else { return }
            // Like the Windows button, this is an explicit edit, never part of a catalog refresh.
            var models = studio.settings.models
            for group in VertexModelPolicy.bundled?.projectModelGroups ?? [] where !group.signInOnly {
                for row in group.rows {
                    let choices = studio.geminiModels(for: row.stage).map(\.name)
                    if let latest = GeminiModelVersion.latest(choices) { models[row.id] = latest }
                }
            }
            studio.settings.models = models
        }
        .disabled(!canSelectLatest)
    }

    private func modelBinding(_ row: VertexModelPolicy.ProjectModelRow) -> Binding<String> {
        Binding(
            get: { studio.settings.models[row.id] ?? studio.settings.models[row.fallback ?? row.stage] ?? "" },
            set: { value in
                guard studio.canChooseDeveloperModels, studio.geminiModels(for: row.stage).contains(where: { $0.name == value }) else { return }
                studio.settings.models[row.id] = value
            }
        )
    }

    private func modelPicker(_ row: VertexModelPolicy.ProjectModelRow) -> some View {
        let selection = modelBinding(row)
        let groups = modelGroups(for: row.stage)
        let current = selection.wrappedValue
        let valid = groups.contains { group in group.options.contains { $0.name == current } }
        let needsChoice = current.isEmpty || VertexModelPolicy.isRollingAlias(current)
        return Picker(row.label, selection: selection) {
            if !valid { Text(needsChoice ? "Choose a model" : "Replace " + AIModelDisplay.name(current)).tag(current).disabled(true) }
            ForEach(groups) { modelGroup in
                modelOptionsSection(modelGroup.group.title, options: modelGroup.options)
            }
        }
        .contextMenu {
            ForEach(groups) { group in
                Section(group.group.title) {
                    choiceMenu(selection, options: group.options.map { ($0.name, AIModelDisplay.name($0.name)) })
                }
            }
        }
        .disabled(!studio.canChooseDeveloperModels || groups.isEmpty)
        .accessibilityIdentifier("gemini-model-" + row.id)
        .accessibilityHint("Choose from models available to your Gemini account.")
    }

    private func modelOptionsSection(_ title: String, options: [GeminiModelOption]) -> some View {
        Section {
            ForEach(options) { option in
                Text(AIModelDisplay.name(option.name)).tag(option.name)
            }
        } header: { Text(title).accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
    }

    private func modelGroups(for stage: String) -> [GeminiModelMenuGroup] {
        let grouped = Dictionary(grouping: studio.geminiModels(for: stage)) { option in
            modelGroup(for: option.name)
        }

        return GeminiModelGroup.allCases.compactMap { group in
            guard let options = grouped[group], !options.isEmpty else { return nil }
            return GeminiModelMenuGroup(
                group: group,
                options: options.sorted {
                    AIModelDisplay.name($0.name).localizedStandardCompare(AIModelDisplay.name($1.name)) == .orderedAscending
                }
            )
        }
    }

    private func modelGroup(for name: String) -> GeminiModelGroup {
        let normalized = name.lowercased()
        if normalized.range(of: #"^(?:models/)?gemini-4(?:[.-]|$)"#, options: .regularExpression) != nil { return .gemini4 }
        if normalized.contains("tts") || normalized.contains("transcribe") { return .speech }
        if normalized.contains("flash-lite") { return .flashLite }
        if normalized.contains("pro") { return .pro }
        if normalized.contains("omni") { return .omni }
        if normalized.contains("flash") { return .flash }
        return .other
    }
}
