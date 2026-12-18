import Foundation

enum AIConnection: CaseIterable {
    case developer, googleSignIn, express

    init(provider: String, authentication: String) {
        self = provider != "vertex" ? .developer : authentication == "express" ? .express : .googleSignIn
    }

    var title: String {
        switch self {
        case .developer: "Gemini Developer API"
        case .googleSignIn: "Vertex AI with Google sign-in"
        case .express: "Vertex AI Express API key"
        }
    }

    func usable(active: AIConnection, restrictedVertexProject: Bool, activeServiceFailed: Bool) -> Bool {
        if restrictedVertexProject && (self == .googleSignIn || self != active) { return false }
        return !activeServiceFailed || self != active
    }

    func supports(existingBucketVideo: Bool, narration: Bool) -> Bool {
        if existingBucketVideo { return self == .googleSignIn }
        return !narration || self != .express
    }
}

/// Pure requirements shared by controls and the final command guard. Do not
/// classify commands by an “AI” name: local speech and media preparation work offline.
enum OnlineRequirements {
    static func acceptsHost(_ host: String, service: OnlineService) -> Bool {
        let expected = service == .youtube ? "youtube.com" : service.origin.host!
        return host.lowercased() == expected || host.lowercased().hasSuffix("." + expected)
    }
    static let geminiCommands: Set<String> = ["translate-results", "transcribe", "generate-summary", "generate-ad-cues", "analyze", "regenerate-all", "reanalyze-segment", "reanalyze-transcript-segment", "rewrite-cue", "capture-frame", "check-api-key", "list-models", "list-voices", "validate-config", "align-imported-text", "prepare-analysis-video", "check-video-availability"]
    static let videoAICommands: Set<String> = ["analyze", "regenerate-all", "analyze-video", "transcribe", "generate-summary",
        "generate-ad-cues", "reanalyze-segment", "reanalyze-transcript-segment"]
    static let privateYouTubeAnalysisCommands = videoAICommands.union(["capture-frame", "prepare-analysis-video", "check-video-availability"])
    static func narrationService(_ engine: String) -> OnlineService? {
        switch engine {
        case "gemini": .gemini
        case "openai": .openai
        case "sarvam": .sarvam
        case "elevenlabs": .elevenlabs
        default: nil
        }
    }
    static func narrationAvailable(_ engine: String, canReach: (OnlineService) -> Bool) -> Bool {
        narrationService(engine).map(canReach) ?? true
    }
    static let narrationCommands: Set<String> = ["synthesize-tts", "synthesize-speech", "preview-tts", "synthesize-changed"]
    static func requiresAIConnection(_ command: String, usesGeminiNarration: Bool) -> Bool {
        if narrationCommands.contains(command) { return usesGeminiNarration }
        return geminiCommands.contains(command) && !["check-api-key", "list-models", "list-voices", "validate-config"].contains(command)
    }
    static func tasks(_ command: String, extra: [String] = []) -> [String] {
        switch command {
        case "transcribe", "reanalyze-transcript-segment": return ["transcript"]
        case "generate-summary": return ["summary"]
        case "generate-ad-cues", "reanalyze-segment": return ["audio_descriptions"]
        case "rewrite-cue", "translate-results", "align-imported-text": return ["text_rewrite"]
        case "capture-frame": return ["screen_text"]
        case "analyze", "regenerate-all", "analyze-video":
            if command != "regenerate-all", let index = extra.firstIndex(of: "--start-stage"), extra.indices.contains(index + 1) {
                if extra[index + 1] == "generate-summary" { return ["summary", "audio_descriptions"] }
                if extra[index + 1] == "generate-ad-cues" { return ["audio_descriptions"] }
            }
            return ["transcript", "summary", "audio_descriptions"]
        default: return []
        }
    }
    static func services(_ command: String, project: StudioProject?, settings: StudioSettings, extra: [String] = []) -> [OnlineService] {
        if command == "check-openai-key" { return [.openai] }
        if command == "elevenlabs-settings" { return [.elevenlabs] }
        if command == "check-sarvam-key" { return [.sarvam] }
        let operations = tasks(command, extra: extra)
        if !operations.isEmpty {
            return operations.reduce(into: [OnlineService]()) { result, task in
                let service: OnlineService = settings.provider(task, project: project) == "openai" ? .openai : .gemini
                if !result.contains(service) { result.append(service) }
            }
        }
        if geminiCommands.contains(command) { return [.gemini] }
        if narrationCommands.contains(command) { return settings.narration(forYouTube: project?.isYouTubeURLProject == true).narrationService.map { [$0] } ?? [] }
        if ["import-youtube", "youtube-playback"].contains(command) { return [.youtube] }
        if command == "download-voice" { return [.voices] }
        guard let project, project.isYouTubeURLProject else { return [] }
        if command == "prepare-video" { return [.youtube] }
        return []
    }
}


/// Rechecks must not reopen a dismissed warning before the connection recovers.
struct VoiceSelectionWarning {
    private var warnedService: OnlineService?
    mutating func noteConnection(_ service: OnlineService?, state: ConnectionState) {
        if service == warnedService, state == .available { warnedService = nil }
    }
    mutating func shouldWarn(_ service: OnlineService?, state: ConnectionState) -> Bool {
        guard let service else { warnedService = nil; return false }
        if state == .available { warnedService = nil; return false }
        guard state == .offline || state == .unreachable else { return false }
        guard warnedService != service else { return false }
        warnedService = service
        return true
    }
}
