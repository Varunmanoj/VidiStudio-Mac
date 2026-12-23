import SwiftUI
import AppKit
import FinderSync

private struct ProjectPlaybackPreferenceControls: View {
    let folder: URL?
    let projectID: String
    let projectName: String
    @State private var narrationEnabled: Bool
    @State private var followEnabled: Bool

    init(folder: URL?, projectID: String, projectName: String) {
        self.folder = folder
        self.projectID = projectID
        self.projectName = projectName
        _narrationEnabled = State(initialValue: ProjectPlaybackPreferences.narrationEnabled(
            folder: folder,
            projectID: projectID
        ))
        _followEnabled = State(initialValue: ProjectPlaybackPreferences.followEnabled(
            folder: folder,
            projectID: projectID
        ))
    }

    var body: some View {
        Toggle("Narration during playback", isOn: $narrationEnabled)
            .accessibilityHint("Turns synchronized narration on or off for \(projectName) and saves the choice in this project")
            .onChange(of: narrationEnabled) { _, enabled in
                ProjectPlaybackPreferences.setNarrationEnabled(
                    enabled,
                    folder: folder,
                    projectID: projectID
                )
            }
            .onReceive(NotificationCenter.default.publisher(for: .vidiStudioProjectNarrationDidChange)) { notification in
                guard notification.userInfo?["projectID"] as? String == projectID,
                      let enabled = notification.userInfo?["enabled"] as? Bool,
                      narrationEnabled != enabled else { return }
                narrationEnabled = enabled
            }
        Toggle("Follow synchronized transcript", isOn: $followEnabled)
            .accessibilityHint("Follows the active transcript or description while \(projectName) plays")
            .onChange(of: followEnabled) { _, enabled in
                ProjectPlaybackPreferences.setFollowEnabled(
                    enabled,
                    folder: folder,
                    projectID: projectID
                )
            }
            .onReceive(NotificationCenter.default.publisher(for: .vidiStudioProjectFollowDidChange)) { notification in
                guard notification.userInfo?["projectID"] as? String == projectID,
                      let enabled = notification.userInfo?["enabled"] as? Bool,
                      followEnabled != enabled else { return }
                followEnabled = enabled
            }
    }
}

/// Both the color swatch and its context-menu command activate this native well.
private struct SearchHighlightColorWell: NSViewRepresentable {
    @Binding var color: Color
    let activationRequest: Int

    final class Coordinator: NSObject {
        var color: Binding<Color>
        var lastActivationRequest = 0
        init(color: Binding<Color>) { self.color = color }
        @objc func changed(_ sender: NSColorWell) { color.wrappedValue = Color(nsColor: sender.color) }
    }
    func makeCoordinator() -> Coordinator { Coordinator(color: $color) }
    func makeNSView(context: Context) -> NSColorWell {
        let well = NSColorWell()
        well.colorWellStyle = .minimal
        well.isContinuous = true
        well.target = context.coordinator
        well.action = #selector(Coordinator.changed(_:))
        well.setAccessibilityLabel("Search highlight color")
        well.setAccessibilityIdentifier("search-highlight-color")
        return well
    }
    func updateNSView(_ well: NSColorWell, context: Context) {
        context.coordinator.color = $color
        well.color = NSColor(color)
        if context.coordinator.lastActivationRequest != activationRequest {
            context.coordinator.lastActivationRequest = activationRequest
            DispatchQueue.main.async { well.activate(true) }
        }
    }
    static func dismantleNSView(_ well: NSColorWell, coordinator: Coordinator) { well.deactivate() }
}

