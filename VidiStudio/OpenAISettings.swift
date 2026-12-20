import AppKit
import SwiftUI
import Combine

@MainActor enum APIKeyClipboard {
    static func canCopy(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // Resolve the masked field only when the user explicitly asks to copy.
    @discardableResult
    static func copy(_ value: String, to board: NSPasteboard = .general) -> Bool {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return false }
        let item = NSPasteboardItem()
        guard item.setString(key, forType: .string),
              item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")),
              item.setData(Data(), forType: .init("org.nspasteboard.TransientType")) else { return false }
        board.prepareForNewContents(with: .currentHostOnly)
        return board.writeObjects([item])
    }
}

struct APIKeyCopyButton: View {
    let provider: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "doc.on.doc") }
            .buttonStyle(.borderless)
            .help("Copy \(provider) API key")
            .accessibilityLabel("Copy \(provider) API key")
            .accessibilityIdentifier(provider.lowercased() + "-key-copy-icon")
    }
}

struct APIKeyStatusIcon: View {
    let symbol: String
    let color: Color
    let label: String
    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(color)
            .help(label)
            .accessibilityLabel(label)
    }
}

struct OpenAICatalog: Decodable {
    struct Preset: Decodable {
        let models: [String: String]
        let reasoning: String
        let detail: String
    }
    let models: [String: [String]]
    let voices: [String]
    let levels: [String]
    let presets: [String: Preset]

    static let bundled: OpenAICatalog? = {
        struct Defaults: Decodable { let providerCatalog: OpenAICatalog }
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("Engine/_internal/ai-defaults.json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Defaults.self, from: data).providerCatalog
    }()
}

extension StudioSettings {
    static let analysisTasks = [
        ("transcript", "Transcription"), ("summary", "Video summaries"),
        ("audio_descriptions", "Audio descriptions"), ("screen_text", "On-screen text"),
        ("text_rewrite", "Rewrites, translation and alignment"),
    ]

    func openAIChoices(_ task: String) -> [String] {
        let bundled = OpenAICatalog.bundled?.models[task] ?? []
        let discovered = openAIVideoModels?[task] ?? []
        return (bundled + discovered).filter { openAIModelIDs.contains($0) }
    }

    mutating func useOpenAIPreset(_ name: String) {
        guard let preset = OpenAICatalog.bundled?.presets[name] else { return }
        openAIProfile = name
        openAIReasoning = preset.reasoning
        openAIDetail = preset.detail
        openAIModels = preset.models
    }

    func localProvider(_ task: String) -> String {
        guard let value = localProviderOverrides[task], value != "default" else { return localAIProvider }
        return value
    }
}

extension StudioModel {
    var openAIReady: Bool {
        settings.openAIKeyValid && DeveloperKeyVerification.openAI.accepts(settings.openAIKey)
    }

    // Choosing a saved provider does not need a network connection. Running a
    // task also checks connectivity, model access and project prerequisites.
    var verifiedGeminiKey: Bool {
        DeveloperKeyVerification.shared.accepts(settings.apiKey)
    }

    func canSelectProvider(_ id: String, task: String? = nil) -> Bool {
        switch id {
        case "gemini", "gemini-developer": return verifiedGeminiKey
        case "openai":
            guard openAIReady else { return false }
            guard let task else { return true }
            let steps = task == "transcript" ? ["transcript", "local_video"] : [task]
            return steps.allSatisfy { !settings.openAIChoices($0).isEmpty }
        case "default":
            return settings.localAIProvider != "default" && canSelectProvider(settings.localAIProvider, task: task)
        default: return true // Local speech, independent voice services and non-AI labels.
        }
    }

    func replaceOpenAIKey(_ input: String) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value != settings.openAIKey else { return }
        guard KeychainStore.openAI.write(value) else {
            openAIKeyStatus = "storage"
            openAIKeyMessage = "Could not update the OpenAI key in Keychain."
            return
        }
        DeveloperKeyVerification.openAI.invalidate()
        settings.openAIKeyValid = false
        settings.openAIModelIDs = []
        settings.openAIVideoModels = nil
        openAIKeyStatus = "unchecked"
        openAIKeyMessage = value.isEmpty ? "OpenAI API key removed." : "OpenAI key not checked."
    }

