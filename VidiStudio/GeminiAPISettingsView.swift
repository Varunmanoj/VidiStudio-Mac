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
    @State private var removingGoogleSignIn = false
    @State private var vertexKey = ""
    @State private var vertexStatus = ""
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
    private let aiProviders = [("vidi", "Vidi Account"), ("developer", "Gemini Developer API"), ("vertex", "Vertex AI")]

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
            vertexSettings(cloudOnly: true)
        case "vertex": vertexSettings()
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

    private func clearVertexTestResult() {
        studio.vertexConnectionVerified = false
        studio.vertexConnectionMessage = ""
        studio.vertexConnectionIssue = nil
    }

    private func storeVertexKey(_ value: String) {
        if KeychainStore.vertex.write(value) {
            if !studio.settings.hasPersonalGeminiKey { studio.settings.developerMode = false }
            studio.settings.vertexCredentialRevision += 1
            vertexKey = ""
            vertexStatus = value.isEmpty ? "Key removed" : "Key saved"
        } else { vertexStatus = "Could not update Keychain" }
    }

    @ViewBuilder private var expressKeyActions: some View {
        Button("Save Key") { storeVertexKey(vertexKey) }.disabled(vertexKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Button("Remove Key") { storeVertexKey("") }.disabled(!KeychainStore.vertex.containsValue())
        Button("Use Google sign-in") { studio.settings.vertexAuth = "signin" }
    }

    private func updateGoogleSignIn(disconnect: Bool) {
        Task {
            do {
                if disconnect { try await YouTubeService.shared.disconnectCloudAccount() }
                else { try await YouTubeService.shared.signInToCloud() }
                studio.settings.vertexConnected = KeychainStore.hasVertexSignIn
                studio.invalidateCloudPermissions()
                clearVertexTestResult()
            } catch is CancellationError {
            } catch { studio.error = error.localizedDescription }
        }
    }

    @ViewBuilder private var googleSignInActions: some View {
        Button(studio.settings.vertexConnected ? "Reconnect Google Account" : "Sign in to Google Cloud", systemImage: "person.crop.circle") { updateGoogleSignIn(disconnect: false) }
            .disabled(YouTubeService.shared.signingIn)
        Button("Remove Google sign-in", systemImage: "trash", role: .destructive) { removingGoogleSignIn = true }
            .disabled(!studio.settings.vertexConnected || YouTubeService.shared.signingIn)
    }

    private var testVertexConnection: some View {
        Button("Test Connection", systemImage: "checkmark.circle") { studio.execute("vertex-check", vertexSettingsCheck: true) }
            .disabled(!studio.settings.canTestVertexConnection)
    }

    @ViewBuilder private func vertexSettings(cloudOnly: Bool = false) -> some View {
        let express = !cloudOnly && studio.settings.vertexAuth == "express"
        Section(cloudOnly ? "Google Cloud connection" : "Vertex AI") {
            if !cloudOnly {
                Picker("Authentication", selection: $studio.settings.vertexAuth) {
                    Text("Google sign-in").tag("signin")
                    Text("Express API key").tag("express")
                }.contextMenu { choiceMenu($studio.settings.vertexAuth, options: [("signin", "Google sign-in"), ("express", "Express API key")]) }
            }
            if express {
                SecureField("Vertex AI express API key", text: $vertexKey)
                HStack { expressKeyActions }.contextMenu { expressKeyActions }
                if KeychainStore.vertex.containsValue() { Text("Express key saved") }
            } else {
                let project = Binding(get: { studio.settings.vertexProject }, set: { id in
                    guard studio.settings.vertexProject != id else { return }
                    studio.settings.selectVertexProject(id)
                })
                if !cloudOnly || studio.settings.vertexConnected {
                    CloudSettingsPicker(label: "Google Cloud project ID", project: nil, selection: project,
                                        connected: studio.settings.vertexConnected, accountSession: studio.cloudPermissionsSession)
                    if studio.settings.vertexConnected, !project.wrappedValue.isEmpty {
                        VertexProjectAPIStatus(project: project.wrappedValue, studio: studio)
                            .id(project.wrappedValue)
                    }
                    CloudSettingsPicker(label: "Cloud Storage bucket", project: studio.settings.vertexProject,
                                        selection: $studio.settings.vertexBucket, connected: studio.settings.vertexConnected,
                                        accountSession: studio.cloudPermissionsSession)
                }
                let connected = studio.settings.vertexConnected
                Label(connected ? "Google account connected" : "Signed out",
                      systemImage: connected ? "checkmark.circle.fill" : "person.crop.circle")
                    .foregroundStyle(connected ? Color.green : Color.secondary)
                    .accessibilityIdentifier("vertex-signin-status")
                    .onAppear { studio.settings.vertexConnected = KeychainStore.hasVertexSignIn }
                    .onChange(of: connected) { _, active in
                        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                            userInfo: [.announcement: active ? "Google account connected" : "Signed out", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
                    }
                HStack { googleSignInActions }
                    .contextMenu { googleSignInActions }
                    .alert("Remove Google sign-in from this Mac?", isPresented: $removingGoogleSignIn) {
                        Button("Remove Google sign-in", role: .destructive) { updateGoogleSignIn(disconnect: true) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This removes Google Cloud access from this Mac. Your YouTube accounts and projects stay available.")
                    }
            }
            if !cloudOnly || studio.settings.vertexConnected {
                HStack(spacing: 8) {
                    testVertexConnection.contextMenu { testVertexConnection }
                    if studio.vertexConnectionVerified && studio.settings.canTestVertexConnection {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .accessibilityLabel("Vertex AI connection verified")
                            .accessibilityIdentifier("vertex-test-status")
                            .help("Vertex AI connection verified")
                    }
                }
                .onChange(of: studio.vertexConnectionVerified) { _, verified in
                    if verified {
                        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                            userInfo: [.announcement: "Vertex AI connection verified", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
                    }
                }
            }
            if express && !vertexStatus.isEmpty { Text(vertexStatus) }
            if express, let issue = studio.vertexConnectionIssue {
                VertexSettingsWarning(issue: issue)
            } else if !studio.vertexConnectionMessage.isEmpty { Text(studio.vertexConnectionMessage) }
        }.disabled(studio.busy)
        .onChange(of: studio.settings.vertexAuth) { clearVertexTestResult() }
        .onChange(of: studio.settings.vertexProject) { clearVertexTestResult() }
        .onChange(of: studio.settings.vertexBucket) { clearVertexTestResult() }
        .onChange(of: studio.settings.vertexCredentialRevision) { clearVertexTestResult() }
        let groups = VertexModelPolicy.bundled?.projectModelGroups ?? []
        ForEach(groups.filter { cloudOnly ? studio.settings.vertexConnected && $0.signInOnly : !express || !$0.signInOnly }) { group in
            Section(group.title) {
                ForEach(group.rows.filter { (!express || $0.signInOnly != true) && (!cloudOnly || $0.stage != "tts_audio") }) { row in
                    vertexModelPicker(row, express: express)
                }
            }
        }
    }

    private func vertexModelPicker(_ row: VertexModelPolicy.ProjectModelRow, express: Bool) -> some View {
        let policy = VertexModelPolicy.bundled
        let capability = policy?.stages[row.stage] ?? ""
        let project = studio.settings.vertexProject
        let confirmedCatalog = VertexProjectAvailability.shared.catalogs[project]
        let catalog = express ? policy?.expressModels ?? [] : confirmedCatalog ?? studio.settings.vertexCatalog
        func canSelect() -> Bool {
            express || (studio.settings.vertexConnected && !project.isEmpty && studio.settings.vertexProject == project &&
                VertexProjectAvailability.shared.catalogs[project] != nil)
        }
        let groups = (policy?.groups ?? []).compactMap { group -> (title: String, names: [String])? in
            guard group.capability == capability else { return nil }
            let names = Set(catalog.filter { $0.range(of: group.pattern, options: .regularExpression) != nil }).sorted()
            return names.isEmpty ? nil : (group.title, names)
        }
        let choices = groups.flatMap(\.names)
        func selectedModel(_ saved: [String: String]) -> String {
            [saved[row.id], saved[row.fallback ?? row.stage]].compactMap { $0 }.first(where: choices.contains)
                ?? policy?.preferred[capability]?.first(where: choices.contains) ?? choices.sorted().first ?? ""
        }
        let selection = Binding<String>(get: {
            selectedModel(express ? studio.settings.vertexExpressModels : studio.settings.vertexModels)
        }, set: { value in
            guard canSelect(), choices.contains(value) else { return }
            var saved = express ? studio.settings.vertexExpressModels : studio.settings.vertexModels
            let previous = selectedModel(saved)
            // Keep inherited choices stable when their previous default is edited.
            for dependent in policy?.projectModelGroups.flatMap(\.rows) ?? []
                where dependent.id != row.id && (dependent.fallback ?? dependent.stage) == row.id && saved[dependent.id] == nil {
                saved[dependent.id] = previous
            }
            saved[row.id] = value
            if express { studio.settings.vertexExpressModels = saved }
            else { studio.settings.vertexModels = saved }
        })
        let emptyLabel = express ? "Unavailable in express mode" : "No compatible models"
        return Picker(row.label, selection: selection) {
            if choices.isEmpty { Text(emptyLabel).tag("") }
            ForEach(groups, id: \.title) { group in
                modelOptionsSection(group.title, options: group.names.map(GeminiModelOption.init(name:)), exactIDs: true)
            }
        }
        .accessibilityIdentifier("vertex-model-" + row.id)
        .contextMenu {
            ForEach(groups, id: \.title) { group in
                Section(group.title) { choiceMenu(selection, options: group.names.map { ($0, $0) }) }
            }
        }
        .disabled(!canSelect() || choices.isEmpty)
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

private struct VertexSettingsWarning: View {
    let issue: UserFacingIssue
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(issue.title).font(.headline)
                Text(issue.message).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("vertex-connection-warning")
        .onAppear { AccessibilityNotification.Announcement(issue.title + ". " + issue.message).post() }
    }
}

private struct VertexProjectAPIStatus: View {
    let project: String
    let studio: StudioModel
    @State private var checked = false
    @State private var failure: UserFacingIssue?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let issue = studio.vertexConnectionIssue ?? failure, !studio.vertexConnectionVerified {
                VertexSettingsWarning(issue: issue)
            } else if checked || studio.vertexConnectionVerified {
                Label {
                    Text("Vertex AI API enabled")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            } else {
                Text("Checking Vertex AI API…")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: studio.cloudPermissionsSession) {
            checked = false
            failure = nil
            do {
                try await VertexProjectAvailability.shared.check(project)
                guard !Task.isCancelled else { return }
                if let catalog = VertexProjectAvailability.shared.catalogs[project], studio.settings.vertexProject == project {
                    studio.settings.vertexCatalog = catalog
                    checked = true
                }
            } catch {
                guard !Task.isCancelled else { return }
                failure = UserFacingIssue.forEngine(command: "vertex-check", technicalDetails: error.localizedDescription, connection: .googleSignIn)
            }
        }
        .onChange(of: studio.vertexConnectionVerified) { _, verified in
            if verified { checked = true; failure = nil }
        }
        .onChange(of: studio.vertexConnectionIssue) { _, issue in
            if let issue { failure = issue }
        }
    }
}

private struct CloudSettingsPicker: View {
    let label: String
    // A nil project requests the project list. A bucket list requires a project ID.
    let project: String?
    @Binding var selection: String
    let connected: Bool
    let accountSession: UUID
    @State private var refresh = 0
    @State private var values: [String] = []
    @State private var message = ""
    @State private var loadedRequest: Request?
    private struct Request: Hashable {
        let account: UUID
        let connected: Bool
        let project: String?
        let refresh: Int
    }
    private var request: Request { Request(account: accountSession, connected: connected, project: project, refresh: refresh) }
    private var available: Bool { connected && project != "" }
    private var options: [String] {
        let current = loadedRequest == request ? values : []
        return selection.isEmpty || current.contains(selection) ? current : [selection] + current
    }
    private var placeholder: String { project == nil ? "Choose a project" : "Choose a bucket" }
    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selection, forType: .string)
    }

    @ViewBuilder private var actions: some View {
        Button("Copy " + label, systemImage: "doc.on.doc", action: copy)
            .help("Copy " + label).disabled(selection.isEmpty)
        Button("Clear " + label, systemImage: "trash", role: .destructive) { selection = "" }
            .help("Clear " + label).disabled(selection.isEmpty)
        Button("Refresh " + label, systemImage: "arrow.clockwise") { refresh += 1 }
            .help("Refresh " + label).disabled(!available)
    }

    var body: some View {
        LabeledContent(label) {
            HStack {
                Picker("", selection: $selection) {
                    Text(placeholder).tag("")
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().accessibilityLabel(label).disabled(!available)
                .contextMenu {
                    ForEach(options, id: \.self) { id in
                        Toggle(id, systemImage: project == nil ? "folder" : "externaldrive",
                               isOn: Binding(get: { selection == id }, set: { if $0 && available { selection = id } }))
                            .disabled(!available)
                    }
                    actions
                }
                HStack { actions }.labelStyle(.iconOnly).contextMenu { actions }
            }
        }
        .task(id: request) {
            let key = request
            message = ""
            guard available else { values = []; loadedRequest = nil; return }
            message = project == nil ? "Loading projects…" : "Loading buckets…"
            do {
                let query = key.project.map(CloudSettingsQuery.buckets) ?? .projects
                let list = try await query.load()
                guard !Task.isCancelled else { return }
                values = list
                loadedRequest = key
                message = list.isEmpty ? (project == nil ? "No accessible Cloud projects." : "No buckets in this project.") : ""
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
        }
        if available && !message.isEmpty { Text(message).foregroundStyle(.secondary) }
    }

}

extension VertexProjectAvailability {
    func check(_ project: String) async throws {
        let id = begin(project)
        do {
            let catalog = try await CloudSettingsQuery.vertexAPI(project).load()
            finish(project, id, enabled: true, catalog: catalog)
        } catch {
            finish(project, id, enabled: UserFacingIssue.disabledVertexAPI(error.localizedDescription) == nil ? nil : false)
            throw error
        }
    }
}

private enum CloudSettingsQuery: Sendable {
    case projects
    case buckets(String)
    case vertexAPI(String)

    func load() async throws -> [String] {
        struct Model: Decodable { let name: String }
        struct Response: Decodable {
            let cloudProjects: [CloudProjectChoice]?
            let cloudBuckets: [String]?
            let vertexModels: [Model]?
            let error: Bool?
            let message: String?
        }
        let project: String?
        let arguments: [String]
        let fallback: String
        switch self {
        case .projects:
            project = nil; arguments = ["cloud-projects"]; fallback = "Could not load Cloud projects."
        case .buckets(let id):
            project = id; arguments = ["cloud-browse", "--source-project", id]; fallback = "Could not load buckets."
        case .vertexAPI(let id):
            project = id; arguments = ["vertex-check"]; fallback = "Could not check the Vertex AI API."
        }
        let engine = Bundle.main.resourceURL!.appendingPathComponent("Engine/vidistudio-engine")
        let savedConfig = StudioSettings.url
        return try await Task.detached(priority: .utility) {
            let temporaryConfig = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { if project != nil { try? FileManager.default.removeItem(at: temporaryConfig) } }
            if let project { try JSONEncoder().encode(["aiProvider": "vertex", "vertexAuth": "signin", "vertexProject": project]).write(to: temporaryConfig, options: .atomic) }
            let process = Process()
            process.executableURL = engine
            process.arguments = arguments
            process.environment = ProcessInfo.processInfo.environment.merging([
                "VIDISTUDIO_CONFIG": (project == nil ? savedConfig : temporaryConfig).path
            ]) { _, new in new }
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let replies = data.split(separator: 10).compactMap { try? JSONDecoder().decode(Response.self, from: Data($0)) }
            if process.terminationStatus == 0 {
                if case .projects = self, let list = replies.compactMap(\.cloudProjects).last { return list.map(\.id) }
                if case .buckets = self, let list = replies.compactMap(\.cloudBuckets).last { return list }
                if case .vertexAPI = self, let models = replies.compactMap(\.vertexModels).last { return models.map(\.name) }
            }
            throw NSError(domain: "VidiStudio.CloudSettings", code: 1, userInfo: [
                NSLocalizedDescriptionKey: replies.last(where: { $0.error == true })?.message ?? fallback
            ])
        }.value
    }
}