struct SettingsView: View {
    @Bindable var studio: StudioModel
    @Bindable var openProjects: OpenProjectRegistry
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var requestedProject: OpenProjectReference?
    @State private var requestedProjectWasOpen = false
    @AppStorage("projectSettingsSelection") private var selectedSettingsProjectID = ""
    private var settingsProjects: [OpenProjectReference] {
        guard let requestedProject, !requestedProjectWasOpen || openProjects.projects.contains(where: { $0.id == requestedProject.id }) else { return openProjects.projects }
        return [requestedProject] + openProjects.projects.filter { $0.id != requestedProject.id }
    }
    @State private var soundPreview = SettingsSoundPreview()
    @State private var assistantPromptsExpanded = false
    @State private var shortcutReferenceExpanded = false
    @State private var shortcutSearchQuery = ""
    @State private var shortcutSearchUsesExactKey = false
    @State private var shortcutSearchCaptureRevision = 0
    @State private var collapsedShortcutSearchSections: Set<ShortcutReferenceView.Category> = []
    @FocusState private var shortcutSearchFocused: Bool
    @State private var expandedShortcutSections: Set<ShortcutReferenceView.Category> = []
    @State private var searchHighlightColorRequest = 0
    @State private var expandedPromptStages: Set<String> = []
    @State private var finderExtensionEnabled = FIFinderSyncController.isExtensionEnabled
    private var section: String { studio.settingsSection }
    private var sections: [String] {
        var sections = ["Appearance", "Projects", "Narration", "Gemini", ConnectedAssistants.section]
        if studio.settings.developerModeEnabled { sections.append("Developer prompts") }
        sections += ["Storage", "Help", "About"]
        return sections
    }
    private let sectionIcons = [ ConnectedAssistants.section: "link", "Appearance": "circle.lefthalf.filled", "Projects": "rectangle.stack", "Narration": "speaker.wave.2", "Gemini": "sparkles", "Developer prompts": "text.bubble", "Storage": "folder", "Help": "questionmark.circle", "About": "info.circle"]
    private let promptStageOrder = ["multilingual_media", "transcript", "youtube_transcript", "summary", "audio_descriptions", "screen_text", "youtube_screen_text", "text_rewrite", "tts_audio"]
    private func prompt(_ stage: String, _ key: String) -> Binding<String> {
        Binding(get: { studio.settings.prompts[stage]?[key] ?? "" }, set: { studio.settings.prompts[stage, default: [:]][key] = $0 })
    }
    private var interfaceAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.22)
    }
    private func developerPromptField(_ stage: String, _ key: String, _ label: String, height: CGFloat) -> some View {
        let value = prompt(stage, key)
        let name = "\(promptTitle(stage)) \(label)"
        let copy = {
            guard studio.settings.developerModeEnabled, !value.wrappedValue.isEmpty else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let copied = pasteboard.setString(value.wrappedValue, forType: .string)
            AccessibilityNotification.Announcement(copied ? "\(name) copied" : "Could not copy \(name)").post()
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(.caption)
                Spacer()
                Button("Copy", systemImage: "doc.on.doc", action: copy)
                    .accessibilityIdentifier("developer-copy-\(stage)-\(key)")
                    .accessibilityLabel("Copy \(name)")
                    .help("Copy \(name)")
                    .contextMenu {
                        Button("Copy \(name)", systemImage: "doc.on.doc", action: copy)
                            .disabled(value.wrappedValue.isEmpty)
                    }
                    .disabled(value.wrappedValue.isEmpty)
            }
            TextEditor(text: value).frame(minHeight: height).accessibilityLabel(name)
        }
    }

    private func promptExpanded(_ stage: String) -> Binding<Bool> {
        Binding(
            get: { expandedPromptStages.contains(stage) },
            set: { expanded in
                if expanded {
                    expandedPromptStages.insert(stage)
                } else {
                    expandedPromptStages.remove(stage)
                }
            }
        )
    }
    private func promptTitle(_ stage: String) -> String {
        [
            "multilingual_media": "Multilingual Media",
            "audio_descriptions": "Audio Descriptions",
            "screen_text": "Screen Text",
            "text_rewrite": "Text Rewrite",
            "tts_audio": "Narration Audio",
            "youtube_screen_text": "YouTube Screen Text",
            "youtube_transcript": "YouTube Transcript",
        ][stage] ?? stage.replacingOccurrences(of: "_", with: " ").capitalized
    }
    private var orderedPromptStages: [String] {
        studio.settings.prompts.keys.sorted {
            let left = promptStageOrder.firstIndex(of: $0) ?? promptStageOrder.count
            let right = promptStageOrder.firstIndex(of: $1) ?? promptStageOrder.count
            return left == right ? $0 < $1 : left < right
        }
    }
    private var helpSection: some View {
        let reference = ShortcutReferenceView(expandedSections: $expandedShortcutSections,
                                              referenceExpanded: $shortcutReferenceExpanded,
                                              searchQuery: $shortcutSearchQuery,
                                              searchUsesExactKey: $shortcutSearchUsesExactKey,
                                              searchCaptureRevision: $shortcutSearchCaptureRevision,
                                              collapsedSearchSections: $collapsedShortcutSearchSections,
                                              searchFocused: $shortcutSearchFocused)
        let searchKeys = ShortcutSearchKeys(isCaptureFocused: shortcutSearchFocused,
                                            onFind: { reference.focusSearch() },
                                            onCapture: { reference.captureShortcut($0) })
        return Section {
            Button("Open VidiStudio Help", systemImage: "questionmark.circle") { StudioHelp.open() }
            DisclosureGroup("Keyboard shortcut reference", isExpanded: $shortcutReferenceExpanded) {
                reference
            }
            .animation(interfaceAnimation, value: shortcutReferenceExpanded)
            .background { searchKeys.frame(width: 0, height: 0).accessibilityHidden(true) }
            .contextMenu {
                Toggle("Keyboard shortcut reference", isOn: $shortcutReferenceExpanded)
                    .accessibilityIdentifier("settings-shortcut-reference")
                Divider()
                reference.bulkActions
                Divider()
                reference.searchActions
            }
        } header: {
            Text("Help and keyboard shortcuts").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2)
        }
    }

    private func canOpenSection(_ item: String) -> Bool { sections.contains(item) }

    private var sidebarSelection: Binding<String?> {
        Binding(
            get: { section },
            set: { selected in
                if let selected, sections.contains(selected) { studio.settingsSection = selected }
            }
        )
    }

    private func settingsSectionLabel(_ item: String) -> some View {
        Label {
            Text(item == "Gemini" ? "AI" : item)
                .lineLimit(item == ConnectedAssistants.section ? 2 : 1)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: sectionIcons[item] ?? "gearshape")
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
        }
        .labelStyle(.titleAndIcon)
    }

    var body: some View {
        NavigationSplitView {
            List(sections, id: \.self, selection: sidebarSelection) { item in
                settingsSectionLabel(item)
                    .padding(.vertical, 2)
                    .help(item == "Gemini" ? "AI" : item)
                    .tag(item)
            }
                .listStyle(.sidebar)
                .tint(Color(nsColor: .controlAccentColor))
                .navigationTitle("Settings")
                .navigationSplitViewColumnWidth(min: 210, ideal: 260, max: 300)
        } detail: {
        Form {
            settingsSectionLabel(section)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityHeading(.h1)
                .accessibilityIdentifier("settings-page-title")
            if studio.aiServiceIssue != nil && (section != "Gemini" || studio.settings.aiProvider != "vertex") {
                AIServiceIssueBanner(studio: studio)
            }
            if section == "About" { AboutSettingsView() }
            if section == "Help" { helpSection }
            if section == "Appearance" { appearanceSections }
            if section == "Projects" {
                if settingsProjects.isEmpty {
                    Section {
                        VStack(spacing: 10) {
                            Image(systemName: "rectangle.stack")
                                .font(.system(size: 36))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                            Text("No Open Projects")
                                .font(.headline)
                                .accessibilityIdentifier("settings-no-open-projects-title")
                            Text("Open a project to manage its project-specific settings.")
                                .foregroundStyle(.primary.opacity(0.78))
                                .accessibilityIdentifier("settings-no-open-projects-message")
                            Menu("Open Project…", systemImage: "folder") {
                                listedProjectOptions
                            }
                            .contextMenu { listedProjectOptions }
                            .disabled(studio.busy)
                            .accessibilityIdentifier("settings-open-listed-project")
                        }
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("settings-no-open-projects-card")
                    } header: { Text("Open projects").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
                } else {
                    Section {
                        Picker("Project settings for", selection: $selectedSettingsProjectID) {
                            ForEach(settingsProjects) { project in
                                Text(project.name).accessibilityLabel(project.accessibleProjectName).tag(project.id)
                            }
                        }
                        .accessibilityIdentifier("settings-project-choice")
                    } header: { Text("Project").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
                    if let project = settingsProjects.first(where: { $0.id == selectedSettingsProjectID }) ?? settingsProjects.first {
                        Section {
                            ProjectPlaybackPreferenceControls(
                                folder: project.folder,
                                projectID: project.id,
                                projectName: project.name
                            )
                            .id("\(project.id)-\(project.folder?.path ?? "")")
                        } header: { Text(project.name).accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
                        ProjectSourcesSettingsView(reference: project, appSettings: studio.settings, openProjects: openProjects).id(project.id)
                    }
                }
            }
            if section == ConnectedAssistants.section { AssistantSettings(developerMode: studio.settings.developerModeEnabled, promptsExpanded: $assistantPromptsExpanded) }
            if section == "Gemini" {
                Section("Assistant processing") {
                    AssistantSettings.action("assistant-settings", "Connected AI Assistant (MCP)", "link") {
                        studio.settingsSection = ConnectedAssistants.section
                    }
                }
                GeminiAPISettingsView(studio: studio)
            }
            if section == "Narration" {
                Section {
                    ProviderChoice(title: "Video source", id: "narration-source", value: $studio.voiceSettingsSource,
                                   options: [("local", "Local video"), ("youtube", "YouTube video")], icon: "film")
                    let speechEngine = Binding<String>(get: { studio.voiceSettings.ttsMode }, set: { engine in
                        guard studio.canSelectNarrationEngine(engine),
                              engine != studio.voiceSettings.ttsMode else { return }
                        studio.voiceSettings.ttsMode = engine
                        ConnectivityService.shared.warnVoiceSelection(studio.voiceSettings.narrationService)
                    })
                    Picker("Speech engine", selection: speechEngine) {
                        Label("Apple Voices", systemImage: "speaker.wave.2").tag("system")
                        Label("Piper Voices", systemImage: "waveform.circle").tag("piper")
                        Label("Gemini Voices", systemImage: "sparkle").tag("gemini")
                            .selectionDisabled(!studio.canSelectNarrationEngine("gemini"))
                        Label("OpenAI Voices", systemImage: "circle.circle").tag("openai")
                            .selectionDisabled(!studio.canSelectNarrationEngine("openai"))
                        Label("Sarvam Voices", systemImage: "waveform").tag("sarvam")
                            .selectionDisabled(!studio.canSelectNarrationEngine("sarvam"))
                        Label("ElevenLabs Voices", systemImage:"waveform").tag("elevenlabs")
                            .selectionDisabled(!studio.canSelectNarrationEngine("elevenlabs"))
                    }
                    .accessibilityIdentifier("narration-engine")
                    .contextMenu {
                        ForEach([("system", "Apple Voices", "speaker.wave.2"),
                                 ("piper", "Piper Voices", "waveform.circle"), ("gemini", "Gemini Voices", "sparkle"),
                                 ("openai", "OpenAI Voices", "circle.circle"), ("sarvam", "Sarvam Voices", "waveform"), ("elevenlabs", "ElevenLabs Voices", "waveform")], id: \.0) { option in
                            Toggle(option.1, systemImage: option.2, isOn: Binding(get: { studio.voiceSettings.ttsMode == option.0 },
                                set: { if $0 { speechEngine.wrappedValue = option.0 } }))
                            .disabled(!studio.canSelectNarrationEngine(option.0))
                        }
                    }
                    Picker("Narration during playback", selection: $studio.voiceSettings.narrationPlayback) {
                        Label("Play synthesized narration", systemImage: "play.circle").tag("generated")
                        Label("Preview segment text with the selected voice", systemImage: "text.bubble").tag("device")
                    }
                    .disabled(studio.voiceSettings.usesCloudNarration)
                    SettingsSoundRow(title: "Sound when narration is off", resource: "Boink3",
                        identifier: "narration-off-sound", menuIdentifier: "narration-off-sound-menu",
                        enabled: $studio.settings.soundWhenNarrationOff, preview: soundPreview)
                    SettingsSoundRow(title: "Sound when synthesized audio is unavailable", resource: "ascend",
                        identifier: "narration-missing-sound", menuIdentifier: "narration-missing-sound-menu",
                        enabled: $studio.settings.soundWhenNarrationMissing, preview: soundPreview)
                    SettingsSoundRow(title: "Play sound after export", resource: "descend",
                        identifier: "export-completion-sound", menuIdentifier: "export-completion-sound-menu",
                        enabled: $studio.settings.soundAfterExport, preview: soundPreview)
                    SettingsSoundRow(title: "Play sound after generation", resource: "descend",
                        identifier: "generation-completion-sound", menuIdentifier: "generation-completion-sound-menu",
                        enabled: $studio.settings.soundAfterGeneration, preview: soundPreview)
                    SettingsSoundRow(title: "Play sound after creating a smaller AI copy", resource: "descend",
                        identifier: "ai-copy-completion-sound", menuIdentifier: "ai-copy-completion-sound-menu",
                        enabled: $studio.settings.soundAfterAICopy, preview: soundPreview)
                    SettingsSoundRow(title: "Sound when timing validation fails", resource: "Buzzer1",
                        identifier: "timing-validation-sound", menuIdentifier: "timing-validation-sound-menu",
                        enabled: $studio.settings.soundWhenTimingInvalid, preview: soundPreview)
                } header: { Text("Narration").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
                if studio.voiceSettings.ttsMode == "openai" { OpenAIVoiceSettings(studio: studio) }
                if studio.voiceSettings.ttsMode == "sarvam" { SarvamVoiceSettingsView(studio: studio) }
                if studio.voiceSettings.ttsMode == "elevenlabs" { ElevenLabsVoiceSettingsView(studio:studio) }
                if studio.voiceSettings.ttsMode == "gemini" {
                    GeminiVoiceBrowser(studio: studio)
                }
                if studio.voiceSettings.usesCloudNarration { SummaryVoiceSettingsView(settings: $studio.voiceSettings) }
                if studio.voiceSettings.ttsMode == "piper" {
                    Section {
                        speechSlider("Speech rate", value: $studio.voiceSettings.systemSpeechRate, range: 0.5...2.0)
                        speechSlider("Pitch", value: $studio.voiceSettings.systemSpeechPitch, range: 0.5...2.0)
                        speechSlider("Speech volume", value: $studio.voiceSettings.systemSpeechVolume, range: 0...1.0)
                    } header: { Text("Voice controls").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
                    PiperVoiceSettingsView(settings: $studio.voiceSettings)
                }
                if studio.voiceSettings.ttsMode == "system" {
                    Section {
                        speechSlider("Speech rate", value: $studio.voiceSettings.systemSpeechRate, range: 0.5...2.0)
                        speechSlider("Pitch", value: $studio.voiceSettings.systemSpeechPitch, range: 0.5...2.0)
                        speechSlider("Speech volume", value: $studio.voiceSettings.systemSpeechVolume, range: 0...1.0)
                    } header: { Text("Voice controls").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
                    SystemVoiceBrowser(settings: $studio.voiceSettings)
                }

            }
            if section == "Developer prompts" { Section {
                ForEach(orderedPromptStages, id: \.self) { stage in
                    DisclosureGroup(
                        promptTitle(stage),
                        isExpanded: promptExpanded(stage)
                    ) {
                        developerPromptField(stage, "system_instruction", "System instruction", height: 90)
                        developerPromptField(stage, "user_prompt", "User prompt", height: 130)
                    }
                    .animation(interfaceAnimation, value: expandedPromptStages.contains(stage))
                }
            } header: { Text("Developer prompts").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
            }
            if section == "Storage" { Section {
                LabeledContent("Default folder for new projects") {
                    HStack {
                        TextField("Project folder", text: $studio.settings.libraryPath)
                            .accessibilityLabel("Default folder for new projects")
                        Button("Browse…", systemImage: "folder") {
                            studio.chooseProjectLibrary()
                        }
                        .disabled(studio.busy)
                    }
                }
                HStack(spacing: 10) {
                    Button("Finder Extension Settings", systemImage: "puzzlepiece.extension") {
                        FIFinderSyncController.showExtensionManagementInterface()
                    }
                    .accessibilityHint("Opens macOS Finder extension settings so Describe with Vidi Studio can be enabled in the Finder context menu")
                    Label(
                        finderExtensionEnabled ? "Enabled" : "Not enabled",
                        systemImage: finderExtensionEnabled ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(finderExtensionEnabled ? .green : .orange)
                }
                if studio.settings.developerModeEnabled {
                    LabeledContent("FFmpeg") {
                        HStack {
                            TextField("FFmpeg path", text: $studio.settings.ffmpegPath)
                                .accessibilityLabel("FFmpeg executable path")
                            Button("Choose…", systemImage: "folder") { studio.chooseFFmpeg() }
                                .disabled(studio.busy)
                        }
                    }
                    LabeledContent("FFprobe") {
                        HStack {
                            TextField("FFprobe path", text: $studio.settings.ffprobePath)
                                .accessibilityLabel("FFprobe executable path")
                            Button("Choose…", systemImage: "folder") { studio.chooseFFprobe() }
                                .disabled(studio.busy)
                        }
                    }
                    HStack(spacing: 10) {
                        AssistantSettings.action("storage-check", "Check VidiStudio", "checkmark.shield", enabled: !studio.busy) {
                            if studio.settings.developerModeEnabled { studio.checkEngine() }
                        }
                        switch studio.engineCheckStatus {
                        case .unchecked:
                            EmptyView()
                        case .checking:
                            ProgressView().controlSize(.small)
                            Text("Checking…").foregroundStyle(.secondary)
                        case .ready:
                            Label("VidiStudio is ready", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        case .failed:
                            Label("VidiStudio needs attention", systemImage: "xmark.circle.fill")
                                .foregroundStyle(.red)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    if case .failed(let message) = studio.engineCheckStatus {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            } header: { Text("Local storage and tools").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
            }
            if section == "Gemini" {
            }
        }
        .lineLimit(nil)
        .formStyle(.grouped)
        .accessibilityGroup((section == "Gemini" ? "AI" : section) + " settings")
        .navigationTitle(section == "Gemini" ? "AI" : section)
        }
        .safeAreaInset(edge: .top, spacing: 0) { ActiveExportProgressView() }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: section) { _, _ in soundPreview.stop() }
        .onDisappear { soundPreview.stop() }
        .safeAreaInset(edge: .top, spacing: 0) {
            ConnectivityBanner()
        }
        .frame(minWidth: 800, idealWidth: 980, minHeight: 520, idealHeight: 740)
        .background(SettingsWindowChrome().frame(width: 0, height: 0))
        .smoothPresentation()
        .onChange(of: studio.settings.ffmpegPath) { _, _ in studio.engineCheckStatus = .unchecked }
        .onChange(of: studio.settings.ffprobePath) { _, _ in studio.engineCheckStatus = .unchecked }
        .onChange(of: studio.settings.developerModeEnabled) { _, enabled in
            if !enabled, studio.settingsSection == "Developer prompts" {
                studio.settingsSection = "Appearance"
            }
        }
        .onChange(of: settingsProjects) { _, values in
            if !values.contains(where: { $0.id == selectedSettingsProjectID }) { selectedSettingsProjectID = values.first?.id ?? "" }
        }
        .onChange(of: studio.settingsSection) { _, updated in
            if !canOpenSection(updated) { studio.settingsSection = "Appearance" }
        }
        .onChange(of: ConnectivityService.shared.state(studio.voiceSettings.narrationService ?? .gemini)) { _, state in
            ConnectivityService.shared.noteVoiceConnection(studio.voiceSettings.narrationService, state: state)
        }
        .onChange(of: studio.voiceSettings.ttsMode) { _, mode in
            guard mode == "piper" else { return }
            let manager = PiperVoiceManager.shared
            manager.refresh()
            if studio.voiceSettings.piperVoice.isEmpty,
               !manager.downloadedVoices.isEmpty,
               let first = manager.downloadedVoices.first {
                studio.voiceSettings.piperVoice = first.id
            }
        }
        .onAppear {
            finderExtensionEnabled = FIFinderSyncController.isExtensionEnabled
            requestedProject = SettingsSectionRequest.consumeProject()
            if let requestedProject {
                requestedProjectWasOpen = openProjects.projects.contains { $0.id == requestedProject.id }
                selectedSettingsProjectID = requestedProject.id
            } else if !settingsProjects.contains(where: { $0.id == selectedSettingsProjectID }) {
                selectedSettingsProjectID = settingsProjects.first?.id ?? ""
            }
            if let section = SettingsSectionRequest.consume(), canOpenSection(section) {
                studio.settingsSection = section
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vidiStudioOpenSettingsSection)) { _ in
            requestedProject = SettingsSectionRequest.consumeProject()
            if let requestedProject {
                requestedProjectWasOpen = openProjects.projects.contains { $0.id == requestedProject.id }
                selectedSettingsProjectID = requestedProject.id
            } else if !settingsProjects.contains(where: { $0.id == selectedSettingsProjectID }) {
                selectedSettingsProjectID = settingsProjects.first?.id ?? ""
            }
            if let section = SettingsSectionRequest.consume(), canOpenSection(section) {
                studio.settingsSection = section
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            finderExtensionEnabled = FIFinderSyncController.isExtensionEnabled
        }
        .preferredColorScheme(studio.settings.theme == "dark" ? .dark : studio.settings.theme == "light" ? .light : nil)
    }

    @ViewBuilder
    private var listedProjectOptions: some View {
        let projects = ProjectListSort.name.sorted(studio.listedProjects, lastOpened: [:])
        if projects.isEmpty {
            Button("Show All Projects", systemImage: "rectangle.stack") {
                guard settingsProjects.isEmpty, !studio.busy else { return }
                openWindow(id: "studio")
            }
        } else {
            ForEach(projects) { project in
                Button(project.name, systemImage: project.sourceIconName) {
                    guard settingsProjects.isEmpty,
                          let opened = studio.prepareProjectForEditor(project, fromGallery: true) else { return }
                    openWindow(id: "project-editor", value: ProjectEditorWindowValue.preferredWindow(
                        opened.id, isPrivate: opened.requiresLocalYouTubePlayback))
                }
                .accessibilityLabel(project.accessibleProjectName)
            }
        }
    }

    @ViewBuilder
    private var appearanceSections: some View {
        Section {
            Picker("Appearance", selection: $studio.settings.theme) {
                Label("System", systemImage: "desktopcomputer").tag("system")
                Label("Light", systemImage: "sun.max").tag("light")
                Label("Dark", systemImage: "moon").tag("dark")
            }
            Picker("Transcript overlay", selection: $studio.settings.captionDisplayMode) {
                Text("Off").tag("off")
                Text("Transcript").tag("transcript")
                Text("AD Transcript").tag("ad-transcript")
            }
            .accessibilityHint("Choose whether video previews show no app transcript, spoken dialogue, or dialogue and audio descriptions")
        } header: {
            Text("Appearance and playback").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2)
        } footer: {
        }
        Section {
            LabeledContent("Text size") {
                HStack {
                    Slider(value: $studio.settings.captionFontSize, in: 14...48, step: 1)
                        .frame(minWidth: 100, idealWidth: 220, maxWidth: 280)
                        .accessibilityLabel("Caption text size")
                        .accessibilityValue("\(Int(studio.settings.captionFontSize)) points")
                    Text("\(Int(studio.settings.captionFontSize)) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                }
            }
        } header: { Text("Caption appearance").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
        Section {
            ColorPicker("Dialogue text color", selection: captionColorBinding(\.captionTextColor))
                .accessibilityHint("Changes dialogue caption text in the video preview and future open-caption exports")
            ColorPicker("Dialogue background color", selection: captionColorBinding(\.captionBackgroundColor))
                .accessibilityHint("Changes dialogue caption backgrounds in the video preview and future open-caption exports")
        } header: { Text("Dialogue captions").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
        Section {
            ColorPicker("Audio description text color", selection: captionColorBinding(\.adCaptionTextColor))
                .accessibilityHint("Changes audio description caption text in the video preview and future AD Transcript open-caption exports")
            ColorPicker("Audio description background color", selection: captionColorBinding(\.adCaptionBackgroundColor))
                .accessibilityHint("Changes audio description caption backgrounds in the video preview and future AD Transcript open-caption exports")
        } header: { Text("Audio description captions").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
        Section {
            LabeledContent("Background opacity") {
                HStack {
                    Slider(value: $studio.settings.captionBackgroundOpacity, in: 0...1, step: 0.05)
                        .frame(minWidth: 100, idealWidth: 220, maxWidth: 280)
                        .accessibilityLabel("Caption background opacity")
                        .accessibilityValue(studio.settings.captionBackgroundOpacity.formatted(.percent.precision(.fractionLength(0))))
                    Text(studio.settings.captionBackgroundOpacity, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                }
            }
            Picker("Position", selection: $studio.settings.captionPosition) {
                Text("Top").tag("top")
                Text("Bottom").tag("bottom")
            }
            .pickerStyle(.segmented)
            CaptionAppearancePreview(settings: studio.settings)
            Button("Restore Caption Defaults", systemImage: "arrow.counterclockwise") {
                studio.settings.restoreCaptionAppearanceDefaults()
            }
            .accessibilityHint("Restores caption size, colors, opacity, and position")
        } header: { Text("Caption placement and preview").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
        summaryHighlightSection
        Section {
            Toggle("Highlight search matches", isOn: $studio.settings.searchHighlightEnabled)
                .accessibilityIdentifier("search-highlight")
                .contextMenu {
                    Toggle("Highlight search matches", isOn: $studio.settings.searchHighlightEnabled)
                        .accessibilityIdentifier("search-highlight-menu")
                }
            LabeledContent("Search highlight color") {
                SearchHighlightColorWell(color: summaryColorBinding(\.searchHighlightColor), activationRequest: searchHighlightColorRequest)
                    .frame(width: 44, height: 24)
                    .contextMenu {
                        Button("Search Highlight Color…") { searchHighlightColorRequest += 1 }
                            .accessibilityIdentifier("search-highlight-color-menu")
                    }
            }
            Text(ProjectSearchHighlight.text("A person enters the room. The person opens the door.",
                                             query: ProjectSearchQuery("person"),
                                             enabled: studio.settings.searchHighlightEnabled,
                                             color: studio.settings.searchHighlightColor))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Search highlight preview")
                .accessibilityValue("A person enters the room. The person opens the door.")
                .accessibilityIdentifier("search-highlight-preview")
            Button("Restore Highlight Defaults", systemImage: "arrow.counterclockwise") {
                studio.settings.restoreHighlightDefaults()
            }
            .accessibilityIdentifier("restore-highlight-defaults")
            .accessibilityHint("Restores summary and search highlight switches and colors")
            .contextMenu {
                Button("Restore Highlight Defaults") { studio.settings.restoreHighlightDefaults() }
                    .accessibilityIdentifier("restore-highlight-defaults-menu")
            }
        } header: { Text("Search highlighting").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
        Section {
            Toggle("Developer mode", isOn: developerMode)
                .accessibilityIdentifier("settings-developer-mode")
                .accessibilityHint((studio.settings.hasPersonalGeminiKey || studio.openAIReady)
                    ? "Shows project configuration controls, Developer prompts, and advanced tool paths"
                    : "Requires an AI provider key")
                .contextMenu {
                    Toggle(isOn: developerMode) { Label("Developer mode", systemImage: "hammer") }
                        .disabled(!(studio.settings.hasPersonalGeminiKey || studio.openAIReady))
                }
                .disabled(!(studio.settings.hasPersonalGeminiKey || studio.openAIReady))
        } header: {
            Text("Advanced").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2)
        } footer: {
        }
    }

    private var developerMode: Binding<Bool> {
        Binding(
            get: { studio.settings.developerModeEnabled },
            set: { studio.settings.developerMode = $0 && (studio.settings.hasPersonalGeminiKey || studio.openAIReady) }
        )
    }

    @ViewBuilder
    private var summaryHighlightSection: some View {
        Section {
            Toggle("Highlight the spoken sentence", isOn: $studio.settings.summarySentenceHighlightEnabled)
                .accessibilityIdentifier("summary-sentence-highlight")
                .contextMenu {
                    Toggle("Highlight the spoken sentence", isOn: $studio.settings.summarySentenceHighlightEnabled)
                        .accessibilityIdentifier("summary-sentence-highlight-menu")
                }
            ColorPicker("Sentence highlight", selection: summaryColorBinding(\.summarySentenceHighlight))
                .accessibilityLabel("Sentence highlight background color")
                .accessibilityHint("Background color used for the summary text being read")
            Toggle("Highlight the spoken word", isOn: $studio.settings.summaryWordHighlightEnabled)
                .accessibilityIdentifier("summary-word-highlight")
                .contextMenu {
                    Toggle("Highlight the spoken word", isOn: $studio.settings.summaryWordHighlightEnabled)
                        .accessibilityIdentifier("summary-word-highlight-menu")
                }
            ColorPicker("Spoken word highlight", selection: summaryColorBinding(\.summaryWordHighlight))
                .accessibilityLabel("Spoken word highlight background color")
                .accessibilityHint("Background color used for the word currently spoken in the summary")
        } header: { Text("Summary readback").accessibilityAddTraits(.isHeader).accessibilityHeading(.h2) }
    }

    private func summaryColorBinding(_ keyPath: WritableKeyPath<StudioSettings, String>) -> Binding<Color> {
        Binding(
            get: { SummaryHighlightColor.color(from: studio.settings[keyPath: keyPath]) },
            set: { studio.settings[keyPath: keyPath] = SummaryHighlightColor.hex(from: $0) }
        )
    }

    private func captionColorBinding(_ keyPath: WritableKeyPath<StudioSettings, String>) -> Binding<Color> {
        Binding(
            get: { SummaryHighlightColor.color(from: studio.settings[keyPath: keyPath]) },
            set: { studio.settings[keyPath: keyPath] = SummaryHighlightColor.hex(from: $0) }
        )
    }

}

// Use the same slider and percentage layout for local and OpenAI voice controls.
func speechSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                  step: Double = 0.05, id: String? = nil) -> some View {
    LabeledContent(title) {
        HStack {
            Slider(value: value, in: range, step: step)
                .frame(minWidth: 100, idealWidth: 220, maxWidth: 280)
                .accessibilityLabel(title)
                .accessibilityValue(value.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
                .accessibilityIdentifier(id ?? title)
            Text(value.wrappedValue, format: .percent.precision(.fractionLength(0)))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 48, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }
}

struct NarrationDefaultsButton: View {
    let id: String
    let action: () -> Void

    var body: some View {
        Button("Restore Defaults", systemImage: "arrow.counterclockwise", action: action)
            .accessibilityIdentifier(id)
            .contextMenu {
                Button("Restore Defaults", systemImage: "arrow.counterclockwise", action: action)
                    .accessibilityIdentifier(id + "-menu")
            }
    }
}

private struct CaptionAppearancePreview: View {
    let settings: StudioSettings

    var body: some View {
        ZStack(alignment: settings.captionPosition == "top" ? .top : .bottom) {
            Rectangle()
                .fill(.black)
                .overlay {
                    LinearGradient(colors: [.blue.opacity(0.55), .purple.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            VStack(spacing: 6) {
                previewCaption(
                    "Dialogue caption preview",
                    textColor: settings.captionTextColor,
                    backgroundColor: settings.captionBackgroundColor
                )
                previewCaption(
                    "Audio description: A person enters the room.",
                    textColor: settings.adCaptionTextColor,
                    backgroundColor: settings.adCaptionBackgroundColor
                )
            }
                .padding(14)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Dialogue and audio description caption appearance preview")
        .accessibilityValue("Separate dialogue and audio description colors, \(Int(settings.captionFontSize)) point text, positioned at the \(settings.captionPosition)")
    }

    private func previewCaption(_ text: String, textColor: String, backgroundColor: String) -> some View {
        Text(text)
            .font(.system(size: settings.captionFontSize, weight: .semibold))
            .foregroundStyle(SummaryHighlightColor.color(from: textColor))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                SummaryHighlightColor.color(from: backgroundColor)
                    .opacity(settings.captionBackgroundOpacity),
                in: RoundedRectangle(cornerRadius: 6)
            )
    }
}