    func checkOpenAIKey() {
        guard !busy, !settings.openAIKey.isEmpty else { return }
        DeveloperKeyVerification.openAI.beginCheck()
        openAIKeyStatus = "checking"
        openAIKeyMessage = "Checking OpenAI API key…"
        execute("check-openai-key") { [weak self] _ in
            guard let self, self.openAIKeyMessage == "Checking OpenAI API key…" else { return }
            self.openAIKeyStatus = "unavailable"
            self.openAIKeyMessage = "Could not verify the OpenAI API key. Try again."
        }
    }

    func handleOpenAIKeyResult(_ event: [String: Any], key: String, revision: UUID) {
        guard let status = event["keyStatus"] as? String, revision == DeveloperKeyVerification.openAI.revision,
              key == settings.openAIKey else { return }
        openAIKeyStatus = status
        if status == "valid", let ids = event["openAIModelIDs"] as? [String] {
            DeveloperKeyVerification.openAI.accept(key, revision: revision)
            settings.openAIModelIDs = ids
            settings.openAIVideoModels = event["openAIVideoModels"] as? [String: [String]]
            settings.openAIKeyValid = true
            openAIKeyMessage = ids.isEmpty ? "Key verified. No supported models available." :
                "OpenAI API key verified. \(ids.count) supported models."
        } else {
            if status == "invalid" || status == "missing" {
                DeveloperKeyVerification.openAI.invalidate()
                settings.openAIKeyValid = false
                settings.openAIModelIDs = []
                settings.openAIVideoModels = nil
            }
            openAIKeyMessage = (event["validationMessage"] ?? event["message"]) as? String ?? "OpenAI key check incomplete."
        }
    }
}

/// The native picker and its keyboard-accessible context menu share one binding.
struct ProviderChoice: View {
    let title: String
    let id: String
    @Binding var value: String
    let options: [(String, String)]
    var icon = "cpu"
    var enabled = true
    var canSelect: (String) -> Bool = { _ in true }

    private func symbol(_ choice: (String, String)) -> String {
        if choice.0 == "default" {
            return choice.1 == ProviderDisplay.inherited("openai") ? "circle.circle" : "sparkle"
        }
        return ProviderDisplay.symbol(choice.0, fallback: icon)
    }

    private var selection: Binding<String> {
        Binding(get: { value }, set: { next in
            guard enabled, canSelect(next), options.contains(where: { $0.0 == next }) else { return }
            value = next
        })
    }

