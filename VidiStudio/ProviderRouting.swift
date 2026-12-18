import Foundation

/// A source-specific performance choice. Credentials and verification are global.
struct NarrationPreferences: Codable, Equatable {
    var ttsMode: String
    var geminiVoice: String
    var geminiVoiceName: String?
    var openAISpeechModel: String
    var openAIVoice: String
    var openAISpeechRate: Int?
    var openAISpeechPitch: Int?
    var openAISpeechVolume: Int?
    var piperVoice: String
    var systemVoice: String
    var systemSpeechRate: Double
    var systemSpeechPitch: Double
    var systemSpeechVolume: Double
    var sarvamSpeech: SarvamSpeechSettings
    var elevenlabsSpeech: ElevenLabsSpeechSettings?
    var narrationPlayback: String
    var summarySpeech: LocalSummarySpeech?

    init(_ s: StudioSettings) {
        ttsMode = s.ttsMode
        geminiVoice = s.geminiVoice
        geminiVoiceName = s.geminiVoiceName
        openAISpeechModel = s.openAISpeechModel
        openAIVoice = s.openAIVoice
        openAISpeechRate = s.openAISpeechRate
        openAISpeechPitch = s.openAISpeechPitch
        openAISpeechVolume = s.openAISpeechVolume
        piperVoice = s.piperVoice
        systemVoice = s.systemVoice
        systemSpeechRate = s.systemSpeechRate
        systemSpeechPitch = s.systemSpeechPitch
        systemSpeechVolume = s.systemSpeechVolume
        sarvamSpeech = s.sarvamSpeech
        elevenlabsSpeech = s.elevenlabsSpeech
        narrationPlayback = s.narrationPlayback
        summarySpeech = s.summarySpeech
    }

    func apply(to s: inout StudioSettings) {
        s.systemVoice = systemVoice
        s.piperVoice = piperVoice
        s.systemSpeechRate = systemSpeechRate
        s.systemSpeechPitch = systemSpeechPitch
        s.systemSpeechVolume = systemSpeechVolume
        s.geminiVoice = geminiVoice
        s.geminiVoiceName = geminiVoiceName
        s.openAISpeechModel = openAISpeechModel
        s.openAIVoice = openAIVoice
        s.openAISpeechRate = openAISpeechRate
        s.openAISpeechPitch = openAISpeechPitch
        s.openAISpeechVolume = openAISpeechVolume
        s.sarvamSpeech = sarvamSpeech
        s.elevenlabsSpeech = elevenlabsSpeech
        s.summarySpeech = summarySpeech
        s.ttsMode = ttsMode
        s.narrationPlayback = narrationPlayback
    }
}

extension StudioSettings {
    func narration(forYouTube youtube: Bool) -> Self {
        guard youtube, let preferences = youtubeNarration else { return self }
        var view = self
        preferences.apply(to: &view)
        view.models["tts_audio"] = models["youtube_tts_audio"] ?? models["tts_audio"]
        return view
    }

    func provider(_ task: String, project: StudioProject?) -> String {
        guard let project, ["upload", "local", "file"].contains(project.sourceType ?? "upload"),
              project.cloudVideo == nil, (project.youtubeURL ?? "").isEmpty,
              (project.youtubeVideoID ?? "").isEmpty else { return "gemini-developer" }
        if OnlineRequirements.tasks("analyze").contains(task),
           let selected = project.videoAnalysisProvider, ["openai", "gemini-developer"].contains(selected) {
            return selected
        }
        return localProvider(task)
    }

    func analysisLabel(_ task: String, project: StudioProject) -> String {
        let title = providerTitle(task, project: project)
        guard !project.isYouTubeURLProject, project.cloudVideo == nil,
              !["openai", "gemini-developer"].contains(project.videoAnalysisProvider ?? "") else { return title }
        if localProvider(task) != localAIProvider { return title + " (task override)" }
        return ProviderDisplay.inherited(localAIProvider)
    }

    func providerTitle(_ task: String, project: StudioProject) -> String {
        provider(task, project: project) == "openai" ? "OpenAI" : "Gemini"
    }

    func showsGeminiVideoTools(_ project: StudioProject) -> Bool {
        !project.isYouTubeURLProject && project.cloudVideo == nil && aiProvider != "vertex" && usesGeminiVideo(project)
    }

    func generationLanguages(project: StudioProject? = nil) -> [OutputLanguage] {
        let requiresOpenAI = OnlineRequirements.tasks("analyze").contains { task in
            if let project { return provider(task, project: project) == "openai" }
            return localProvider(task) == "openai"
        }
        return OutputLanguage.generationOptions(requiresOpenAI: requiresOpenAI)
    }

    func usesGeminiVideo(_ project: StudioProject) -> Bool {
        ["transcript", "summary", "audio_descriptions"].contains { provider($0, project: project) == "gemini-developer" }
    }
}

extension StudioModel {
    /// The Settings source selector never changes an open project's source.
    var voiceSettings: StudioSettings {
        get { settings.narration(forYouTube: voiceSettingsSource == "youtube") }
        set {
            var update = newValue
            if voiceSettingsSource == "youtube" {
                update.youtubeNarration = NarrationPreferences(newValue)
                NarrationPreferences(settings).apply(to: &update)
                update.models = settings.models
            }
            settings = update
        }
    }
    var projectSpeech: StudioSettings { settings.narration(forYouTube: selected?.isYouTubeURLProject == true) }

    func openAIAvailable(_ task: String) -> Bool {
        guard openAIReady, ConnectivityService.shared.available(.openai) else { return false }
        return (task == "transcript" ? ["transcript", "local_video"] : [task]).allSatisfy { step in
            settings.openAIChoices(step).contains(settings.openAIModels[step] ?? "")
        }
    }

    func readyForAI(_ command: String, project: StudioProject?, extra: [String] = []) -> Bool {
        if project?.requiresLocalYouTubePlayback == true && OnlineRequirements.privateYouTubeAnalysisCommands.contains(command) { return false }
        let tasks = OnlineRequirements.tasks(command, extra: extra)
        if project?.isYouTubeURLProject == true && !tasks.isEmpty { return verifiedGeminiKey && geminiReady }
        for task in tasks {
            if settings.provider(task, project: project) == "openai" {
                guard openAIAvailable(task) else { return false }
            } else if !geminiReady { return false }
        }
        return !tasks.isEmpty || geminiReady
    }
}
