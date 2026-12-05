import SwiftUI

private struct GeminiModelRow: Identifiable {
    let id: String
    let label: String
}

private enum GeminiModelGroup: Int, CaseIterable, Identifiable {
    case latest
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
        case .latest: "Latest"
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

    init(studio: StudioModel) {
        self.studio = studio
        _apiKey = State(initialValue: studio.settings.apiKey)
    }

    private var hasApiKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var keyStatusLabel: String {
        guard hasApiKey else { return "No API Key Entered" }
        if studio.busy { return "Checking API key…" }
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
    private let aiProviders = [("vidi", "Vidi Account"), ("developer", "Gemini Developer API")]

    private func choiceMenu(_ selection: Binding<String>, options: [(String, String)]) -> some View {
        ForEach(options, id: \.0) { option in
            Toggle(option.1, systemImage: "cpu", isOn: Binding(get: { selection.wrappedValue == option.0 }, set: { if $0 { selection.wrappedValue = option.0 } }))
        }
    }

    var body: some View {
        Section("AI provider") {
            Picker("Provider", selection: $studio.settings.aiProvider) {
                ForEach(aiProviders, id: \.0) { provider in
                    Text(provider.1).tag(provider.0)
                }
            }.contextMenu { choiceMenu($studio.settings.aiProvider, options: aiProviders) }
        }.disabled(studio.busy)
        outputLanguageSections
        switch studio.settings.aiProvider {
        case "vidi":
            creditModelSections
        default: developerSettings
        }
    }

    @ViewBuilder private var creditModelSections: some View {
        let groups = VertexModelPolicy.bundled?.projectModelGroups ?? []
        ForEach(groups.filter { $0.title == "Local video" || $0.title == "YouTube video" }) { group in
            Section(group.title) {
                ForEach(group.rows) { row in creditModelPicker(row) }
            }
        }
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

                Image(systemName: keyStatusSymbol)
                    .foregroundStyle(keyStatusColor)
                    .help(keyStatusLabel).accessibilityLabel(keyStatusLabel)
                    .accessibilityIdentifier("gemini-key-status")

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
                    .contextMenu { Button("Delete Gemini API Key…", systemImage: "trash", role: .destructive, action: requestKeyDeletion) }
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

            if hasApiKey, let failure = studio.apiKeyCheckFailureMessage {
                Text(failure).font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("Connect to Gemini").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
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
        .onAppear {
            if hasApiKey && studio.apiKeyVerified == nil && !studio.busy && ConnectivityService.shared.available(.gemini) {
                studio.checkGeminiApiKey()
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
                Text(group.title).accessibilityAddTraits(.isHeader).accessibilityHeading(.h2)
            }
        }
        Section {
            DisclosureGroup("Advanced", isExpanded: $advancedExpanded) {
                Picker("Video processing", selection: $studio.settings.videoProcessing) {
                    Text("Agentic").tag("agentic")
                    Text("Static").tag("static")
                }
                .pickerStyle(.menu)
                .accessibilityHint("Choose Static for fixed video sampling or Agentic for model-directed video analysis.")
            }
        }
    }

    @ViewBuilder
    private var outputLanguageSections: some View {
        Section {
            OutputLanguagePicker(title: "Default Language for New Projects", selection: Binding(get: {
                if let value = studio.settings.defaultOutputLanguage { return value }
                let values = Set(["transcript", "summary", "audio_descriptions"].map { studio.settings.outputLanguages[$0] ?? "auto" })
                return values.count == 1 ? values.first! : "auto"
            }, set: { studio.settings.defaultOutputLanguage = $0 }))
        } header: { Text("Language").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
    }

    private func creditModelPicker(_ row: VertexModelPolicy.ProjectModelRow) -> some View {
        let account = BillingAccount.shared
        let speech = row.stage == "tts_audio"
        let analysis = account.managedAnalysisOptions(studio.settings)
        let models = speech ? account.narrationChoices("gemini")?.models ?? [] :
            row.stage == "transcript" ? account.speechTranscriptionModels : analysis
        let key = speech ? (row.id == "tts_audio" ? "narration.gemini.model" : "narration.gemini.model.youtube") : "analysis.gemini." + row.id
        return CreditSettingsChoice(studio: studio, title: row.label, key: key, options: models.map { ($0, modelDisplayName($0)) })
    }

    private func modelBinding(_ row: VertexModelPolicy.ProjectModelRow) -> Binding<String> {
        Binding(
            get: { studio.settings.models[row.id] ?? "" },
            set: { value in
                guard studio.canChooseDeveloperModels, studio.geminiModels(for: row.stage).contains(where: { $0.name == value }) else { return }
                studio.settings.models[row.id] = value
            }
        )
    }

    private func modelPicker(_ row: VertexModelPolicy.ProjectModelRow) -> some View {
        let selection = modelBinding(row)
        let groups = modelGroups(for: row.stage)
        return Picker(row.label, selection: selection) {
            ForEach(groups) { modelGroup in
                modelOptionsSection(modelGroup.group.title, options: modelGroup.options)
            }
        }
        .contextMenu {
            ForEach(groups) { group in
                Section(group.group.title) {
                    choiceMenu(selection, options: group.options.map { ($0.name, modelDisplayName($0.name)) })
                }
            }
        }
        .disabled(!studio.canChooseDeveloperModels || groups.isEmpty)
        .accessibilityIdentifier("gemini-model-" + row.id)
        .accessibilityHint("Choose from models available to your Gemini account.")
    }

    private func modelOptionsSection(_ title: String, options: [GeminiModelOption], exactIDs: Bool = false) -> some View {
        Section {
            ForEach(options) { option in
                Text(exactIDs ? option.name : modelDisplayName(option.name)).tag(option.name)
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
                    modelDisplayName($0.name).localizedStandardCompare(modelDisplayName($1.name)) == .orderedAscending
                }
            )
        }
    }

    private func modelGroup(for name: String) -> GeminiModelGroup {
        let normalized = name.lowercased()
        if normalized.range(of: #"^(?:models/)?gemini-4(?:[.-]|$)"#, options: .regularExpression) != nil { return .gemini4 }
        if normalized.contains("latest") { return .latest }
        if normalized.contains("tts") || normalized.contains("transcribe") { return .speech }
        if normalized.contains("flash-lite") { return .flashLite }
        if normalized.contains("pro") { return .pro }
        if normalized.contains("omni") { return .omni }
        if normalized.contains("flash") { return .flash }
        return .other
    }

    private func modelDisplayName(_ name: String) -> String {
        var tokens = name
            .replacingOccurrences(of: "models/", with: "")
            .split(separator: "-")
            .map(String.init)

        if tokens.first?.lowercased() == "gemini" {
            tokens.removeFirst()
        }

        var qualifiers: [String] = []
        if removeToken("latest", from: &tokens) { qualifiers.append("Latest") }
        if removeToken("preview", from: &tokens) { qualifiers.append("Preview") }
        if removeToken("experimental", from: &tokens) || removeToken("exp", from: &tokens) {
            qualifiers.append("Experimental")
        }
        if removeSequence(["custom", "tools"], from: &tokens) {
            qualifiers.append("Custom Tools")
        }

        var components: [String] = []
        var index = 0
        while index < tokens.count {
            let token = tokens[index].lowercased()
            if token == "flash", index + 1 < tokens.count, tokens[index + 1].lowercased() == "lite" {
                components.append("Flash-Lite")
                index += 2
                continue
            }
            components.append(formattedModelToken(tokens[index]))
            index += 1
        }

        let modelName = (["Gemini"] + components).joined(separator: " ")
        guard !qualifiers.isEmpty else { return modelName }
        return "\(modelName) — \(qualifiers.joined(separator: ", "))"
    }

    private func formattedModelToken(_ token: String) -> String {
        switch token.lowercased() {
        case "tts": "TTS"
        case "pro": "Pro"
        case "flash": "Flash"
        case "lite": "Lite"
        case "omni": "Omni"
        case "transcribe": "Transcribe"
        case "image": "Image"
        case "live": "Live"
        default: token.first?.isNumber == true ? token : token.capitalized
        }
    }

    private func removeToken(_ token: String, from tokens: inout [String]) -> Bool {
        guard let index = tokens.firstIndex(where: { $0.caseInsensitiveCompare(token) == .orderedSame }) else {
            return false
        }
        tokens.remove(at: index)
        return true
    }

    private func removeSequence(_ sequence: [String], from tokens: inout [String]) -> Bool {
        guard sequence.count <= tokens.count else { return false }
        for start in 0...(tokens.count - sequence.count) {
            let candidate = tokens[start..<(start + sequence.count)].map { $0.lowercased() }
            if candidate == sequence {
                tokens.removeSubrange(start..<(start + sequence.count))
                return true
            }
        }
        return false
    }
}