    var body: some View {
        Picker(title, selection: selection) {
            if !options.contains(where: { $0.0 == value }) {
                Text(options.isEmpty ? "Unavailable" : "Replace " + AIModelDisplay.name(value)).tag(value).selectionDisabled(true)
            }
            ForEach(options, id: \.0) { option in
                Label(option.1, systemImage: symbol(option)).tag(option.0)
                    .selectionDisabled(!canSelect(option.0))
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier(id)
        .contextMenu {
            ForEach(options, id: \.0) { item in
                Toggle(item.1, systemImage: symbol(item), isOn: Binding(get: { value == item.0 }, set: { checked in
                    if checked { selection.wrappedValue = item.0 }
                })).disabled(!enabled || !canSelect(item.0))
                .accessibilityIdentifier(id + "-" + item.0)
            }
        }
        .disabled(!enabled || options.isEmpty)
    }
}

struct OpenAISettingsSections: View {
    @Bindable var studio: StudioModel
    @Environment(\.openURL) private var openURL
    @State private var input = ""
    @State private var copyFeedback: String?

    private func copyKey() {
        guard present else { return }
        let message = APIKeyClipboard.copy(input) ? "OpenAI API key copied." : "Couldn’t copy the OpenAI API key."
        copyFeedback = message
        AccessibilityNotification.Announcement(message).post()
    }
    private let providers = [("gemini-developer", "Gemini"), ("openai", "OpenAI")]
    private let profiles = [("lower", "Lower cost"), ("balanced", "Balanced"), ("higher", "Higher quality")]
    private var present: Bool { APIKeyClipboard.canCopy(input) }
    private var canCheck: Bool {
        !studio.busy && present && input.trimmingCharacters(in: .whitespacesAndNewlines) == studio.settings.openAIKey
    }
    private var status: String {
        if !studio.openAIKeyMessage.isEmpty { return studio.openAIKeyMessage }
        if studio.openAIReady { return "OpenAI API key verified. \(studio.settings.openAIModelIDs.count) supported models." }
        return present ? "OpenAI key not checked." : "No OpenAI API key entered."
    }
    private var checkFailed: Bool {
        !["unchecked", "checking", "valid"].contains(studio.openAIKeyStatus)
    }
    private var statusSymbol: String {
        if studio.openAIKeyStatus == "checking" { return "clock" }
        if studio.openAIKeyStatus == "invalid" { return "xmark.circle.fill" }
        if checkFailed { return "exclamationmark.triangle.fill" }
        return studio.openAIReady ? "checkmark.circle.fill" : "key"
    }
    private var statusColor: Color {
        if studio.openAIKeyStatus == "invalid" { return .red }
        if checkFailed || studio.openAIKeyStatus == "checking" { return .secondary }
        return studio.openAIReady ? .green : .secondary
    }
    private func check() {
        guard canCheck else { return }
        studio.checkOpenAIKey()
    }
    private func delete() {
        guard !studio.busy, present, DeletionConfirmation.askToDeleteAPIKey(for: "OpenAI"), !studio.busy else { return }
        studio.replaceOpenAIKey("")
        input = studio.settings.openAIKey
    }
    private func manage() {
        if let url = URL(string: "https://platform.openai.com/api-keys") { openURL(url) }
    }
    @ViewBuilder private var connectionMenu: some View {
        Button("Check API Key & Reload Models", systemImage: "arrow.clockwise", action: check).disabled(!canCheck)
        Button("Open OpenAI API Keys", systemImage: "arrow.up.right.square", action: manage)
        Button("Copy OpenAI API Key", systemImage: "doc.on.doc", action: copyKey).disabled(!present)
        Button("Delete OpenAI API Key…", systemImage: "trash", role: .destructive, action: delete).disabled(!present || studio.busy)
    }

    var body: some View {
        Section {
            ProviderChoice(title: "Default provider", id: "local-ai-provider", value: $studio.settings.localAIProvider,
                           options: providers, icon: "sparkles", canSelect: { studio.canSelectProvider($0) })
            ForEach(StudioSettings.analysisTasks, id: \.0) { task in
                ProviderChoice(title: task.1, id: "local-provider-" + task.0, value: override(task.0),
                               options: [("default", ProviderDisplay.inherited(studio.settings.localAIProvider))] + providers, icon: "sparkles",
                               canSelect: { studio.canSelectProvider($0, task: task.0) })
            }
            defaultLanguagePicker(forYouTube: false)
            defaultLanguagePicker(forYouTube: true)
        } header: { Text("AI Processing").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
        Section {
            HStack(spacing: 8) {
                SecureField("API key", text: $input)
                    .accessibilityLabel("OpenAI API key")
                    .accessibilityIdentifier("openai-api-key")
                    .onSubmit(check)
                    .onChange(of: input) { _, value in
                        copyFeedback = nil
                        studio.replaceOpenAIKey(value)
                    }
                APIKeyStatusIcon(symbol: statusSymbol, color: statusColor, label: status)
                    .accessibilityIdentifier("openai-key-status")
                APIKeyCopyButton(provider: "OpenAI", action: copyKey)
                    .disabled(!present)
                    .contextMenu { connectionMenu }
                if present {
                    Button(role: .destructive, action: delete) {
                        Image(systemName: "trash").foregroundStyle(.red)
                    }.buttonStyle(.borderless).disabled(studio.busy)
                    .help("Delete OpenAI API key").accessibilityLabel("Delete OpenAI API key")
                    .accessibilityIdentifier("openai-key-delete-icon")
                    .contextMenu { connectionMenu }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { connectionButtons }
                VStack(alignment: .leading, spacing: 8) { connectionButtons }
            }
            .contextMenu { connectionMenu }
            if let copyFeedback { Text(copyFeedback).font(.caption).foregroundStyle(.secondary) }
            if checkFailed || (studio.openAIReady && studio.settings.openAIModelIDs.isEmpty) {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        } header: { Label("Connect to OpenAI", systemImage: "circle.circle").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
        .onAppear { input = studio.settings.openAIKey }
        .onChange(of: studio.openAIKeyMessage) { _, message in
            if !message.isEmpty {
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                    userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
        }
        if let catalog = OpenAICatalog.bundled { modelSection(catalog) }
    }

    private var storedLocalLanguage: String {
        if let value = studio.settings.defaultOutputLanguage { return value }
        let values = Set(OnlineRequirements.tasks("analyze").map { studio.settings.outputLanguages[$0] ?? "auto" })
        return values.count == 1 ? values.first! : "auto"
    }

    private func defaultLanguagePicker(forYouTube youtube: Bool) -> some View {
        let options = youtube ? OutputLanguage.options : studio.settings.generationLanguages()
        let selection = Binding(get: {
            let saved = (youtube ? studio.settings.defaultYouTubeOutputLanguage : nil) ?? storedLocalLanguage
            return options.contains(where: { $0.id == saved }) ? saved : "auto"
        }, set: { value in
            if youtube {
                studio.settings.defaultYouTubeOutputLanguage = value
            } else {
                if studio.settings.defaultYouTubeOutputLanguage == nil {
                    studio.settings.defaultYouTubeOutputLanguage = storedLocalLanguage
                }
                studio.settings.defaultOutputLanguage = value
            }
        })
        return OutputLanguagePicker(title: youtube ? "Default Language for New YouTube Projects" : "Default Language for New Local Projects",
                                    selection: selection, options: options, showsChoicesMenu: true)
            .accessibilityIdentifier(youtube ? "youtube-output-language" : "gemini-output-language")
    }

    @ViewBuilder private var connectionButtons: some View {
        Button("Check API Key & Reload Models", systemImage: "arrow.clockwise", action: check)
            .accessibilityLabel("Check OpenAI API Key & Reload Models").accessibilityIdentifier("openai-key-check")
            .disabled(!canCheck)
        Button("Open OpenAI API Keys", systemImage: "arrow.up.right.square", action: manage)
            .accessibilityIdentifier("openai-keys-site")
    }

    private func override(_ task: String) -> Binding<String> {
        Binding(get: { studio.settings.localProviderOverrides[task] ?? "default" }, set: { id in
            studio.settings.localProviderOverrides[task] = id == "default" ? nil : id
        })
    }
    private func openAIModel(_ key: String) -> Binding<String> {
        Binding(get: { studio.settings.openAIModels[key] ?? "" }, set: { value in
            studio.settings.openAIModels[key] = value
        })
    }
    private func modelSection(_ catalog: OpenAICatalog) -> some View {
        let levels = catalog.levels.map { ($0, $0.capitalized) }
        let ready = studio.openAIReady
        let quality = Binding(get: { studio.settings.openAIProfile }, set: { name in
            if name == "custom" { studio.settings.openAIProfile = name }
            else { studio.settings.useOpenAIPreset(name) }
        })
        let choices = [("transcript", "Speech transcription"), ("local_video", "Transcript timing")] + StudioSettings.analysisTasks.dropFirst()
        return Section {
            ProviderChoice(title: "Quality", id: "openai-quality", value: quality,
                           options: profiles + [("custom", "Custom")], icon: "slider.horizontal.3",
                           enabled: ready, canSelect: { name in
                               name == "custom" || studio.settings.openAIModelIDs.contains(catalog.presets[name]?.models["text_rewrite"] ?? "")
                           })
            if studio.settings.openAIProfile == "custom" {
                ForEach(choices, id: \.0) { task in
                    ProviderChoice(title: task.1, id: "openai-model-" + task.0, value: openAIModel(task.0),
                                   options: (ready ? studio.settings.openAIChoices(task.0) : catalog.models[task.0] ?? [])
                                    .map { ($0, AIModelDisplay.name($0)) }, enabled: ready)
                }
                ProviderChoice(title: "Reasoning", id: "openai-reasoning", value: $studio.settings.openAIReasoning, options: levels, enabled: ready)
                ProviderChoice(title: "Output detail", id: "openai-detail", value: $studio.settings.openAIDetail,
                               options: levels, icon: "text.alignleft", enabled: ready)
            }
        } header: { Label("OpenAI · Local video", systemImage: "circle.circle").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
    }
}

struct OpenAIVoiceSettings: View {
    @Bindable var studio: StudioModel
    @State private var preview = GeminiVoicePreview()
    @State private var sample = "Hello. This is a sample of audio description narration in VidiStudio."
    private var active: Bool { preview.loading || preview.playing }
    private var canPlay: Bool {
        studio.canSelectProvider("openai", task: "tts_audio") && !studio.busy && !VoiceSampleSession.shared.busy && !sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && sample.count <= 500 && (preview.hasCached(settings: studio.voiceSettings, text: sample)
                                     || studio.speechReady(studio.voiceSettings))
    }
    private func play() {
        guard canPlay else { return }
        preview.play(settings: studio.voiceSettings, text: sample)
    }
    private func stop() {
        guard active else { return }
        preview.stop()
    }
    private var canTune: Bool { studio.canSelectProvider("openai", task: "tts_audio") }

    private func tuningSlider(_ title: String, id: String, value: Binding<Int?>,
                              range: ClosedRange<Int>, step: Int, icon: String) -> some View {
        let choices = Array(stride(from: range.lowerBound, through: range.upperBound, by: step))
        let selection = Binding<Double> {
            let percent = value.wrappedValue ?? 100
            return Double(choices.contains(percent) ? percent : 100) / 100
        } set: { next in
            guard canTune else { return }
            let percent = Int((next * 100).rounded())
            if choices.contains(percent) { value.wrappedValue = percent }
        }
        return speechSlider(title, value: selection,
                            range: Double(range.lowerBound) / 100...Double(range.upperBound) / 100,
                            step: Double(step) / 100, id: id)
            .disabled(!canTune)
            .contextMenu {
                ForEach(choices, id: \.self) { percent in
                    Toggle("\(percent)%", systemImage: icon, isOn: Binding {
                        Int((selection.wrappedValue * 100).rounded()) == percent
                    } set: { checked in
                        if checked { selection.wrappedValue = Double(percent) / 100 }
                    })
                    .disabled(!canTune)
                    .accessibilityIdentifier(id + "-" + String(percent))
                }
            }
    }

    var body: some View {
        Section {
            Text("OpenAI voices are AI-generated.").font(.callout)
            if !studio.openAIReady { Text("Verify your OpenAI API key in Settings > AI.").foregroundStyle(.secondary) }
            ProviderChoice(title: "Model", id: "openai-speech-model", value: $studio.voiceSettings.openAISpeechModel,
                           options: (studio.openAIReady ? studio.voiceSettings.openAIChoices("tts_audio") :
                                OpenAICatalog.bundled?.models["tts_audio"] ?? []).map { ($0, AIModelDisplay.name($0)) },
                           enabled: studio.canSelectProvider("openai", task: "tts_audio"))
            ProviderChoice(title: "Voice", id: "openai-voice", value: $studio.voiceSettings.openAIVoice,
                           options: (OpenAICatalog.bundled?.voices ?? []).map { ($0, $0.capitalized) }, icon: "waveform",
                           enabled: studio.canSelectProvider("openai", task: "tts_audio"))
            tuningSlider("Speech rate", id: "openai-speech-rate", value: $studio.voiceSettings.openAISpeechRate,
                         range: 50...150, step: 10, icon: "speedometer")
            tuningSlider("Pitch", id: "openai-speech-pitch", value: $studio.voiceSettings.openAISpeechPitch,
                         range: 80...120, step: 5, icon: "waveform")
            tuningSlider("Speech volume", id: "openai-speech-volume", value: $studio.voiceSettings.openAISpeechVolume,
                         range: 10...100, step: 10, icon: "speaker.wave.2")
            TextField("Sample text", text: $sample, axis: .vertical).lineLimit(2...4)
            HStack {
                Button(active ? "Stop Sample" : "Play Sample", systemImage: active ? "stop.circle" : "play.circle") {
                    if active { stop() } else { play() }
                }
                .accessibilityIdentifier("openai-voice-sample")
                .disabled(!active && !canPlay)
                .contextMenu {
                    Button("Play Sample", systemImage: "play.circle", action: play).disabled(!canPlay)
                    Button("Stop Sample", systemImage: "stop.circle", action: stop).disabled(!active)
                }
                NarrationDefaultsButton(id: "openai-controls-reset") {
                    preview.stop()
                    var settings = studio.voiceSettings
                    settings.openAISpeechRate = nil
                    settings.openAISpeechPitch = nil
                    settings.openAISpeechVolume = nil
                    studio.voiceSettings = settings
                }
                if preview.loading { ProgressView().controlSize(.small).accessibilityLabel("Generating voice sample") }
            }
            if let error = preview.error { Text(error).foregroundStyle(.red) }
        } header: { Label("OpenAI Voices", systemImage: "circle.circle").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
        .onChange(of: studio.voiceSettings.narrationSignature) { _, _ in preview.stop() }
        .onChange(of: studio.voiceSettingsSource) { _, _ in preview.stop() }
        .onChange(of: sample) { _, _ in preview.stop() }
        .onReceive(Timer.publish(every: 0.3, on: .main, in: .common).autoconnect()) { _ in preview.updatePlayback() }
        .onDisappear { preview.cleanUp() }
    }
}
