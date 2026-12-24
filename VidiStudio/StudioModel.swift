import Observation
import Foundation
import AVFoundation
import SwiftUI
import AppKit
import MediaAccessibility
import Accessibility
import UniformTypeIdentifiers

struct Segment: Codable, Identifiable, Hashable {
    var id: String
    var start: Double
    var end: Double
    var text: String
    var speaker: String?
    var audio: String?
    var audioText: String?
    var audioDuration: Double?
    var audioSettings: String?
    var audioEngine: String?
    var audioVoice: String?
    var audioStart: Double?
    var audioEnd: Double?
    var audioError: String?
    var origin: String?
    var originSource: String?
    /// True when a person chose this provenance in Add/Edit Segment. The choice
    /// persists across saves instead of being regenerated from the current text.
    var originOverride: Bool?
    var aiOriginalText: String?
    /// Imported narration carries its own source file name so voice reports
    /// never mislabel it as a generated voice.
    var audioOrigin: String?
    var transcriptionAudioSource: AudioSourceProvenance?
    var audioSourceName: String?
    var processing: ProcessingRefs?

    var provenance: DescriptionOrigin { DescriptionOrigin(rawValue: origin ?? "") ?? .unknown }

    var narrationUpdateReasons: [String] {
        var reasons: [String] = []
        if let error = audioError, !error.isEmpty { reasons.append(error) }
        if audioText != text { reasons.append("Description text changed since the narration was generated.") }
        if audioStart.map({ abs($0 - start) > 0.001 }) == true
            || audioEnd.map({ abs($0 - end) > 0.001 }) == true {
            reasons.append("Segment timing changed since the narration was generated.")
        }
        let tolerance = audioOrigin == "imported" ? 0.05 : 0.001
        if let duration = audioDuration, duration > end - start + tolerance {
            reasons.append(String(format: "Narration is %.2fs but the segment timing only allows %.2fs.", duration, end - start))
        }
        return reasons
    }
}

enum DescriptionOrigin: String, CaseIterable {
    case ai, aiModified = "ai_modified", imported, importedModified = "imported_modified", manual, unknown

    var title: String {
        switch self {
        case .ai: return "AI-generated"
        case .aiModified: return "AI-generated · modified"
        case .imported: return "Imported"
        case .importedModified: return "Imported · modified"
        case .manual: return "Manually added"
        case .unknown: return "Origin unknown"
        }
    }
    var iconName: String {
        switch self {
        case .ai: return "sparkles"
        case .aiModified: return "pencil"
        case .imported: return "square.and.arrow.down"
        case .importedModified: return "square.and.arrow.down.on.square"
        case .manual: return "person"
        case .unknown: return "questionmark.circle"
        }
    }
    var color: Color {
        switch self {
        case .ai: return .purple
        case .aiModified: return .orange
        case .imported: return .teal
        case .importedModified: return .orange
        case .manual: return .blue
        case .unknown: return .secondary
        }
    }
    var isModified: Bool { self == .aiModified || self == .importedModified }
    var base: DescriptionOrigin {
        switch self {
        case .aiModified: return .ai
        case .importedModified: return .imported
        default: return self
        }
    }
    /// Choices exposed by the Add/Edit Segment provenance picker.
    static var editableCases: [DescriptionOrigin] { [.ai, .aiModified, .imported, .importedModified, .manual, .unknown] }
}

struct DescriptionOriginLabel: View {
    let origin: DescriptionOrigin
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: origin.iconName).accessibilityHidden(true)
            Text(origin.title).font(.caption.weight(.semibold))
        }
        .foregroundStyle(origin.color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Origin: \(origin.title)")
    }
}

enum SynchronizedAudioStatus: Equatable {
    case generated, needsRegeneration, notGenerated

    static func resolve(cue: Segment, project: StudioProject) -> Self {
        guard let path = cue.audio,
              let url = project.url(path),
              FileManager.default.fileExists(atPath: url.path) else {
            return .notGenerated
        }
        // Voice settings alone do not invalidate existing audio. Text/timing
        // changes and saved generation issues do require attention.
        return cue.narrationUpdateReasons.isEmpty
            ? .generated
            : .needsRegeneration
    }

    var title: String {
        switch self {
        case .generated: return "Synchronized audio generated"
        case .needsRegeneration: return "Synchronized audio needs regeneration"
        case .notGenerated: return "Synchronized audio not generated"
        }
    }

    var iconName: String {
        switch self {
        case .generated: return "checkmark.circle"
        case .needsRegeneration: return "arrow.clockwise"
        case .notGenerated: return "waveform"
        }
    }

    var color: Color {
        switch self {
        case .generated: return .green
        case .needsRegeneration: return .orange
        case .notGenerated: return .secondary
        }
    }
}

struct SynchronizedAudioStatusLabel: View {
    let status: SynchronizedAudioStatus
    var detail: String? = nil
    var adNumber: Int? = nil
    var isNarrating: Bool = false
    var isQueued: Bool = false

    private var prefix: String {
        guard let adNumber else { return "" }
        return "AD \(adNumber) · "
    }

    private var displayTitle: String {
        if isNarrating {
            return "\(prefix)Generating narration audio…" + (detail.map { " · \($0)" } ?? "")
        }
        if isQueued {
            return "\(prefix)Queued for narration generation…"
        }
        return "\(prefix)\(status.title)" + (detail.map { " · \($0)" } ?? "")
    }

    private var statusColor: Color {
        if isNarrating { return .accentColor }
        if isQueued { return .orange }
        return status.color
    }

    private var statusIcon: String {
        if isNarrating { return "waveform.circle.fill" }
        if isQueued { return "clock.arrow.circlepath" }
        return status.iconName
    }

    var body: some View {
        HStack(spacing: 6) {
            if isNarrating {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            }
            Image(systemName: statusIcon)
                .accessibilityHidden(true)
            Text(displayTitle)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(statusColor)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(displayTitle)
    }
}

extension Segment {
    var resolvedAudioEngine: String? {
        if let engine = audioEngine?.trimmingCharacters(in: .whitespacesAndNewlines), !engine.isEmpty {
            return engine
        }
        guard let settings = audioSettings?.trimmingCharacters(in: .whitespacesAndNewlines), !settings.isEmpty else {
            return nil
        }
        let first = settings.split(separator: "|", omittingEmptySubsequences: false).first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return first.isEmpty ? nil : first
    }

    var resolvedAudioVoice: String? {
        if let voice = audioVoice?.trimmingCharacters(in: .whitespacesAndNewlines), !voice.isEmpty {
            return voice
        }
        guard let settings = audioSettings?.trimmingCharacters(in: .whitespacesAndNewlines), !settings.isEmpty else {
            return nil
        }
        let parts = settings.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1 else { return nil }
        let raw = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return nil }
        return raw.lowercased().hasPrefix("default:") ? "System default" : raw
    }

    func savedNarrationLabel(voice: String?, engine: String?) -> String {
        if audioOrigin == "imported" || engine == "imported" {
            return "Imported audio" + (audioSourceName.map { " · \($0)" } ?? "")
        }
        return NarrationVoiceFormatting.combinedLabel(voice: resolvedAudioVoice ?? voice ?? "Unknown voice",
                                                     engine: resolvedAudioEngine ?? engine)
    }
}
struct GeminiModelOption: Identifiable, Hashable {
    let name: String
    let displayName: String
    let supportedActions: [String]
    let capability: String?
    var id: String { name }

    init?(dictionary: [String: Any]) {
        guard let name = dictionary["name"] as? String, !name.isEmpty else { return nil }
        self.name = name
        displayName = dictionary["displayName"] as? String ?? name
        capability = dictionary["capability"] as? String
        supportedActions = dictionary["supportedActions"] as? [String] ?? []
    }

    init(name: String) {
        self.name = name
        displayName = name
        capability = nil
        supportedActions = []
    }
}
enum EngineCheckStatus: Equatable {
    case unchecked
    case checking
    case ready
    case failed(String)
}

struct ExportMediaInformation: Codable, Hashable {
    var duration: Double?
    var frameRate: Double?
    var width: Int
    var height: Int
    var videoCodec: String
    var videoProfile: String?
    var videoBitRate: Int64?
    var color: String
    var audio: String
    var container: String
    var fileSize: Int64
    var videoProcessing: String

    var durationDescription: String {
        guard let duration, duration.isFinite, duration > 0 else { return "Not available" }
        return NarrationTimeFormat.projectDuration(duration)
    }

    var frameRateDescription: String {
        guard let frameRate, frameRate.isFinite, frameRate > 0 else { return "Not available" }
        if abs(frameRate.rounded() - frameRate) < 0.005 { return "\(Int(frameRate.rounded())) fps" }
        return String(format: "%.2f fps", frameRate)
    }

    var resolutionDescription: String {
        width > 0 && height > 0 ? "\(width) × \(height)" : "Not available"
    }

    var videoDescription: String {
        guard let videoProfile, !videoProfile.isEmpty else { return videoCodec }
        return "\(videoCodec), \(videoProfile)"
    }

    var videoBitRateDescription: String {
        guard let videoBitRate, videoBitRate > 0 else { return "Not reported" }
        if videoBitRate >= 1_000_000 {
            return String(format: "%.1f Mbps", Double(videoBitRate) / 1_000_000)
        }
        return String(format: "%.0f kbps", Double(videoBitRate) / 1_000)
    }

    var fileSizeDescription: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    var videoProcessingDescription: String {
        switch videoProcessing {
        case "copied": return "Original picture kept unchanged"
        case "renderedOpenCaptions": return "New video created to add open captions"
        default: return "Not available"
        }
    }
}

struct AnalysisVideoAvailability: Codable {
    var state: String
    var expiresAt: Double
    var checkedAt: Double
}

struct VideoPreparationActivity {
    let projectID: String
    let message: String
}

/// A description the engine could not narrate during a generation run.
struct NarrationFailure: Identifiable, Hashable {
    let id: Int
    let start: Double
    let end: Double
    let duration: Double
    let reason: String
}

/// The summary shown for narration status, both after a run and on demand.
/// A persistent Gemini processing failure that should pause every AI action.
/// Quota/cost exhaustion and service-wide failures are distinct from an invalid
/// key; the key may still be valid even when the account has no remaining quota.
struct AIServiceIssue: Equatable, Identifiable {
    enum Kind: String { case quota, service, access }

    let id = UUID()
    var kind: Kind
    var title: String
    var message: String
    var detail: String?

    static func detect(_ rawDetail: String, connection: AIConnection = .developer, failureKind: String? = nil) -> AIServiceIssue? {
        if failureKind == "private-youtube-video" || failureKind == "youtube-video-access"
            || rawDetail == YouTubeVideo.privateAnalysisMessage { return nil }
        if let disabled = UserFacingIssue.disabledVertexAPI(rawDetail) {
            return AIServiceIssue(kind: .access, title: disabled.title, message: disabled.message, detail: rawDetail)
        }
        let detail = rawDetail.lowercased()
        if detail.contains("storage.objects.get") && detail.contains("gcp-sa-aiplatform") { return nil }
        if detail.contains("api key not valid") || detail.contains("api_key_invalid")
            || detail.contains("invalid api key") { return nil }
        if detail.contains("quota") || detail.contains("resource_exhausted") || detail.contains("429")
            || detail.contains("billing") || detail.contains("credit") || detail.contains("spend")
            || detail.contains("rate limit") {
            let guidance = connection == .developer
                ? "Add billing or credits in Google AI Studio, or wait for the limit to reset, then choose Retry AI."
                : "Check billing and quota for your Vertex AI connection, then choose Retry AI."
            return AIServiceIssue(
                kind: .quota,
                title: "Gemini Usage Limit Reached",
                message: "AI processing reached a usage limit. \(guidance)",
                detail: rawDetail)
        }
        if detail.contains("503") || detail.contains("service unavailable") || detail.contains("overloaded")
            || detail.contains("deadline exceeded") || detail.contains("try again later") {
            return AIServiceIssue(
                kind: .service,
                title: "Gemini AI Processing Unavailable",
                message: "Gemini could not process the request because the service is temporarily unavailable. AI actions are paused until you retry successfully or the service recovers.",
                detail: rawDetail)
        }
        if detail.contains("permission_denied") || detail.contains("permission denied") {
            let vertexIssue = UserFacingIssue.vertexAccess(technicalDetails: rawDetail, connection: connection)
            return AIServiceIssue(
                kind: .access,
                title: vertexIssue?.title ?? "Gemini AI Access Needs Attention",
                message: vertexIssue?.message ?? "Check your Gemini key’s project permissions and AI Studio access, then retry.",
                detail: rawDetail)
        }
        return nil
    }
}

struct NarrationFailureReport: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let generated: Int
    let failures: [NarrationFailure]
    /// Non-blocking source warnings, kept separate from narration errors.
    var warnings: [String] = []
}

enum NarrationVoiceFormatting {
    static func engineDisplayName(_ engine: String?) -> String {
        switch (engine ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "elevenlabs": return "ElevenLabs Voices"
        case "sarvam": return "Sarvam Voices"
        case "openai": return "OpenAI Voices"
        case "gemini", "gemini-developer": return "Gemini Voices"
        case "system": return "Apple Voices"
        case "windows-core": return "Windows OneCore"
        case "sapi5": return "Windows SAPI 5"
        case "windows-natural": return "Downloaded Natural Voices"
        case "piper": return "Piper Voices"
        case "unknown", "": return "Unknown engine"
        default: return "Unknown engine"
        }
    }

    static func voiceDisplayName(_ voice: String?) -> String {
        let trimmed = (voice ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased().hasPrefix("default:") {
            return "System default"
        }
        if let sarvam = SarvamCatalog.shared.voices.first(where: { $0.id == trimmed }) { return sarvam.label }
        // Windows Narrator voices are identified by their voice package name.
        if let match = trimmed.firstMatch(of: /MicrosoftWindows\.Voice\.(?<locale>[A-Za-z]{2,3}-[A-Za-z0-9]{2,8})\.(?<speaker>[A-Za-z]+)/) {
            var speaker = String(match.speaker)
            let hd = speaker.count > 2 && speaker.hasSuffix("HD")
            if hd { speaker.removeLast(2) }
            return "Microsoft \(speaker) (Natural\(hd ? " HD" : "")) - \(match.locale)"
        }
        // Piper voices are stored as ids such as en_US-amy-low.
        let piperParts = trimmed.split(separator: "-")
        if piperParts.count == 3, piperParts[0].contains("_"),
           ["x_low", "low", "medium", "high"].contains(String(piperParts[2]).lowercased()) {
            var name = piperParts[1].replacingOccurrences(of: "_", with: " ")
            if let first = name.first { name = first.uppercased() + name.dropFirst() }
            let quality = piperParts[2].replacingOccurrences(of: "_", with: " ")
            return "\(name) (\(quality)) — \(piperParts[0].replacingOccurrences(of: "_", with: "-"))"
        }
        if trimmed.contains("\\"), let last = trimmed.split(separator: "\\").last {
            return String(last)
        }
        return trimmed
    }

    static func combinedLabel(voice: String?, engine: String?) -> String {
        let name = voiceDisplayName(voice)
        return "\(engine == "openai" ? name.capitalized : name) (\(engineDisplayName(engine)))"
    }

    static func isSystemDefaultVoice(_ voice: String) -> Bool {
        let lower = voice.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "system default" || lower.hasPrefix("system default (") || lower.hasPrefix("default:")
    }

    static func systemDefaultInnerVoice(_ voice: String) -> String? {
        let trimmed = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("system default ("), trimmed.hasSuffix(")") else { return nil }
        let start = trimmed.index(trimmed.startIndex, offsetBy: "System default (".count)
        let end = trimmed.index(before: trimmed.endIndex)
        let inner = String(trimmed[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        return inner.isEmpty ? nil : inner
    }

    static func effectiveVoiceName(_ voice: String) -> String {
        if let inner = systemDefaultInnerVoice(voice) {
            return inner
        }
        return voiceDisplayName(voice)
    }

    static func voicesMatch(engineA: String, voiceA: String, engineB: String, voiceB: String) -> Bool {
        let normEngineA = engineA.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normEngineB = engineB.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normEngineA == normEngineB else { return false }
        let trimA = voiceA.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimB = voiceB.trimmingCharacters(in: .whitespacesAndNewlines)
        if isSystemDefaultVoice(trimA) && isSystemDefaultVoice(trimB) {
            if let innerA = systemDefaultInnerVoice(trimA), let innerB = systemDefaultInnerVoice(trimB) {
                return innerA.caseInsensitiveCompare(innerB) == .orderedSame
            }
            return true
        }
        return effectiveVoiceName(trimA).caseInsensitiveCompare(effectiveVoiceName(trimB)) == .orderedSame
    }
}

struct NarrationVoiceSummary: Identifiable, Hashable {
    let id: String
    let engine: String
    let engineDisplayName: String
    let voice: String
    let voiceDisplayName: String
    let count: Int
    let segmentNumbers: [Int]
    let isDifferentVoice: Bool

    var combinedLabel: String { "\(voiceDisplayName) (\(engineDisplayName))" }
}

struct NarrationVoiceSegmentEntry: Identifiable, Hashable {
    let id: Int
    let start: Double
    let end: Double
    let duration: Double
    let engine: String
    let engineDisplayName: String
    let voice: String
    let voiceDisplayName: String
    let audioFile: String
    let usesDifferentVoice: Bool
    let reason: String
    var isImported: Bool = false

    var combinedLabel: String { "\(voiceDisplayName) (\(engineDisplayName))" }
}

struct NarrationVoiceReport: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let primaryVoiceLabel: String?
    let hasDifferentVoices: Bool
    let voiceSummaries: [NarrationVoiceSummary]
    let differentSegments: [NarrationVoiceSegmentEntry]
    let allSegments: [NarrationVoiceSegmentEntry]
    var importedCount: Int = 0
    var hasMixedSources: Bool = false
    var importedFiles: [String] = []
}

/// Per-section processing state for the Transcript, Summary, and Audio
/// Description sections. Sections run one stage at a time, so the section that
/// owns the current engine stage shows a spinner while later stages wait their
/// turn. Navigation between sections stays available throughout.
enum SectionProcessingState: Equatable {
    case idle
    case queued
    case active

    var isProcessing: Bool { self != .idle }
}

struct AnalysisVideoCopy: Codable {
    var path: String
    var size: Int64
    var duration: Double
    var width: Int
    var height: Int
    var codec: String
    var audio: String
}

struct StudioProject: Codable, Identifiable {
    var overviewLanguage: String?
    var selectedLanguage: String?
    var sectionLanguages: [String: String]?
    var languageResults: [SavedLanguageResult]?
    var activeResultIDs: [String: [String: String]]?
    var exportResults: [String: ExportResultProvenance]?
    var schemaVersion: Int
    var id: String
    var name: String
    var source: String
    var duration: Double
    var width: Int
    var height: Int
    var hasAudio: Bool
    var createdAt: Double
    var updatedAt: Double
    var thumbnails: [String]
    var transcript: [Segment]
    var summary: String
    var cues: [Segment]
    var exports: [String]
    var exportMediaInfo: [String: ExportMediaInformation]?
    var status: String
    var error: String?
    var geminiVideo: AnalysisVideoAvailability?
    var cloudVideo: [String: String]?
    var referencesCloudVideo: Bool { cloudVideo?["ownership"] == "referenced" }
    var ownsCloudVideo: Bool { cloudVideo != nil && !referencesCloudVideo }
    var hasCloudStorageVideo: Bool {
        !isYouTubeURLProject && (cloudVideo != nil || originalCloudVideo != nil)
    }
    var cloudConsoleURL: URL? {
        guard let bucket = cloudVideo?["bucket"], let object = cloudVideo?["object"] else { return nil }
        var url = URLComponents()
        url.scheme = "https"
        url.host = "console.cloud.google.com"
        url.path = "/storage/browser/_details/" + bucket + "/" + object
        return url.url
    }
    var originalCloudVideo: [String: String]?
    var videoAnalysisProvider: String?
    var analysisCopy: AnalysisVideoCopy?
    var useAnalysisCopy: Bool?
    var canManageAnalysisCopy: Bool {
        !isYouTubeURLProject && (analysisCopy != nil || (cloudVideo == nil && hasFile(source)))
    }
    var showsAnalysisCopyAction: Bool {
        canManageAnalysisCopy && (analysisCopy == nil || originalExceedsAnalysisCopyLimit)
    }
    var originalExceedsAnalysisCopyLimit: Bool {
        guard hasFile(source), let original = url(source) else { return false }
        return (try? LocalVideoFilePolicy.exceedsMaximumSize(original)) == true
    }
    var availableAnalysisCopyURL: URL? { ProjectVideoFile.analysisCopy.url(in: self) }
    var usesAnalysisCopyForPlayback: Bool { useAnalysisCopy == true && availableAnalysisCopyURL != nil }
    var selectedLocalVideoURL: URL? {
        if isYouTubeURLProject { return activeLocalYouTubePlaybackURL }
        if useAnalysisCopy == true, let copy = availableAnalysisCopyURL { return copy }
        return source.isEmpty ? nil : url(source)
    }
    var sourceType: String?
    var youtubeMetadata: YouTubeVideo?
    var youtubePrivateChannelID: String?
    var privateYouTubeChannel: String? {
        youtubePrivateChannelID ?? (youtubeMetadata?.visibility == "private" ? youtubeMetadata?.channelID ?? "" : nil)
    }
    var youtubeURL: String?
    var youtubeVideoID: String?
    var youtubePlaybackVideo: YouTubePlaybackVideo?
    var localYouTubePlaybackURL: URL? {
        guard isYouTubeURLProject, let asset = youtubePlaybackVideo,
              duration.isFinite, duration > 0, asset.duration.isFinite, asset.duration > 0,
              (asset.timingAcceptedFor == duration || abs(asset.duration - duration) < 0.5),
              hasFile(asset.path) else { return nil }
        return url(asset.path)
    }
    var offersYouTubePlayerChoice: Bool { isYouTubeURLProject && !requiresLocalYouTubePlayback }
    var canChooseYouTubePlayer: Bool { offersYouTubePlayerChoice && localYouTubePlaybackURL != nil }
    var activeLocalYouTubePlaybackURL: URL? {
        canChooseYouTubePlayer && youtubePlaybackVideo?.useYouTubePlayer == true ? nil : localYouTubePlaybackURL
    }
    var usesStandaloneYouTubeAudio: Bool { isYouTubeURLProject && localYouTubePlaybackURL == nil }
    var allowsOriginalAudioImport: Bool { isYouTubeURLProject && youtubePlaybackVideo == nil }
    var hasVideoExportAudio: Bool {
        isYouTubeURLProject ? localYouTubePlaybackURL != nil && youtubePlaybackVideo?.hasAudio != false : hasAudio
    }
    var hasLocalProgramAudioForExport: Bool {
        if hasVideoExportAudio { return hasVideoExportSource }
        guard isYouTubeURLProject, youtubePlaybackVideo == nil, let audio = originalAudio else { return false }
        return hasFile(audio.path) && !audio.needsConfirmation(videoDuration: duration)
    }
    var canDownloadYouTubeSoundtrack: Bool {
        isYouTubeURLProject && !requiresLocalYouTubePlayback && originalAudio == nil
            && youtubeURL?.isEmpty == false
    }
    var hasProgramAudioForExport: Bool { hasLocalProgramAudioForExport || canDownloadYouTubeSoundtrack }
    var hasVideoExportSource: Bool {
        isYouTubeURLProject ? localYouTubePlaybackURL != nil : hasFile(source)
    }
    var requiresLocalYouTubePlayback: Bool {
        isYouTubeURLProject && privateYouTubeChannel != nil
    }
    var originalAudio: OriginalAudioAsset?
    var audioSources: AudioSourceSettings?
    var transcriptAudioSource: AudioSourceProvenance?
    var exportAudioSources: [String: AudioSourceProvenance]?
    var youtubeCaptionSource: LegacyCaptionSource?
    var transcriptGenerated: Bool?
    var summaryGenerated: Bool?
    var descriptionsGenerated: Bool?
    var narrationEngine: String?
    var narrationVoice: String?
    /// Existing-asset imports. Paths are relative to the project folder and stay
    /// portable between macOS and Windows.
    var importedAudioDescription: ImportedAudioDescription?
    var importedADTranscript: ImportedADTranscript?
    var importedAssets: [String: SavedSourceAsset]?
    var summaryOrigin: String?
    var summaryOriginSource: String?
    var lastImportReport: ImportReport?
    var importReports: [ImportReport]?
    var descriptionTimingAudit: DescriptionTimingAudit?
    /// Project-specific playback choices stored in project.json so the same
    /// choice travels with the project folder between macOS and Windows.
    var playback: ProjectPlaybackSettings?
    var undoStack: [[Segment]]?
    var redoStack: [[Segment]]?
    var transcriptUndoStack: [[Segment]]?
    var transcriptRedoStack: [[Segment]]?
    var folder: URL?
    var isYouTubeURLProject: Bool {
        sourceType == "youtube"
    }
    var hasProcessed: Bool?
    /// Set only for an in-memory placeholder representing a project folder
    /// whose project.json is missing or unreadable. Never written to disk.
    var integrityPlaceholder: Bool? = nil
    var canReprocess: Bool {
        hasProcessed == true || !transcript.isEmpty || !summary.isEmpty || !cues.isEmpty || !exports.isEmpty
    }
    var hasGeneratedContent: Bool {
        !savedLanguageResults.isEmpty || canReprocess || !thumbnails.isEmpty
            || (isYouTubeURLProject && (originalAudio != nil || youtubePlaybackVideo != nil))
            || directoryHasContent("audio-description")
            || directoryHasContent("exports")
            || !(undoStack ?? []).isEmpty
            || !(redoStack ?? []).isEmpty
            || !(transcriptUndoStack ?? []).isEmpty
            || !(transcriptRedoStack ?? []).isEmpty
    }
    func hasFile(_ relative: String) -> Bool {
        url(relative).map { FileManager.default.fileExists(atPath: $0.path) } == true
    }
    func directoryHasContent(_ relative: String) -> Bool {
        guard let directory = url(relative),
              let contents = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return false }
        return !contents.isEmpty
    }
    var hasGeneratedTranscript: Bool {
        transcriptGenerated == true || !transcript.isEmpty
    }
    /// Counts each segment's text as displayed characters, including whitespace and punctuation.
    var descriptionCharacterCount: Int { cues.reduce(0) { $0 + $1.text.count } }
    var hasNarrationAudio: Bool { cues.contains { $0.audio != nil } }
    var descriptionTimingIssueCount: Int { descriptionTimingAudit?.count ?? 0 }
    var hasDescriptionTimingIssues: Bool { descriptionTimingIssueCount > 0 }
    var summaryOriginLabel: SummaryOrigin {
        SummaryOrigin(rawValue: summaryOrigin ?? "") ?? .unknown
    }
    var importedADAudioModeLabel: String {
        importedAudioDescription?.mode == "fullMix" ? "Full AD mix" : "AD narration audio"
    }
    var canCombineImportedAudio: Bool {
        importedAudioDescription != nil && hasVideoExportSource
    }
    var narrationSourceCounts: NarrationSourceCounts {
        var counts = NarrationSourceCounts()
        for cue in cues where cue.audio != nil {
            switch cue.audioOrigin {
            case "generated": counts.generated += 1
            case "imported": counts.imported += 1
            default: counts.unknown += 1
            }
        }
        return counts
    }
    var importedNarrationFiles: [String] {
        Array(Set(cues.filter { $0.audio != nil && $0.audioOrigin == "imported" }.compactMap { $0.audioSourceName })).sorted()
    }
    var importedNarrationText: String {
        let counts = narrationSourceCounts
        var parts: [String] = []
        if counts.generated > 0 { parts.append("\(counts.generated) AI-generated") }
        if counts.imported > 0 { parts.append("\(counts.imported) imported") }
        if counts.unknown > 0 { parts.append("\(counts.unknown) unknown") }
        return parts.isEmpty ? "No narration audio" : parts.joined(separator: " · ")
    }
    var allADAudioTitle: String { hasNarrationAudio ? "Regenerate All AD Audio…" : "Generate All AD Audio" }
    var canGenerateMissingOrChangedAudio: Bool {
        hasNarrationAudio && cues.contains { SynchronizedAudioStatus.resolve(cue: $0, project: self) != .generated }
    }

    var canGenerateDescriptions: Bool {
        savedLanguageResults.contains { $0.kind == "transcript" && $0.state == "saved" } && savedLanguageResults.contains { $0.kind == "summary" && $0.state == "saved" }
    }
    func canExportText(_ content: String) -> Bool {
        switch content {
        case "transcript": return transcript.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        case "summary": return !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "descriptions": return cues.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        case "combined": return canExportText("transcript") && canExportText("descriptions")
        default: return false
        }
    }
    func hasUsableExportNarration(_ cue: Segment) -> Bool {
        guard duration.isFinite, duration > 0,
              SynchronizedAudioStatus.resolve(cue: cue, project: self) == .generated,
              !cue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              cue.start.isFinite, cue.end.isFinite,
              cue.start >= 0, cue.end > cue.start, cue.end <= duration,
              let path = cue.audio, let url = url(path),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { return false }
        return true
    }
    func hasCompleteExportNarration() -> Bool {
        !cues.isEmpty && cues.allSatisfy(hasUsableExportNarration)
    }
    func hasExportableNarration() -> Bool {
        cues.contains {
            SynchronizedAudioStatus.resolve(cue: $0, project: self) == .generated
        }
    }
    func url(_ relative: String) -> URL? {
        guard let folder else { return nil }
        let resolved = folder.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(folder.standardizedFileURL.resolvingSymlinksInPath().path + "/") else { return nil }
        return resolved
    }
}

enum SummaryOrigin: String, CaseIterable {
    case ai, imported, manual, unknown

    var title: String {
        switch self {
        case .ai: return "AI-generated"
        case .imported: return "Imported"
        case .manual: return "Manually added"
        case .unknown: return "Origin unknown"
        }
    }
    var iconName: String {
        switch self {
        case .ai: return "sparkles"
        case .imported: return "square.and.arrow.down"
        case .manual: return "person"
        case .unknown: return "questionmark.circle"
        }
    }
    var color: Color {
        switch self {
        case .ai: return .purple
        case .imported: return .teal
        case .manual: return .blue
        case .unknown: return .secondary
        }
    }
    /// Only these three labels can be chosen explicitly for a summary.
    static var editableCases: [SummaryOrigin] { [.ai, .imported, .manual] }
}

struct NarrationSourceCounts: Hashable {
    var generated = 0
    var imported = 0
    var unknown = 0
    var total: Int { generated + imported + unknown }
    var hasMixedSources: Bool { imported > 0 && generated > 0 }
}

struct ImportedAudioDescription: Codable, Hashable {
    var path: String
    var mode: String
    var sourceName: String
    var duration: Double?
}

struct ImportedADTranscript: Codable, Hashable {
    var segments: [Segment]
    var mode: String
    var format: String?
    var sourceName: String?
    var path: String?
}

struct ImportConflict: Codable, Hashable {
    var kind: String
    var id: String?
    var row: Int?
    var start: Double?
    var end: Double?
    var text: String?
}

struct ImportFlaggedSegment: Codable, Hashable, Identifiable {
    var id: String?
    var row: Int?
    var sourceLine: Int?
    var start: Double?
    var end: Double?
    var text: String?
    var conflicts: [ImportConflict]?

    var identity: String { id ?? "\(row ?? sourceLine ?? 0)" }
}

struct ImportOmittedRow: Codable, Hashable, Identifiable {
    var sourceLine: Int?
    var text: String
    var reason: String
    var code: String

    var id: String { "\(sourceLine ?? 0)-\(code)-\(text.prefix(24))" }
}

struct ImportReport: Codable, Hashable, Identifiable {
    var id: String
    var kind: String
    var sourceName: String
    var rowsImported: Int
    var rowsFlagged: Int
    var rowsOmittedAfterVideo: Int
    var rowsOmittedInvalid: Int
    var rowsOmittedTranscriptOverlap: Int?
    var videoDuration: Double?
    var omitted: [ImportOmittedRow]?
    var flagged: [ImportFlaggedSegment]?
    var warnings: [String]?
    var guidance: String?

    var kindTitle: String {
        switch kind {
        case "transcript": return "Transcript"
        case "narration": return "Descriptions"
        case "combined": return "AD Transcript"
        case "summary": return "Summary"
        case "adAudio": return "AD audio"
        case "segmentNarration": return "Narration audio"
        default: return "Import"
        }
    }
    var hasOmissions: Bool { (omitted?.count ?? 0) > 0 }
    var hasFlags: Bool { (flagged?.count ?? 0) > 0 }
}

struct DescriptionTimingAudit: Codable, Hashable {
    var count: Int
    var segments: [ImportFlaggedSegment]
    var videoDuration: Double?
    var guidance: String?
}

enum ImportedADTranscriptMode: String, CaseIterable, Identifiable {
    case narration, combined
    var id: Self { self }
    var title: String { self == .narration ? "AD narration only" : "Dialogue + AD combined" }
    var detail: String {
        self == .narration
            ? "Creates editable description segments and validates them against the transcript."
            : "Stored as one combined caption/export track. It is not split into editable descriptions."
    }
}

enum ImportedADAudioMode: String, CaseIterable, Identifiable {
    case narration, fullMix
    var id: Self { self }
    var title: String { self == .narration ? "AD narration audio only" : "Full AD mix" }
    var detail: String {
        self == .narration
            ? "Mixed with the original audio; the original is ducked while narration speaks."
            : "Used directly as the described track. The original soundtrack stays available."
    }
}

struct ImportTimingRow: Codable, Identifiable, Hashable {
    var sourceLine: Int
    var text: String
    var start: Double?
    var end: Double?
    var aiGenerated: Bool?

    var id: Int { sourceLine }
}

struct ImportTimingEvidence: Codable {
    var provider: String
    var model: String
    var returnedModel: String?
    var rows: [ImportTimingRow]
}

struct ImportTimingProposal: Codable {
    var timingProposal: ImportTimingEvidence?
    var rows: [ImportTimingRow]
    var aiGenerated: Bool?
    var reviewed: Bool?
    var omitted: [ImportOmittedRow]?
}

struct OriginalAudioAsset: Codable, Hashable {
    var path: String
    var sourceName: String
    var duration: Double
    var sha256: String
    var validationStatus: String?
    var confirmedVideoDuration: Double?
    var timingAccepted: Bool?

    func needsConfirmation(videoDuration: Double) -> Bool {
        let known = videoDuration.isFinite && videoDuration > 0
        if known && abs(duration - videoDuration) <= 0.100000001 { return false }
        return timingAccepted != true || confirmedVideoDuration != (known ? videoDuration : nil)
    }
}

struct AudioSourceSettings: Codable, Hashable {
    var export = "youtube"
    var playback = "youtube"
    var transcription = "youtube"
}

struct AudioSourceProvenance: Codable, Hashable {
    var origin: String
    var sourceName: String?
    var youtubeURL: String?
    var youtubeVideoID: String?
    var sha256: String?
    var adSource: String?
    var adSourceName: String?

    var label: String {
        if origin == "mixed" { return "Multiple audio sources" }
        if origin == "text" { return "Imported text: \(sourceName ?? "Unknown file")" }
        return origin == "youtube" ? "Extracted from YouTube" : "Imported audio: \(sourceName ?? "Unknown file")"
    }
}

struct OriginalAudioInspection: Decodable {
    var audioDuration: Double
    var videoDuration: Double?
    var difference: Double?
    var status: String
    var sourceName: String
    var sha256: String

    var warning: String {
        let audio = "Audio duration: \(NarrationTimeFormat.spokenDuration(audioDuration))"
        let timing = videoDuration.map { duration in
            "Video duration: \(NarrationTimeFormat.spokenDuration(duration))\n" +
            "Difference: \(NarrationTimeFormat.spokenDuration(difference ?? abs(audioDuration - duration)))"
        } ?? "Duration could not be verified against the YouTube video."
        return audio + "\n" + timing + "\n\nAudio starts at zero. Excess audio is omitted and shorter audio ends in silence. Audio is never stretched."
    }
}

struct ImportAssetSelection {
    var language: String?
    var originalAudio: URL?
    var localPlaybackVideo: URL?
    var originalAudioPlayback = false
    var originalAudioTranscription = false
    var transcript: URL?
    var summary: URL?
    var adTranscript: URL?
    var adTranscriptMode: ImportedADTranscriptMode = .narration
    var adAudio: URL?
    var adAudioMode: ImportedADAudioMode = .narration
    /// Reviewed timing JSON created by the TXT timing editor.
    var transcriptTiming: URL?
    var adTranscriptTiming: URL?

    var hasAny: Bool {
        originalAudio != nil || localPlaybackVideo != nil || transcript != nil || summary != nil || adTranscript != nil || adAudio != nil
    }
    var hasTextNeedingTiming: Bool {
        [transcript, adTranscript].contains { $0?.pathExtension.lowercased() == "txt" }
    }
}

struct ProjectVideoInformation {
    let projectName: String
    let projectType: String
    let projectSize: String
    let projectFolder: String
    let sourceDetailLabel: String
    let sourceDetail: String
    let youtubeVideoID: String?
    let sourceURL: String?
    let duration: String
    let spokenDuration: String
    let frameRate: String
    let resolution: String
    let videoCodec: String
    let videoBitRate: String
    let color: String
    let audio: String
    let container: String
    let sourceFileSize: String

    static func youtubeSource(for project: StudioProject) -> (videoID: String?, url: String?) {
        let url = project.youtubeURL.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let savedVideoID = project.youtubeMetadata?.videoID.trimmingCharacters(in: .whitespacesAndNewlines)
        let videoID = url.flatMap { VidiStudioShareLink.youtubeVideoID(from: $0) }
            ?? savedVideoID.flatMap { $0.isEmpty ? nil : $0 }
        return (videoID, url)
    }

    init(project: StudioProject) {
        let probe = Self.loadProbe(project)
        let streams = probe?["streams"] as? [[String: Any]] ?? []
        let video = streams.first { $0["codec_type"] as? String == "video" }
        let audioStream = streams.first { $0["codec_type"] as? String == "audio" }
        let format = probe?["format"] as? [String: Any]

        projectName = project.name
        projectType = project.isYouTubeURLProject ? "YouTube Video" : "Local Video"
        projectSize = Self.formattedByteCount(Self.projectFolderSize(project)) ?? "Not available"
        projectFolder = project.folder?.path ?? "Not available"
        sourceDetailLabel = project.isYouTubeURLProject ? "Video ID" : project.analysisCopy != nil ? "Original Video File" : "Source File"
        if project.isYouTubeURLProject {
            let youtube = Self.youtubeSource(for: project)
            youtubeVideoID = youtube.videoID
            sourceDetail = youtubeVideoID ?? "Not available"
            sourceURL = youtube.url
        } else {
            youtubeVideoID = nil
            let filename = URL(fileURLWithPath: project.source).lastPathComponent
            sourceDetail = filename.isEmpty ? "Not available" : filename
            sourceURL = nil
        }

        let probedDuration = Self.number(format?["duration"]) ?? Self.number(video?["duration"])
        let resolvedDuration = project.duration.isFinite && project.duration > 0 ? project.duration : probedDuration
        duration = Self.duration(resolvedDuration)
        spokenDuration = NarrationTimeFormat.spokenProjectDuration(resolvedDuration)

        let width = project.width > 0 ? project.width : Self.integer(video?["width"])
        let height = project.height > 0 ? project.height : Self.integer(video?["height"])
        resolution = width > 0 && height > 0 ? "\(width) × \(height)" : "Not available"

        let rate = Self.rate(video?["avg_frame_rate"]) ?? Self.rate(video?["r_frame_rate"])
        frameRate = rate.map(Self.frameRate) ?? "Not available"
        videoCodec = Self.codecDescription(video) ?? "Not available"
        videoBitRate = Self.bitRate(Self.integer64(video?["bit_rate"]))
        color = Self.colorDescription(video)
        audio = Self.audioDescription(audioStream, hasAudio: project.hasAudio)
        container = Self.text(format?["format_long_name"])
            ?? Self.text(format?["format_name"])?.replacingOccurrences(of: ",", with: ", ")
            ?? (project.isYouTubeURLProject ? "YouTube stream" : "Not available")

        let byteCount = Self.localFileSize(project) ?? Self.integer64(format?["size"])
        sourceFileSize = project.isYouTubeURLProject
            ? "Not stored locally"
            : Self.formattedByteCount(byteCount) ?? "Not available"
    }

    private static func loadProbe(_ project: StudioProject) -> [String: Any]? {
        guard let url = project.url("metadata/probe.json"),
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return object as? [String: Any]
    }

    private static func localFileSize(_ project: StudioProject) -> Int64? {
        guard !project.isYouTubeURLProject,
              let url = project.url(project.source),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    private static func projectFolderSize(_ project: StudioProject) -> Int64? {
        guard let folder = project.folder,
              let enumerator = FileManager.default.enumerator(
                at: folder,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [.skipsPackageDescendants]
              ) else { return nil }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }

    private static func formattedByteCount(_ value: Int64?) -> String? {
        value.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
    }

    private static func text(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        guard let text = text(value), let number = Double(text), number.isFinite else { return nil }
        return number
    }

    private static func integer(_ value: Any?) -> Int {
        if let number = value as? NSNumber { return number.intValue }
        return text(value).flatMap(Int.init) ?? 0
    }

    private static func integer64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        return text(value).flatMap(Int64.init)
    }

    private static func rate(_ value: Any?) -> Double? {
        guard let raw = text(value) else { return nil }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
        let result: Double?
        if parts.count == 2, let numerator = Double(parts[0]), let denominator = Double(parts[1]), denominator != 0 {
            result = numerator / denominator
        } else {
            result = Double(raw)
        }
        guard let result, result.isFinite, result > 0 else { return nil }
        return result
    }

    private static func frameRate(_ value: Double) -> String {
        if abs(value.rounded() - value) < 0.005 { return "\(Int(value.rounded())) fps" }
        return String(format: "%.2f fps", value)
    }

    private static func duration(_ value: Double?) -> String {
        guard let value, value.isFinite, value > 0 else { return "Not available" }
        return NarrationTimeFormat.projectDuration(value)
    }

    private static func codecDescription(_ stream: [String: Any]?) -> String? {
        text(stream?["codec_long_name"]) ?? text(stream?["codec_name"])?.uppercased()
    }

    private static func bitRate(_ value: Int64?) -> String {
        guard let value, value > 0 else { return "Not reported" }
        if value >= 1_000_000 {
            return String(format: "%.1f Mbps", Double(value) / 1_000_000)
        }
        return String(format: "%.0f kbps", Double(value) / 1_000)
    }

    private static func colorDescription(_ stream: [String: Any]?) -> String {
        guard let stream else { return "Not reported" }
        let transfer = text(stream["color_transfer"])
        let primaries = text(stream["color_primaries"])
        let pixelFormat = text(stream["pix_fmt"])
        let sideData = stream["side_data_list"] as? [[String: Any]] ?? []
        let hasDolbyVision = sideData.contains {
            let type = text($0["side_data_type"])?.lowercased() ?? ""
            return type.contains("dovi") || type.contains("dolby vision")
        }
        let dynamicRange: String
        if hasDolbyVision {
            dynamicRange = "Dolby Vision HDR"
        } else if transfer == "smpte2084" {
            dynamicRange = "HDR (PQ)"
        } else if transfer == "arib-std-b67" {
            dynamicRange = "HDR (HLG)"
        } else if primaries == "bt2020" {
            dynamicRange = "BT.2020 wide color"
        } else {
            dynamicRange = "SDR or not reported"
        }
        return [dynamicRange, pixelFormat, primaries].compactMap { $0 }.joined(separator: ", ")
    }

    private static func audioDescription(_ stream: [String: Any]?, hasAudio: Bool) -> String {
        guard let stream else { return hasAudio ? "Present" : "No audio track" }
        let codec = codecDescription(stream) ?? "Audio track"
        guard let channels = number(stream["channels"]).map(Int.init), channels > 0 else { return codec }
        return "\(codec), \(channels) ch"
    }
}
enum SystemCaptionPreferences {
    static var prefersSubtitlesAndSDH: Bool {
        let characteristics = MACaptionAppearanceCopyPreferredCaptioningMediaCharacteristics(.user)
            .takeRetainedValue() as? [String] ?? []
        return prefersSubtitlesAndSDH(in: characteristics)
    }

    static func prefersSubtitlesAndSDH(in characteristics: [String]) -> Bool {
        let spokenDialogue = MAMediaCharacteristicTranscribesSpokenDialogForAccessibility as String
        let musicAndSound = MAMediaCharacteristicDescribesMusicAndSoundForAccessibility as String
        return characteristics.contains(spokenDialogue) || characteristics.contains(musicAndSound)
    }
}

struct StudioSettings: Codable, Equatable {
    static let defaultLibraryURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Documents/VidiStudio Projects")
    static let legacyDefaultLibraryURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Movies/VidiStudio Projects")
    /// The Gemini API key is owned by the macOS Keychain, not this struct or the config
    /// file. It is intentionally a computed property so it is excluded from `Codable`
    /// (never written to `config.json`) and survives app updates and reinstalls.
    var apiKey: String {
        get { KeychainStore.read() ?? "" }
        set { KeychainStore.write(newValue) }
    }
    var aiProvider = "developer"
    var localAIProvider = "gemini-developer"
    var localProviderOverrides: [String: String] = [:]
    var youtubeNarration: NarrationPreferences?
    var openAIProfile = "balanced"
    var openAIReasoning = "medium"
    var openAIDetail = "low"
    var openAIModels: [String: String] = [:]
    var openAIModelIDs: [String] = []
    var openAIVideoModels: [String: [String]]?
    var openAIKeyValid = false
    var openAISpeechModel = "gpt-realtime-2.1-mini"
    var openAIVoice = "marin"
    var openAISpeechRate: Int?
    var openAISpeechPitch: Int?
    var openAISpeechVolume: Int?
    var openAIKey: String { KeychainStore.openAI.read() ?? "" }
    // Preserve inactive account-branch preferences when opening the same local settings here.
    var managedSelections: [String: String]?
    var vertexAuth = "signin"
    var vertexProject = ""
    var vertexBucket = ""
    mutating func selectVertexProject(_ id: String) {
        if id != vertexProject || id.isEmpty { vertexBucket = "" }
        vertexProject = id
    }
    var vertexConnected = false
    var vertexCredentialRevision = 0
    var vertexModels: [String: String] = [:]
    var vertexExpressModels: [String: String] = [:]
    var vertexCatalog: [String] = []
    var geminiPlan = "free"
    var models: [String: String] = [:]
    var prompts: [String: [String: String]] = [:]
    var defaultOutputLanguage: String?
    var defaultYouTubeOutputLanguage: String?
    var outputLanguages: [String: String] = ["transcript": "auto", "summary": "auto", "audio_descriptions": "auto"]
    var apiVersion = "v1beta"
    var videoProcessing = "agentic"

    var hasVertexCredential: Bool {
        vertexAuth == "express" ? KeychainStore.vertex.containsValue() : vertexConnected
    }

    var canTestGoogleCloud: Bool {
        vertexConnected && !vertexProject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !vertexBucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var canTestVertexConnection: Bool {
        vertexAuth == "express" ? hasVertexCredential : canTestGoogleCloud
    }

    var hasApiKey: Bool {
        if aiProvider == "vertex" { return hasVertexCredential }
        return !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var theme = "system"
    /// Reveals advanced Settings surfaces such as Developer prompts. Off by default.
    var developerMode = false
    var hasPersonalGeminiKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var developerModeEnabled: Bool { developerMode && (hasPersonalGeminiKey || openAIKeyValid) }
    var ttsMode = "system" {
        didSet {
            if usesCloudNarration && summarySpeech == nil { summarySpeech = initialSummarySpeech }
            normalizeNarrationPlayback()
        }
    }
    var narrationPlayback = "generated" {
        didSet { normalizeNarrationPlayback() }
    }
    /// Gemini narration is played only from saved, synchronized audio.
    @discardableResult
    mutating func normalizeNarrationPlayback() -> Bool {
        guard usesCloudNarration, narrationPlayback != "generated" else { return false }
        narrationPlayback = "generated"
        return true
    }
    var soundWhenNarrationOff = true
    var soundWhenNarrationMissing = true
    var soundWhenTimingInvalid = true
    var soundAfterExport = true
    var soundAfterGeneration = true
    var soundAfterAICopy = true
    var systemVoice = ""
    var piperVoice = ""
    var systemSpeechRate = 1.0
    var systemSpeechPitch = 1.0
    var systemSpeechVolume = 1.0
    var summarySentenceHighlightEnabled = true
    var summaryWordHighlightEnabled = true
    var summarySentenceHighlight = SummaryHighlightColor.defaultSentenceHex
    var summaryWordHighlight = SummaryHighlightColor.defaultWordHex
    var searchHighlightEnabled = true
    var searchHighlightColor = ProjectSearchHighlight.defaultColor
    var captionDisplayMode = "off"
    var captionFontSize = 24.0
    var captionTextColor = "#FFFFFF"
    var captionBackgroundColor = "#000000"
    var adCaptionTextColor = "#FFD60A"
    var adCaptionBackgroundColor = "#3A2F00"
    var captionBackgroundOpacity = 0.75
    var captionPosition = "bottom"
    var elevenlabsSpeech: ElevenLabsSpeechSettings? = nil
    var elevenlabsKeyStatus = "unverified"
    var elevenlabsCredentialRevision = 0
    var sarvamSpeech = SarvamSpeechSettings()
    var sarvamKeyStatus = "unverified"
    var sarvamCredentialRevision = 0
    var summarySpeech: LocalSummarySpeech? = nil
    var geminiVoice = "Kore"
    var geminiVoiceName: String? = nil
    var vertexGeminiVoice: String? = nil
    var vertexGeminiVoiceName: String? = nil
    var ffmpegPath = ""
    var ffprobePath = ""
    var libraryPath = StudioSettings.defaultLibraryURL.path
    static var url: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/VidiStudio/config.json") }

    var narrationSignature: String {
        if ttsMode == "openai" {
            let base = "openai|\(openAIVoice)|\(openAISpeechModel)"
            let tuning = [openAISpeechRate ?? 100, openAISpeechPitch ?? 100, openAISpeechVolume ?? 100]
            return tuning.allSatisfy { $0 == 100 } ? base : base + "|" + tuning.map(String.init).joined(separator: "|")
        }
        if ttsMode == "elevenlabs" { return (elevenlabsSpeech ?? ElevenLabsSpeechSettings()).signature }
        if ttsMode == "sarvam" { return sarvamSpeech.signature }
        if isGeminiNarration {
            let model = aiProvider == "vertex" ? vertexModels["tts_audio"] : models["tts_audio"]
            return "gemini|\(geminiNarrationVoice.id)|\(model ?? "")"
        }
        if ttsMode == "piper" {
            return piperSpeechSignature
        }
        return systemSpeechSignature
    }

    var piperSpeechSignature: String {
        String(
            format: "piper|%@|%.3f|%.3f|%.3f",
            locale: Locale(identifier: "en_US_POSIX"),
            piperVoiceSignature,
            systemSpeechRate,
            systemSpeechPitch,
            systemSpeechVolume
        )
    }

    /// Piper falls back to a legacy Piper id that older builds stored in `systemVoice`.
    var piperVoiceSignature: String {
        let selected = piperVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        if !selected.isEmpty { return selected }
        let legacy = systemVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        return legacy.isEmpty ? "Piper voice" : legacy
    }

    var currentNarrationEngine: String {
        if ttsMode == "openai" { return "openai" }
        if ttsMode == "elevenlabs" { return "elevenlabs" }
        if ttsMode == "sarvam" { return "sarvam" }
        if ttsMode == "gemini" { return "gemini" }
        if ttsMode == "piper" { return "piper" }
        return "system"
    }

    var currentNarrationVoice: String {
        if ttsMode == "openai" { return openAIVoice.capitalized }
        if ttsMode == "elevenlabs" { return (elevenlabsSpeech?.voiceName.isEmpty == false ? elevenlabsSpeech?.voiceName : elevenlabsSpeech?.voice) ?? "" }
        if ttsMode == "sarvam" { return sarvamSpeech.selected.voice.isEmpty ? "Default voice" : sarvamSpeech.selected.voice }
        if isGeminiNarration {
            return geminiNarrationVoice.name
        }
        if ttsMode == "piper" { return piperVoiceSignature }
        let selected = systemVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        if !selected.isEmpty { return selected }
        if let voice = SystemSpeechVoiceResolver.defaultVoiceDisplayName {
            return "System default (\(voice))"
        }
        return "System default"
    }

    @MainActor var currentNarrationLanguage: String {
        if ttsMode == "elevenlabs" { return elevenlabsSpeech?.language == "auto" ? "Automatic" : (Locale.current.localizedString(forLanguageCode: elevenlabsSpeech?.language ?? "") ?? "Automatic") }
        if ttsMode == "sarvam" { return SarvamCatalog.shared.languages[sarvamSpeech.selected.language] ?? sarvamSpeech.selected.language }
        if isGeminiNarration || ttsMode == "openai" { return "Multilingual" }
        if ttsMode == "piper" {
            return PiperVoiceManager.shared.voice(id: piperVoiceSignature)?.languageLabel ?? "Unknown"
        }
        guard let voice = SystemSpeechVoiceResolver.selectedVoice(named: systemVoice) else { return "Unknown" }
        return Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language
    }

    var currentNarrationSummary: String {
        NarrationVoiceFormatting.combinedLabel(voice: currentNarrationVoice, engine: currentNarrationEngine)
    }

    var systemSpeechSignature: String {
        let selectedVoice = systemVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        let voiceSignature = selectedVoice.isEmpty
            ? "default:\(SystemSpeechVoiceResolver.defaultVoiceIdentifier ?? "automatic")"
            : selectedVoice
        return String(
            format: "system|%@|%.3f|%.3f|%.3f",
            locale: Locale(identifier: "en_US_POSIX"),
            voiceSignature,
            systemSpeechRate,
            systemSpeechPitch,
            systemSpeechVolume
        )
    }

    /// Recognizes catalog ids such as `en_US-amy-low` without treating Apple voice names as Piper.
    static func looksLikePiperVoiceIdentifier(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].contains("_") else { return false }
        return ["x_low", "low", "medium", "high"].contains(parts[2].lowercased())
    }

    mutating func restoreSystemSpeechDefaults() {
        systemSpeechRate = 1.0
        systemSpeechPitch = 1.0
        systemSpeechVolume = 1.0
    }

    mutating func restoreHighlightDefaults() {
        summarySentenceHighlightEnabled = true
        summaryWordHighlightEnabled = true
        summarySentenceHighlight = SummaryHighlightColor.defaultSentenceHex
        summaryWordHighlight = SummaryHighlightColor.defaultWordHex
        searchHighlightEnabled = true
        searchHighlightColor = ProjectSearchHighlight.defaultColor
    }

    mutating func restoreCaptionAppearanceDefaults() {
        captionFontSize = 24.0
        captionTextColor = "#FFFFFF"
        captionBackgroundColor = "#000000"
        adCaptionTextColor = "#FFD60A"
        adCaptionBackgroundColor = "#3A2F00"
        captionBackgroundOpacity = 0.75
        captionPosition = "bottom"
    }
}

extension Notification.Name {
    static let vidiStudioOpenSettingsSection = Notification.Name("VidiStudioOpenSettingsSection")
    static let vidiStudioSettingsDidChange = Notification.Name("VidiStudioSettingsDidChange")
    static let vidiStudioCloudAccountDidChange = Notification.Name("VidiStudioCloudAccountDidChange")
    static let vidiStudioProjectNarrationDidChange = Notification.Name("VidiStudioProjectNarrationDidChange")
    static let vidiStudioProjectFollowDidChange = Notification.Name("VidiStudioProjectFollowDidChange")
    static let vidiStudioLanguageWillChange = Notification.Name("VidiStudioLanguageWillChange")
    static let vidiStudioLanguageDidChange = Notification.Name("VidiStudioLanguageDidChange")
    static let vidiStudioImportedContentDidChange = Notification.Name("VidiStudioImportedContentDidChange")
    static let vidiStudioNarrationAudioWillDelete = Notification.Name("VidiStudioNarrationAudioWillDelete")
}

/// Handoff for opening Settings on a specific section. The request is stored in
/// UserDefaults as well as posted, because the Settings view may not exist yet
/// when the request is made and would otherwise miss the notification.
enum SettingsSectionRequest {
    static let defaultsKey = "VidiStudioRequestedSettingsSection"

    static func request(_ section: String) {
        UserDefaults.standard.set(section, forKey: defaultsKey)
        NotificationCenter.default.post(
            name: .vidiStudioOpenSettingsSection,
            object: nil,
            userInfo: ["section": section]
        )
    }

    static func requestProject(_ project: StudioProject) {
        UserDefaults.standard.set([
            "id": project.id, "name": project.name, "folder": project.folder?.path ?? "",
            "sourceTitle": project.sourceTitle
        ], forKey: defaultsKey + "Project")
        request("Projects")
    }

    static func consumeProject() -> OpenProjectReference? {
        guard let value = UserDefaults.standard.dictionary(forKey: defaultsKey + "Project") as? [String: String], let id = value["id"], let name = value["name"] else { return nil }
        UserDefaults.standard.removeObject(forKey: defaultsKey + "Project")
        return OpenProjectReference(
            id: id, name: name, folder: value["folder"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) },
            sourceTitle: value["sourceTitle"]
        )
    }

    /// Returns and clears a pending request, or nil when there is none.
    static func consume() -> String? {
        guard let section = UserDefaults.standard.string(forKey: defaultsKey) else { return nil }
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        return section == "Gemini API" ? "Gemini" : section
    }
}

/// Project-specific playback choices persisted in the project's `project.json`.
/// Both desktop apps read and write the same `playback` object, so the choices
/// travel with the project folder instead of staying on one computer.
struct ProjectPlaybackSettings: Codable, Equatable {
    var narrationEnabled: Bool?
    var followTranscript: Bool?
}

enum ProjectPlaybackPreferences {
    static let narrationField = "narrationEnabled"
    static let followField = "followTranscript"

    /// Legacy user-defaults keys used before the choices moved into project.json.
    /// They are read once to migrate an existing choice and are never written.
    static func narrationKey(_ projectID: String) -> String {
        "projectNarrationEnabled.\(projectID)"
    }

    static func followKey(_ projectID: String) -> String {
        "projectFollowTranscript.\(projectID)"
    }

    static func narrationEnabled(folder: URL?, projectID: String) -> Bool {
        value(
            for: narrationField,
            folder: folder,
            projectID: projectID,
            legacyKey: narrationKey(projectID)
        ) ?? false
    }

    static func followEnabled(folder: URL?, projectID: String) -> Bool {
        value(
            for: followField,
            folder: folder,
            projectID: projectID,
            legacyKey: followKey(projectID)
        ) ?? true
    }

    static func setNarrationEnabled(_ enabled: Bool, folder: URL?, projectID: String) {
        guard value(for: narrationField, folder: folder, projectID: projectID, legacyKey: nil) != enabled else { return }
        write(narrationField, enabled, folder: folder, projectID: projectID)
        announceNarrationChange(enabled, projectID: projectID)
    }

    static func setFollowEnabled(_ enabled: Bool, folder: URL?, projectID: String) {
        guard value(for: followField, folder: folder, projectID: projectID, legacyKey: nil) != enabled else { return }
        write(followField, enabled, folder: folder, projectID: projectID)
        announceFollowChange(enabled, projectID: projectID)
    }

    static func announceNarrationChange(_ enabled: Bool, projectID: String) {
        NotificationCenter.default.post(
            name: .vidiStudioProjectNarrationDidChange,
            object: nil,
            userInfo: ["projectID": projectID, "enabled": enabled]
        )
    }

    static func announceFollowChange(_ enabled: Bool, projectID: String) {
        NotificationCenter.default.post(
            name: .vidiStudioProjectFollowDidChange,
            object: nil,
            userInfo: ["projectID": projectID, "enabled": enabled]
        )
    }

    /// Reads the saved choice from project.json. A choice made before it moved
    /// into the project is migrated once from the legacy user-defaults key.
    private static func value(
        for field: String,
        folder: URL?,
        projectID: String,
        legacyKey: String?
    ) -> Bool? {
        guard !projectID.isEmpty else { return nil }
        if let saved = manifestPlayback(folder)?[field] as? Bool { return saved }
        guard let legacyKey,
              let legacy = UserDefaults.standard.object(forKey: legacyKey) as? Bool else { return nil }
        write(field, legacy, folder: folder, projectID: projectID)
        return legacy
    }

    /// Writes one playback choice into project.json while preserving every
    /// other project field, including fields this app does not model.
    private static func write(_ field: String, _ enabled: Bool, folder: URL?, projectID: String) {
        guard !projectID.isEmpty,
              let url = manifestURL(folder),
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              var root = object as? [String: Any] else { return }
        var playback = root["playback"] as? [String: Any] ?? [:]
        playback[field] = enabled
        root["playback"] = playback
        guard let updated = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted]) else { return }
        try? updated.write(to: url, options: .atomic)
    }

    private static func manifestPlayback(_ folder: URL?) -> [String: Any]? {
        guard let url = manifestURL(folder),
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any] else { return nil }
        return root["playback"] as? [String: Any]
    }

    private static func manifestURL(_ folder: URL?) -> URL? {
        folder?.appendingPathComponent("project.json")
    }
}

struct OpenProjectReference: Identifiable, Equatable {
    let id: String
    var name: String
    var folder: URL?
    var sourceTitle: String?

    var accessibleProjectName: String {
        sourceTitle.map { "\(name), \($0)" } ?? name
    }
}

@MainActor @Observable
final class OpenProjectRegistry {
    enum SharedVideoOpening: Equatable {
        case preparing
        case openingEditor(String)
    }
    var sharedVideoOpening: SharedVideoOpening? {
        didSet {
            if sharedVideoOpening == nil {
                sharedVideoPanel?.orderOut(nil)
                sharedVideoPanel = nil
            }
        }
    }
    private var sharedVideoPanel: SharedVideoProgressPanel?
    private var sharedVideoStarted = ContinuousClock.now
    var restoreLibraryAfterSharedOpen: (() -> Void)?

    func beginSharedVideoOpening(message: String, accessibilityID: String, studio: StudioModel? = nil) {
        sharedVideoStarted = .now
        sharedVideoOpening = .preparing
        if !AppWindowLifetime.isLibraryMiniaturized {
            sharedVideoPanel = SharedVideoProgressPanel(message: message, accessibilityID: accessibilityID, studio: studio)
            sharedVideoPanel?.showOverCurrentWindow()
        }
    }

    func sharedEditorDidOpen(_ id: String) {
        guard sharedVideoOpening == .openingEditor(id) else { return }
        if let restore = restoreLibraryAfterSharedOpen {
            restoreLibraryAfterSharedOpen = nil
            DispatchQueue.main.async(execute: restore)
        }
        let started = sharedVideoStarted
        Task { @MainActor in
            // Keep a fast reopen perceptible without postponing the editor.
            try? await Task.sleep(until: started.advanced(by: .milliseconds(450)), clock: .continuous)
            if sharedVideoStarted == started { sharedVideoOpening = nil }
        }
    }

    private(set) var projects: [OpenProjectReference] = []
    private var owners: [String: Set<UUID>] = [:]
    private var languageEditors: [UUID: EditorShortcutActions] = [:]

    func open(_ id: String, name: String, folder: URL? = nil, sourceTitle: String? = nil,
              owner: UUID? = nil, actions: EditorShortcutActions? = nil) {
        sharedEditorDidOpen(id)
        if let owner { owners[id, default: []].insert(owner); if let actions { languageEditors[owner] = actions } }
        if let index = projects.firstIndex(where: { $0.id == id }) {
            if projects[index].name != name { projects[index].name = name }
            if let folder, projects[index].folder != folder { projects[index].folder = folder }
            if let sourceTitle, projects[index].sourceTitle != sourceTitle { projects[index].sourceTitle = sourceTitle }
        } else {
            projects.append(OpenProjectReference(id: id, name: name, folder: folder, sourceTitle: sourceTitle))
        }
    }

    func languageEditors(for id: String) -> [EditorShortcutActions] { (owners[id] ?? []).compactMap { languageEditors[$0] } }
    func languageSettingsAvailable(for id: String) -> Bool {
        languageEditors(for: id).allSatisfy { $0.available && !$0.hasUnsavedSummaryEdits }
    }

    func close(_ id: String, owner: UUID? = nil) {
        if let owner {
            languageEditors[owner] = nil
            owners[id]?.remove(owner)
            if owners[id]?.isEmpty == false { return }
        }
        owners[id] = nil
        projects.removeAll { $0.id == id }
    }
}

struct ProjectManagementRequest: Identifiable {
    let id = UUID()
    let action: String
    let project: StudioProject
}

@MainActor @Observable
final class StudioModel {
    var languageDeletionProject: StudioProject?
    var languageDeletionComponent: GeneratedContentComponent?

    var showingYouTubeDetails = false
    var youtubeInspectorRefresh: String?
    var youtubeRefreshApprovedProjectID: String?
    static let defaultErrorTitle = "VidiStudio Couldn’t Finish"
    var projects: [StudioProject] = []
    var projectManagementRequest: ProjectManagementRequest?
    private var removedProjectFolders = ProjectListVisibility().removedFolders
    var listedProjects: [StudioProject] {
        projects.filter { project in
            guard let folder = project.folder else { return true }
            return !removedProjectFolders.contains(ProjectFolderIdentity.normalize(folder).path)
        }
    }
    /// Latest integrity audit for every project currently shown, including
    /// in-memory damaged placeholders whose project.json cannot be decoded.
    var projectIntegrity: [String: ProjectIntegrityReport] = [:]
    private var persistsProjectSelection = true
    var selectedID: String? { didSet { if persistsProjectSelection { UserDefaults.standard.set(selectedID, forKey: "lastProjectID") } } }
    var settings = StudioSettings() {
        didSet {
            if settings.aiProvider == "vertex" { settings.aiProvider = "developer" }
            if settings.aiProvider != oldValue.aiProvider || settings.vertexAuth != oldValue.vertexAuth || settings.vertexProject != oldValue.vertexProject { aiServiceIssue = nil }
            guard settingsPersistenceEnabled, !applyingExternalSettings, settings != oldValue else { return }
            persistSettings(reloadProjects: settings.libraryPath != oldValue.libraryPath)
        }
    }
    @ObservationIgnored private var settingsPersistenceEnabled = false
    @ObservationIgnored private var applyingExternalSettings = false
    var settingsSection = "Appearance"
    var voiceSettingsSource = "local"
    var isMakingAICopy = false
    private(set) var importingOpenAIOriginal = false
    var busy = false
    var processingSection: String?
    private var announcesGenerationStages = false
    @ObservationIgnored private var announcedGenerationStages = GenerationProcessingAnnouncement()

    var generationAnnouncementStage: String? {
        guard busy, exportActivity == nil, announcesGenerationStages,
              let processingSection, processingPlan.contains(processingSection) else { return nil }
        return processingSection
    }

    func takeGenerationAnnouncement() -> String? {
        announcedGenerationStages.take(stage: generationAnnouncementStage)
    }
    var activeAIProcessing: (projectID: String, provider: String, model: String?)?
    var contentTransferCommand: String?
    var contentTransferProgress: Double?
    /// Ordered analysis stages for the run in progress (for example
    /// `["transcript", "summary", "descriptions"]` for Analyze Video). Empty for
    /// commands that do not process a section.
    var processingPlan: [String] = []
    var videoPreparationActivity: VideoPreparationActivity?
    var exportActivity: ExportSession? {
        didSet {
            if let oldValue, oldValue.id != exportActivity?.id {
                ExportSessionRegistry.shared.end(oldValue)
            }
        }
    }
    var cancellationRequested = false
    private(set) var showsProcessingCancel = false
    var canCancelCurrentOperation: Bool { showsProcessingCancel && !cancellationRequested && process?.isRunning == true }
    @ObservationIgnored private var processingCancelFile: URL?
    var message = "All files stay in your local project folders."
    var progress = 0.0
    var error: String?
    var errorTitle = StudioModel.defaultErrorTitle
    var narrationFailureReport: NarrationFailureReport?
    var narrationVoiceReport: NarrationVoiceReport?
    /// Import reports produced during the current import batch. The editor
    /// presents them together and clears them after review.
    var importReports: [ImportReport] = []
    @ObservationIgnored private var pendingVoiceMismatchReview = false
    var isSynthesizingNarration = false
    var narratingSegmentID: String?
    var narratingSegmentIndex: Int?
    var narratingTotalCount = 0
    var narratingQueueIDs: Set<String> = []
    var logs: [String] = []
    var screenText: String?
    var screenTimestamp = 0.0
    var process: Process?
    var isCreatingProject = false
    private var newProjectHost: UUID?
    var isBrowsingCloudVideos = false
    var canBeginNewProject: Bool { !busy && !isCreatingProject && !isBrowsingCloudVideos }
    var showsCloudStorageCommands: Bool { false }
    var canOpenCloudVideos: Bool { canBeginNewProject && showsCloudStorageCommands }
    func openCloudVideos() {
        guard canOpenCloudVideos else { return }
        isBrowsingCloudVideos = true
    }
    private(set) var newProjectSource = NewProjectSource.videoFile
    /// Opens the New Project dialog. Local and YouTube projects can be created
    /// without a Gemini key; AI actions explain their own prerequisites later.
    func beginNewProject(source: NewProjectSource = .videoFile, host: UUID? = nil) {
        guard canBeginNewProject else { return }
        newProjectSource = source
        newProjectHost = host
        isCreatingProject = true
    }
    func newProjectPresentation(for host: UUID? = nil) -> Binding<Bool> {
        Binding(
            get: { self.isCreatingProject && self.newProjectHost == host },
            set: { if !$0 && self.newProjectHost == host { self.isCreatingProject = false } }
        )
    }
    var availableGeminiModels: [GeminiModelOption] = []
    var geminiModelsLoaded = false
    var refreshingGeminiCatalog = false
    var canChooseDeveloperModels: Bool {
        settings.aiProvider != "vertex" && settings.hasApiKey && apiKeyVerified == true && geminiModelsLoaded
    }
    var cloudBuckets: [String] = []
    var cloudProjects: [CloudProjectChoice] = []
    var cloudFiles: [StorageFileChoice] = []
    var cloudPreview: StorageFilePreview?
    private var projectCloudPermissions: [String: CloudObjectPermissions] = [:]
    private var checkingProjectCloudPermissions: Set<String> = []
    private(set) var cloudPermissionsSession = UUID()

    func invalidateCloudPermissions() {
        cloudPermissionsSession = UUID()
        projectCloudPermissions.removeAll()
    }

    func verifyCloudPermissions(bucket: String, object: String) async -> CloudObjectPermissions? {
        guard settings.vertexConnected,
              let engine = Bundle.main.resourceURL?.appendingPathComponent("Engine/vidistudio-engine") else { return nil }
        let configuration = StudioSettings.url.path
        return await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = engine
            process.arguments = ["cloud-object-permissions", "--source-bucket", bucket, "--name", object]
            process.environment = ProcessInfo.processInfo.environment.merging(["VIDISTUDIO_CONFIG": configuration]) { _, path in path }
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let lines = String(data: data, encoding: .utf8) else { return nil }
            for line in lines.split(separator: "\n") {
                if let result = try? JSONDecoder().decode(CloudPermissionResponse.self, from: Data(line.utf8)),
                   let verified = result.cloudPermissions { return verified }
            }
            return nil
        }.value
    }

    func cloudPermissionKey(for project: StudioProject?) -> String? {
        guard settings.vertexConnected, project?.ownsCloudVideo == true, let cloud = project?.cloudVideo,
              cloud["project"] == settings.vertexProject, cloud["bucket"] == settings.vertexBucket,
              let object = cloud["object"], let generation = cloud["generation"] else { return nil }
        return "\(settings.vertexProject)/\(settings.vertexBucket)/\(object)#\(generation)"
    }

    func cloudPermissions(for project: StudioProject?) -> CloudObjectPermissions? {
        cloudPermissionKey(for: project).flatMap { projectCloudPermissions[$0] }
    }

    func canDeleteProjectVideo(_ project: StudioProject?) -> Bool {
        project?.ownsCloudVideo != true || cloudPermissions(for: project)?.delete == true
    }

    func checkProjectCloudPermissions(_ project: StudioProject?) async {
        guard let key = cloudPermissionKey(for: project), let cloud = project?.cloudVideo,
              let bucket = cloud["bucket"], let object = cloud["object"] else { return }
        let session = cloudPermissionsSession
        let request = "\(session)/\(key)"
        guard checkingProjectCloudPermissions.insert(request).inserted else { return }
        defer { checkingProjectCloudPermissions.remove(request) }
        projectCloudPermissions.removeValue(forKey: key)
        let verified = await verifyCloudPermissions(bucket: bucket, object: object)
        guard cloudPermissionKey(for: project) == key, session == cloudPermissionsSession else { return }
        projectCloudPermissions[key] = verified
    }
    var vertexConnectionVerified = false
    var vertexConnectionMessage = ""
    var vertexConnectionIssue: UserFacingIssue?
    var openAIKeyMessage = ""
    var openAIKeyStatus = "unchecked"
    var apiKeyCheckFailureMessage: String? = nil
    var apiKeyVerified: Bool? = nil
    /// Non-nil after a quota, billing, or service-level Gemini failure. It
    /// disables every AI action until Retry AI succeeds or the key changes.
    var aiServiceIssue: AIServiceIssue?
    private var vertexProjectRestricted: Bool {
        (settings.vertexConnected && settings.vertexProject.isEmpty) || VertexProjectAvailability.shared.blocks(settings.vertexProject)
    }
    private var developerKeyRequired: Bool {
        activeAIConnection == .developer && !DeveloperKeyVerification.shared.accepts(settings.apiKey)
    }
    var isAIProcessingBlocked: Bool { (developerKeyRequired || vertexProjectRestricted || aiServiceIssue != nil) && readyAIConnections.isEmpty }
    var apiKeyVerificationMessage: String? = nil
    var activeAIConnection: AIConnection { AIConnection(provider: settings.aiProvider, authentication: settings.vertexAuth) }
    private var configuredAIConnections: [AIConnection] {
        DeveloperKeyVerification.shared.accepts(settings.apiKey) ? [.developer] : []
    }
    private var readyAIConnections: [AIConnection] {
        guard !developerKeyRequired else { return [] }
        return configuredAIConnections.filter {
            $0.usable(active: activeAIConnection, restrictedVertexProject: vertexProjectRestricted, activeServiceFailed: aiServiceIssue != nil)
        }
    }
    var geminiReady: Bool { !readyAIConnections.isEmpty && ConnectivityService.shared.available(.gemini) }
    var hasApiKey: Bool { (!developerKeyRequired && !configuredAIConnections.isEmpty) || openAIReady }
    var canUsePersonalGeminiNarration: Bool {
        readyAIConnections.contains { $0.supports(existingBucketVideo: false, narration: true) } && ConnectivityService.shared.available(.gemini)
    }
    var canUseGeminiNarration: Bool {
        canUsePersonalGeminiNarration
    }
    var canUseSelectedGeminiNarration: Bool {
        activeAIConnection != .express && readyAIConnections.contains(activeAIConnection)
            && (activeAIConnection != .googleSignIn || !settings.vertexProject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && ConnectivityService.shared.available(.gemini)
    }
    var sarvamModels = SarvamCatalog.models.map { SarvamModelOption(id: $0, label: SarvamCatalog.modelLabel($0)) }
    var sarvamModelsRefreshing = false
    var sarvamModelStatus = ""
    var sarvamKeyChecking = false
    var sarvamKeyMessage = ""
    func checkSarvamApiKey() {
        guard !busy, !sarvamKeyChecking else { return }
        guard settings.hasSarvamApiKey else { settings.sarvamKeyStatus = "missing"; sarvamKeyMessage = "No API key entered"; return }
        let checkedKey = settings.sarvamApiKey
        sarvamKeyChecking = true; settings.sarvamKeyStatus = "checking"; sarvamKeyMessage = "Checking API key…"
        Task {
            defer { sarvamKeyChecking = false }
            var received = false
            if let data = try? await SarvamSettingsRequest.run("check-sarvam-key", key: checkedKey), checkedKey == settings.sarvamApiKey {
                for line in data.split(separator: 10) {
                    guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], let status = event["sarvamKeyStatus"] as? String else { continue }
                    settings.sarvamKeyStatus = status; sarvamKeyMessage = event["sarvamKeyMessage"] as? String ?? ""; received = true
                }
            }
            if !received && checkedKey == settings.sarvamApiKey { settings.sarvamKeyStatus = "unavailable"; sarvamKeyMessage = "Could not check the key. Check your connection." }
        }
    }
    func refreshSarvamModels() {
        guard !busy, !sarvamModelsRefreshing else { return }
        sarvamModelsRefreshing = true
        Task {
            defer { sarvamModelsRefreshing = false }
            var received = false
            if let data = try? await SarvamSettingsRequest.run("list-sarvam-models") {
                for line in data.split(separator: 10) {
                    guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], let rows = event["sarvamModels"] as? [[String: Any]],
                          let encoded = try? JSONSerialization.data(withJSONObject: rows), let models = try? JSONDecoder().decode([SarvamModelOption].self, from: encoded), !models.isEmpty else { continue }
                    sarvamModels = models; sarvamModelStatus = event["sarvamModelsCached"] as? Bool == true ? "Using saved models" : "Models updated"; received = true
                }
            }
            if !received { sarvamModelStatus = "Using saved models" }
        }
    }
    var narrationMenuSignature: String { "\(projectSpeech.ttsMode)|\(settings.elevenlabsKeyStatus)|\(settings.elevenlabsCredentialRevision)|\(settings.sarvamKeyStatus)|\(settings.sarvamCredentialRevision)|\(narrationReady)" }
    var narrationReady: Bool { speechReady(projectSpeech) }
    func canSelectNarrationEngine(_ engine: String) -> Bool {
        canSelectProvider(engine, task: "tts_audio") &&
            OnlineRequirements.narrationAvailable(engine, canReach: ConnectivityService.shared.available)
    }
    func speechReady(_ settings: StudioSettings) -> Bool {
        guard OnlineRequirements.narrationAvailable(settings.currentNarrationEngine, canReach: ConnectivityService.shared.available) else { return false }
        if settings.ttsMode == "openai" {
            return openAIReady && settings.openAIChoices("tts_audio").contains(settings.openAISpeechModel)
                && OpenAICatalog.bundled?.voices.contains(settings.openAIVoice) == true
        }
        if settings.ttsMode == "elevenlabs" { return !settings.elevenlabsApiKey.isEmpty && settings.elevenlabsKeyStatus != "invalid" && !(settings.elevenlabsSpeech?.voice.isEmpty ?? true) }
        if settings.ttsMode == "sarvam" { return settings.hasSarvamApiKey && settings.sarvamKeyStatus != "invalid" }
        return settings.ttsMode != "gemini" || canUsePersonalGeminiNarration
    }
    var currentNarrationVoice: String { projectSpeech.currentNarrationVoice }
    var currentNarrationVoiceLabel: String { currentNarrationVoice }
    var currentNarrationSummary: String {
        NarrationVoiceFormatting.combinedLabel(voice: currentNarrationVoiceLabel, engine: projectSpeech.currentNarrationEngine)
    }
    var hasValidApiKey: Bool { readyForAI("translate-results", project: selected) }
    func canUseAI(for project: StudioProject?) -> Bool {
        readyForAI("analyze", project: project)
    }
    var canAnalyzeSelectedVideo: Bool { selected?.requiresLocalYouTubePlayback != true && geminiReady }
    func onlineReason(_ command: String, project: StudioProject? = nil, extra: [String] = []) -> String? {
        OnlineRequirements.services(command, project: project ?? selected, settings: settings, extra: extra)
            .compactMap { ConnectivityService.shared.reason($0) }.first
    }
    func requireInternet(_ command: String, project: StudioProject? = nil, extra: [String] = []) -> Bool {
        guard let reason = onlineReason(command, project: project, extra: extra) else { return true }
        present(UserFacingIssue(title: "Internet Connection Required", message: reason), context: command)
        ConnectivityService.shared.check()
        return false
    }
    var isApiKeyInvalid: Bool { configuredAIConnections.isEmpty && apiKeyVerified == false }
    var engineCheckStatus: EngineCheckStatus = .unchecked
    var selected: StudioProject? { projects.first { $0.id == selectedID } }

    func cancelCurrentOperation() {
        guard canCancelCurrentOperation, let process else { return }
        cancellationRequested = true
        message = exportActivity == nil ? "Stopping the current operation…" : "Stopping the export…"
        exportActivity?.cancelling = true
        exportActivity?.status = message
        AccessibilityNotification.Announcement(message).post()
        if let processingCancelFile { try? Data().write(to: processingCancelFile, options: .atomic) }
        process.terminate()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard self?.process === process, process.isRunning else { return }
            Darwin.kill(process.processIdentifier, SIGKILL)
        }
    }

    func isSegmentNarrating(_ segmentID: String) -> Bool {
        isSynthesizingNarration && narratingSegmentID == segmentID
    }

    func isSegmentQueuedForNarration(_ segmentID: String) -> Bool {
        isSynthesizingNarration && narratingSegmentID != segmentID && narratingQueueIDs.contains(segmentID)
    }

    var activeNarrationStatusText: String {
        if let index = narratingSegmentIndex, narratingTotalCount > 0 {
            return "Generating audio for AD segment \(index) of \(narratingTotalCount)…"
        }
        return "Generating narration audio…"
    }

    func dismissError() {
        error = nil
        errorTitle = StudioModel.defaultErrorTitle
    }

    /// Builds the narration status report from the current project so the issues
    /// can be reviewed at any time without regenerating every description.
    func narrationIssueReport(for project: StudioProject) -> NarrationFailureReport {
        var failures: [NarrationFailure] = []
        var ready = 0
        for (index, cue) in project.cues.enumerated() {
            var reasons: [String]
            if SynchronizedAudioStatus.resolve(cue: cue, project: project) == .notGenerated {
                if let error = cue.audioError, !error.isEmpty {
                    reasons = [error]
                } else {
                    reasons = [cue.audio == nil ? "Narration audio has not been generated." : "The generated narration audio file is missing or unavailable."]
                }
            } else {
                reasons = cue.narrationUpdateReasons
            }
            if !reasons.isEmpty {
                failures.append(NarrationFailure(id: index + 1, start: cue.start, end: cue.end,
                                                 duration: cue.end - cue.start, reason: reasons.joined(separator: "\n")))
            } else {
                ready += 1
            }
        }
        let total = project.cues.count
        let detail = total == 0 ? "There are no audio description segments in this project yet." : failures.isEmpty
            ? "All \(total) audio description segments have current narration audio."
            : "\(failures.count) of \(total) description\(total == 1 ? "" : "s") need attention."
        let counts = project.narrationSourceCounts
        var warnings: [String] = []
        if counts.hasMixedSources {
            warnings.append("This project mixes AI-generated narration (\(counts.generated) segments) and imported narration (\(counts.imported) segments).")
        }
        if project.importedNarrationFiles.count > 1 {
            warnings.append("Imported narration comes from \(project.importedNarrationFiles.count) different audio files: \(project.importedNarrationFiles.joined(separator: ", ")).")
        }
        if counts.imported > 0 && counts.generated == 0 && counts.unknown == 0 {
            warnings.append("All narration audio in this project is imported. Generated voice settings do not apply to these segments.")
        }
        if counts.generated > 0 && counts.imported == 0 && counts.unknown == 0 {
            warnings.append("This project uses only AI-generated narration.")
        }
        if counts.unknown > 0 {
            warnings.append("\(counts.unknown) narration segment(s) have no recorded source and are labelled Unknown voice.")
        }
        return NarrationFailureReport(title: "Narration status", detail: detail, generated: ready, failures: failures, warnings: warnings)
    }

    /// Builds a detailed report of narration voice and engine usage across segments.
    func narrationVoiceUsageReport(for project: StudioProject) -> NarrationVoiceReport {
        var narratedEntries: [(index: Int, cue: Segment, engine: String, voice: String, path: String)] = []
        var importedEntries: [NarrationVoiceSegmentEntry] = []
        var generatedCount = 0
        for (index, cue) in project.cues.enumerated() {
            guard let path = cue.audio,
                  let url = project.url(path),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            if cue.audioOrigin == "imported" {
                let source = cue.audioSourceName ?? "Unknown source file"
                importedEntries.append(NarrationVoiceSegmentEntry(
                    id: index + 1, start: cue.start, end: cue.end,
                    duration: max(0, cue.end - cue.start),
                    engine: "imported", engineDisplayName: "Imported audio",
                    voice: source, voiceDisplayName: source, audioFile: path,
                    usesDifferentVoice: false,
                    reason: "Imported audio from \(source). It is not generated narration and does not use a selected voice.",
                    isImported: true))
                continue
            }
            generatedCount += 1
            let engine = cue.resolvedAudioEngine ?? "unknown"
            let voice = cue.resolvedAudioVoice ?? "Unknown voice"
            narratedEntries.append((index: index + 1, cue: cue, engine: engine, voice: voice, path: path))
        }
        if narratedEntries.isEmpty && importedEntries.isEmpty {
            return NarrationVoiceReport(
                title: "Narration voice details",
                detail: "No narration audio has been generated for this project yet.",
                primaryVoiceLabel: nil,
                hasDifferentVoices: false,
                voiceSummaries: [],
                differentSegments: [],
                allSegments: []
            )
        }
        if narratedEntries.isEmpty {
            let files = Set(importedEntries.map(\.voiceDisplayName)).sorted()
            return NarrationVoiceReport(
                title: "Imported narration audio",
                detail: "All narration audio in this project is imported. Generated voice settings do not apply to these segments.",
                primaryVoiceLabel: nil,
                hasDifferentVoices: false,
                voiceSummaries: [],
                differentSegments: [],
                allSegments: importedEntries,
                importedCount: importedEntries.count,
                hasMixedSources: importedEntries.count > 0,
                importedFiles: files
            )
        }
        let primaryEngine: String
        let primaryVoice: String
        if let savedEngine = project.narrationEngine?.trimmingCharacters(in: .whitespacesAndNewlines),
           let savedVoice = project.narrationVoice?.trimmingCharacters(in: .whitespacesAndNewlines),
           !savedEngine.isEmpty, !savedVoice.isEmpty {
            primaryEngine = savedEngine
            primaryVoice = savedVoice
        } else {
            primaryEngine = narratedEntries[0].engine
            primaryVoice = narratedEntries[0].voice
        }
        let primaryLabel = NarrationVoiceFormatting.combinedLabel(voice: primaryVoice, engine: primaryEngine)
        var allSegments: [NarrationVoiceSegmentEntry] = []
        var differentSegments: [NarrationVoiceSegmentEntry] = []
        var grouped: [(engine: String, voice: String, isDifferent: Bool, numbers: [Int])] = []

        for item in narratedEntries {
            let matchesPrimary = NarrationVoiceFormatting.voicesMatch(
                engineA: item.engine, voiceA: item.voice,
                engineB: primaryEngine, voiceB: primaryVoice
            )
            let engineDisplay = NarrationVoiceFormatting.engineDisplayName(item.engine)
            let voiceDisplay = NarrationVoiceFormatting.voiceDisplayName(item.voice)
            let reason = matchesPrimary
                ? "Uses primary voice \(voiceDisplay) (\(engineDisplay))"
                : "Different voice: uses \(voiceDisplay) (\(engineDisplay)) instead of \(primaryLabel)"
            let entry = NarrationVoiceSegmentEntry(
                id: item.index,
                start: item.cue.start,
                end: item.cue.end,
                duration: max(0, item.cue.end - item.cue.start),
                engine: item.engine,
                engineDisplayName: engineDisplay,
                voice: item.voice,
                voiceDisplayName: voiceDisplay,
                audioFile: item.path,
                usesDifferentVoice: !matchesPrimary,
                reason: reason
            )
            allSegments.append(entry)
            if !matchesPrimary {
                differentSegments.append(entry)
            }
            if let existingIndex = grouped.firstIndex(where: {
                NarrationVoiceFormatting.voicesMatch(engineA: $0.engine, voiceA: $0.voice, engineB: item.engine, voiceB: item.voice)
            }) {
                grouped[existingIndex].numbers.append(item.index)
            } else {
                grouped.append((engine: item.engine, voice: item.voice, isDifferent: !matchesPrimary, numbers: [item.index]))
            }
        }
        if !grouped.contains(where: {
            NarrationVoiceFormatting.voicesMatch(engineA: $0.engine, voiceA: $0.voice, engineB: primaryEngine, voiceB: primaryVoice)
        }) {
            grouped.insert((engine: primaryEngine, voice: primaryVoice, isDifferent: false, numbers: []), at: 0)
        }
        let summaries = grouped.map { group in
            NarrationVoiceSummary(
                id: "\(group.engine)|\(group.voice)",
                engine: group.engine,
                engineDisplayName: NarrationVoiceFormatting.engineDisplayName(group.engine),
                voice: group.voice,
                voiceDisplayName: NarrationVoiceFormatting.voiceDisplayName(group.voice),
                count: group.numbers.count,
                segmentNumbers: group.numbers,
                isDifferentVoice: group.isDifferent
            )
        }
        allSegments.append(contentsOf: importedEntries)
        let hasDifferent = !differentSegments.isEmpty || summaries.filter { $0.count > 0 }.count > 1
        let activeVoiceCount = summaries.filter { $0.count > 0 }.count
        let hasMixedSources = !importedEntries.isEmpty && generatedCount > 0
        var detail: String
        if hasDifferent {
            let breakdown = summaries.map { "\($0.combinedLabel): \($0.count) segment\($0.count == 1 ? "" : "s")" }.joined(separator: "; ")
            detail = "\(differentSegments.count) of \(generatedCount) generated segment\(generatedCount == 1 ? "" : "s") use a different voice from \(primaryLabel). (\(breakdown))"
        } else {
            detail = "All \(generatedCount) generated audio description segment\(generatedCount == 1 ? "" : "s") use \(primaryLabel)."
        }
        if !importedEntries.isEmpty {
            detail += " \(importedEntries.count) segment\(importedEntries.count == 1 ? "" : "s") use imported audio from \(Set(importedEntries.map(\.voiceDisplayName)).sorted().joined(separator: ", "))."
        }
        return NarrationVoiceReport(
            title: hasDifferent || hasMixedSources ? "Narration sources need review" : "Narration voice details",
            detail: detail,
            primaryVoiceLabel: primaryLabel,
            hasDifferentVoices: hasDifferent || activeVoiceCount > 1,
            voiceSummaries: summaries,
            differentSegments: differentSegments,
            allSegments: allSegments,
            importedCount: importedEntries.count,
            hasMixedSources: hasMixedSources,
            importedFiles: Set(importedEntries.map(\.voiceDisplayName)).sorted()
        )
    }

    func present(_ issue: UserFacingIssue, technicalDetails: String? = nil, context: String = "VidiStudio") {
        errorTitle = issue.title
        error = issue.message(developerMode: settings.developerModeEnabled, technicalDetails: technicalDetails, apiKey: settings.apiKey)
        guard let technicalDetails, !technicalDetails.isEmpty else { return }
        UserFacingIssueReporter.record(technicalDetails, context: context)
        logs.append("\(context): \(technicalDetails)")
        if logs.count > 200 { logs.removeFirst(logs.count - 200) }
    }

    init(persistSelection: Bool = true) {
        self.persistsProjectSelection = persistSelection
        var merged = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(settings))) as? [String: Any] ?? [:]
        var hasSavedCaptionDisplayMode = false
        var legacyApiKey: String?
        if let url = Bundle.main.resourceURL?.appendingPathComponent("Engine/_internal/ai-defaults.json"),
           let data = try? Data(contentsOf: url), let defaults = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["models", "prompts", "apiVersion", "videoProcessing", "legacyPromptDefaults", "openAIModels", "openAISpeechModel", "openAIVoice"] { merged[key] = defaults[key] }
        }
        if let data = try? Data(contentsOf: StudioSettings.url), let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let saved = PromptDefaults.upgrading(stored, defaults: merged)
            hasSavedCaptionDisplayMode = saved["captionDisplayMode"] is String
            legacyApiKey = saved["apiKey"] as? String
            if let savedModels = saved["models"] as? [String: Any] {
                var models = merged["models"] as? [String: Any] ?? [:]
                for (key, value) in savedModels { models[key] = value }
                merged["models"] = models
            }
            if let savedPrompts = saved["prompts"] as? [String: Any] {
                var prompts = merged["prompts"] as? [String: Any] ?? [:]
                for (stage, value) in savedPrompts {
                    guard let overrides = value as? [String: Any] else { continue }
                    var pair = prompts[stage] as? [String: Any] ?? [:]
                    for (key, prompt) in overrides { pair[key] = prompt }
                    prompts[stage] = pair
                }
                merged["prompts"] = prompts
            }
            for (key, value) in saved where key != "models" && key != "prompts" { merged[key] = value }
        }
        var seededCaptionDisplayMode = false
        merged["vertexConnected"] = false
        if ["vertex", "vidi"].contains(merged["aiProvider"] as? String ?? "") { merged["aiProvider"] = "developer" }
        if merged["ttsMode"] as? String == "vidi" { merged["ttsMode"] = "system" }
        if let data = try? JSONSerialization.data(withJSONObject: merged), let decoded = try? JSONDecoder().decode(StudioSettings.self, from: data) {
            settings = decoded
            settings.useOpenAIPreset(decoded.openAIProfile)
        }
        let migratedVideoProcessing = settings.videoProcessing == "standard"
        if migratedVideoProcessing { settings.videoProcessing = "static" }
        var migratedLibrary = false
        if settings.libraryPath == StudioSettings.legacyDefaultLibraryURL.path {
            settings.libraryPath = StudioSettings.defaultLibraryURL.path
            migratedLibrary = true
        }
        if !hasSavedCaptionDisplayMode, SystemCaptionPreferences.prefersSubtitlesAndSDH {
            settings.captionDisplayMode = "transcript"
            seededCaptionDisplayMode = true
        }
        // Azure Voices was removed; its legacy choice falls back to Apple Voices.
        // Older Mac builds also stored Piper voice ids in `systemVoice`, so move
        // those into the Piper selection now that Piper speech is available again.
        var migratedSpeechEngine = false
        if settings.ttsMode == "azure" {
            settings.ttsMode = "system"
            migratedSpeechEngine = true
        }
        if settings.piperVoice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let legacyVoice = settings.systemVoice.trimmingCharacters(in: .whitespacesAndNewlines)
            if StudioSettings.looksLikePiperVoiceIdentifier(legacyVoice) {
                settings.piperVoice = legacyVoice
                settings.systemVoice = ""
                migratedSpeechEngine = true
            }
        }
        let orphanBucket = settings.vertexProject.isEmpty && !settings.vertexBucket.isEmpty
        if orphanBucket { settings.selectVertexProject("") }
        let migratedNarrationPlayback = settings.normalizeNarrationPlayback()
        if settings.youtubeNarration == nil {
            settings.youtubeNarration = NarrationPreferences(settings)
        }
        // One-time migration: move any plaintext key left in config.json into the Keychain,
        // then re-save so the on-disk file no longer contains it.
        var migratedApiKey = false
        if let legacyApiKey, !legacyApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if KeychainStore.containsValue() || KeychainStore.write(legacyApiKey) { migratedApiKey = true }
        }
        let resetDeveloperMode = settings.developerMode && !settings.hasPersonalGeminiKey && !settings.openAIKeyValid
        if resetDeveloperMode { settings.developerMode = false }
        settingsPersistenceEnabled = true
        if resetDeveloperMode || orphanBucket || migratedLibrary || seededCaptionDisplayMode || migratedSpeechEngine || migratedApiKey || migratedVideoProcessing || migratedNarrationPlayback { persistSettings(reloadProjects: false) }
        reload()
        selectedID = UserDefaults.standard.string(forKey: "lastProjectID")
        if persistSelection, activeAIConnection == .googleSignIn, settings.vertexConnected, !settings.vertexProject.isEmpty {
            let project = settings.vertexProject
        }
    }

    func applyExternalSettings(_ updated: StudioSettings) {
        let libraryChanged = settings.libraryPath != updated.libraryPath
        if settings.vertexConnected != updated.vertexConnected || settings.vertexProject != updated.vertexProject || settings.vertexBucket != updated.vertexBucket {
            invalidateCloudPermissions()
        }
        applyingExternalSettings = true
        settings = updated
        settings.normalizeNarrationPlayback()
        applyingExternalSettings = false
        if libraryChanged { reload() }
    }

    private func persistSettings(reloadProjects: Bool) {
        do {
            let directory = StudioSettings.url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(settings).write(to: StudioSettings.url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: StudioSettings.url.path)
            if reloadProjects { reload() }
            NotificationCenter.default.post(
                name: .vidiStudioSettingsDidChange,
                object: self,
                userInfo: ["settings": settings]
            )
        } catch {
            present(.settingsSave, technicalDetails: error.localizedDescription, context: "Save settings")
        }
    }
    func reload() {
        removedProjectFolders = ProjectListVisibility().removedFolders
        let root = ProjectFolderIdentity.normalize(URL(fileURLWithPath: settings.libraryPath))
        let previous = selected?.folder.map { ProjectFolderIdentity.normalize($0) }
        var knownCloudProjects: [URL: StudioProject] = [:]
        for project in projects where project.cloudVideo != nil {
            if let folder = project.folder { knownCloudProjects[ProjectFolderIdentity.normalize(folder)] = project }
        }
        var candidates = knownCloudProjects.mapValues { _ in true }
        let libraryFolders = (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        for folder in libraryFolders {
            let identity = ProjectFolderIdentity.normalize(folder)
            candidates[identity] = candidates[identity] ?? false
        }
        for path in UserDefaults.standard.stringArray(forKey: "recentProjectFolders") ?? [] {
            candidates[ProjectFolderIdentity.normalize(URL(fileURLWithPath: path))] = true
        }
        if let previous {
            candidates[previous] = true
        }

        var loaded: [StudioProject] = []
        var integrity: [String: ProjectIntegrityReport] = [:]
        for (folder, referenced) in candidates {
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory)
            if exists && !isDirectory.boolValue { continue }
            let isOpenProject = folder == previous

            if let project = Self.loadProject(at: folder) {
                loaded.append(project)
                integrity[project.id] = StudioProjectIntegrity.inspect(project)
                continue
            }

            // Keep the recorded object available for an explicitly confirmed deletion.
            if var cloudProject = knownCloudProjects[folder] {
                cloudProject.integrityPlaceholder = true
                loaded.append(cloudProject)
                integrity[cloudProject.id] = StudioProjectIntegrity.inspect(cloudProject)
                continue
            }

            // Keep a damaged entry visible when its manifest is gone and the
            // folder still exists. A missing folder is only kept for the
            // project currently open in an editor, so old recent paths do not
            // turn into permanent ghost entries.
            guard exists || isOpenProject else { continue }
            guard !busy || referenced || isOpenProject else { continue }
            guard (exists ? ProjectIntegrityAuditor.folderLooksLikeProject(folder) : true) else { continue }

            let placeholder = StudioProjectIntegrity.damagedPlaceholder(folder: folder)
            loaded.append(placeholder)
            integrity[placeholder.id] = StudioProjectIntegrity.inspect(placeholder)
        }

        projects = loaded.sorted { $0.updatedAt > $1.updatedAt }
        projectIntegrity = integrity
        // If the selected project turned into a damaged placeholder with a
        // different synthesized ID, keep the editor pointed at the same folder.
        if let previous,
           let selectedID,
           !projects.contains(where: { $0.id == selectedID }),
           let replacement = projects.first(where: { $0.folder?.standardizedFileURL == previous }) {
            self.selectedID = replacement.id
        }
    }

    private static func decodeViewingProject(_ data: Data) throws -> StudioProject {
        guard var json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let records = json["languageResults"] as? [[String: Any]] else {
            return try JSONDecoder().decode(StudioProject.self, from: data)
        }
        let code = json["selectedLanguage"] as? String ?? "auto"
        let selections = (json["activeResultIDs"] as? [String: [String: String]])?[code] ?? [:]
        for field in ["transcript", "transcriptGenerated", "transcriptUndoStack", "transcriptRedoStack", "transcriptAudioSource", "youtubeCaptionSource", "summary", "summaryGenerated", "summaryOrigin", "summaryOriginSource", "summaryOriginOverride", "cues", "descriptionsGenerated", "undoStack", "redoStack", "narrationEngine", "narrationVoice", "descriptionTimingAudit", "importedADTranscript", "importedAudioDescription"] { json.removeValue(forKey: field) }
        for kind in ["transcript", "summary", "descriptions", "adAudio"] {
            let choices = records.filter { ($0["language"] as? String) == code && ($0["kind"] as? String) == kind && ($0["state"] as? String) == "saved" }
            let chosen = choices.first { ($0["id"] as? String) == selections[kind] } ?? choices.max { ($0["createdAt"] as? Double ?? 0) < ($1["createdAt"] as? Double ?? 0) }
            for (key, value) in chosen?["payload"] as? [String: Any] ?? [:] { json[key] = value }
        }
        if json["transcript"] == nil { json["transcript"] = [] as [Any] }
        if json["summary"] == nil { json["summary"] = "" }
        if json["cues"] == nil { json["cues"] = [] as [Any] }
        return try JSONDecoder().decode(StudioProject.self, from: JSONSerialization.data(withJSONObject: json))
    }

    static func loadProject(at folder: URL) -> StudioProject? {
        let folder = ProjectFolderIdentity.normalize(folder)
        let manifest = folder.appendingPathComponent("project.json")
        guard let data = try? Data(contentsOf: manifest), !data.isEmpty,
              var project = try? Self.decodeViewingProject(data) else {
            return nil
        }
        project.folder = folder
        project.integrityPlaceholder = nil
        return project
    }

    func integrityReport(for project: StudioProject) -> ProjectIntegrityReport {
        projectIntegrity[project.id] ?? StudioProjectIntegrity.inspect(project)
    }

    /// Re-audits all projects, upgrading placeholders when their manifest is
    /// restored. Called on app activation and by the project browser's timer.
    func refreshProjectIntegrity() {
        var reports: [String: ProjectIntegrityReport] = [:]
        var shouldReload = false
        for project in projects {
            let report = StudioProjectIntegrity.inspect(project)
            if project.integrityPlaceholder == true,
               !report.manifestUnreadable,
               !report.folderMissing {
                shouldReload = true
            }
            reports[project.id] = report
        }
        projectIntegrity = reports
        if shouldReload { reload() }
    }

    /// Re-audits the project shown in one editor window without touching the
    /// rest of the library.
    @discardableResult
    func refreshProjectIntegrity(for projectID: String) -> ProjectIntegrityReport? {
        guard let project = projects.first(where: { $0.id == projectID }) else { return nil }
        let report = StudioProjectIntegrity.inspect(project)
        if project.integrityPlaceholder == true,
           !report.manifestUnreadable,
           !report.folderMissing {
            let folder = project.folder
            reload()
            if let folder,
               let restored = projects.first(where: { $0.folder?.standardizedFileURL == folder.standardizedFileURL }) {
                selectedID = restored.id
                return projectIntegrity[restored.id]
            }
            return nil
        }
        if projectIntegrity[project.id] != report {
            var reports = projectIntegrity
            reports[project.id] = report
            projectIntegrity = reports
        }
        return report
    }
    var canUploadCloudVideo: Bool { false }

    func showsCloudVideoActions(for project: StudioProject) -> Bool {
        canUploadCloudVideo && project.hasCloudStorageVideo
    }

    func canChangeYouTubePlaybackVideo(_ project: StudioProject) -> Bool {
        guard !busy, project.isYouTubeURLProject, project.integrityPlaceholder != true else { return false }
        let report = integrityReport(for: project)
        return !report.manifestUnreadable && !report.folderMissing
    }

    func canChooseYouTubePlaybackVideo(_ project: StudioProject) -> Bool {
        canChangeYouTubePlaybackVideo(project) && project.originalAudio == nil
    }

    func selectYouTubePlayer(_ project: StudioProject, embedded: Bool) {
        guard canChangeYouTubePlaybackVideo(project), project.canChooseYouTubePlayer,
              (project.youtubePlaybackVideo?.useYouTubePlayer == true) != embedded else { return }
        execute("select-youtube-player", extra: ["--name", embedded ? "youtube" : "local"], project: project)
    }

    func chooseYouTubePlaybackVideo(_ project: StudioProject) {
        guard canChooseYouTubePlaybackVideo(project), let url = pickLocalVideo(),
              let arguments = confirmedYouTubePlaybackVideoArguments(url, project: project) else { return }
        execute("attach-youtube-playback", extra: arguments, project: project)
    }

    func confirmedYouTubePlaybackVideoArguments(_ url: URL, project: StudioProject) -> [String]? {
        guard canChooseYouTubePlaybackVideo(project) else { return nil }
        var arguments = ["--video", url.path]
        if let previous = project.youtubePlaybackVideo {
            guard ImportDecision.show(title: "Replace Local Playback Video?",
                                      message: "Replace \(previous.sourceName) with \(url.lastPathComponent)?") == .proceed else { return nil }
            arguments.append("--replace-existing")
        }
        return arguments
    }

    func removeYouTubePlaybackVideo(_ project: StudioProject) {
        guard canChangeYouTubePlaybackVideo(project), let asset = project.youtubePlaybackVideo,
              confirmDeletion(title: "Remove Local Playback Video?", message: asset.sourceName, actionTitle: "Remove") else { return }
        execute("remove-youtube-playback", project: project)
    }

    func removeYouTubeOriginalAudio(_ project: StudioProject) {
        guard canChangeYouTubePlaybackVideo(project), let asset = project.originalAudio,
              confirmDeletion(title: "Remove Original Audio?", message: asset.sourceName, actionTitle: "Remove") else { return }
        execute("remove-original-audio", project: project)
    }

    private func localVideoPanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = false
        return panel
    }

    func pickLocalVideo() -> URL? {
        let panel = localVideoPanel()
        panel.prompt = "Choose Video"
        return panel.runModal() == .OK ? panel.url : nil
    }

    func pickLocalVideo(attachedTo sheet: NSWindow) async -> URL? {
        let panel = localVideoPanel()
        return await panel.beginSheetModal(for: sheet) == .OK ? panel.url : nil
    }

    func importVideo() {
        guard !busy, let url = pickLocalVideo() else { return }
        importVideo(at: url)
    }

    @discardableResult
    func importVideo(at url: URL, asCloud: Bool = false, openAIImport: LocalVideoFilePolicy.ImportChoice? = nil,
                     smallerAICopy: Bool = false, cloudSizeApproved: Bool = false,
                     projectLocation: URL? = nil, completion: ((StudioProject?) -> Void)? = nil) -> Bool {
        guard !busy else { return false }
        var candidate = url
        let cloudApproved = asCloud && cloudSizeApproved && (try? LocalVideoFilePolicy.size(at: candidate)).map { $0 <= LocalVideoFilePolicy.maximumCloudSizeBytes } == true
        var choice: LocalVideoFilePolicy.ImportChoice = smallerAICopy ? .reduce : cloudApproved ? .cloud : openAIImport ?? videoImportChoice(candidate, asCloud: asCloud)
        while choice == .smaller {
            guard let next = pickLocalVideo() else { return false }
            candidate = next
            choice = videoImportChoice(candidate, asCloud: asCloud)
        }
        guard choice != .cancel else { return false }
        let original = choice == .openAI
        if original && (asCloud || !openAIReady) {
            error = "Verify the OpenAI API key in Settings > AI."
            return false
        }
        let upload = choice == .cloud || (asCloud && choice == .reduce)
        guard !upload || canUploadCloudVideo else {
            errorTitle = "Cloud Storage Unavailable"
            error = "Sign in to Google and choose your Cloud project and bucket in Settings > AI."
            return false
        }
        importingOpenAIOriginal = original
        execute(
            upload ? "cloud-create" : "import-video",
            extra: ["--video", candidate.path, "--library", projectLocation?.path ?? settings.libraryPath] + (choice == .reduce ? ["--smaller-ai-copy"] : original ? ["--openai-original"] : []),
            project: nil
        ) { [self] created in
            importingOpenAIOriginal = false
            completion?(created)
        }
        return true
    }

    private var usesOpenAIForLocalAnalysis: Bool {
        OnlineRequirements.tasks("analyze").allSatisfy { settings.localProvider($0) == "openai" }
    }

    private func attachVideoActionMenu(_ button: NSButton, symbol: String) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let item = menu.addItem(withTitle: button.title, action: #selector(NSButton.performClick(_:)), keyEquivalent: "")
        item.target = button
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.isEnabled = button.isEnabled
        button.image = item.image
        button.imagePosition = .imageLeading
        button.menu = menu
    }

    private func needsGeminiCopy(_ command: String, project: StudioProject, extra: [String]) -> Bool {
        guard OnlineRequirements.videoAICommands.contains(command), !project.isYouTubeURLProject,
              project.cloudVideo == nil, OnlineRequirements.tasks(command, extra: extra).contains(where: {
                  settings.provider($0, project: project) == "gemini-developer"
              }), project.originalExceedsAnalysisCopyLimit else { return false }
        if let copy = project.availableAnalysisCopyURL, let size = try? LocalVideoFilePolicy.size(at: copy),
           size > 0, size <= LocalVideoFilePolicy.maximumSizeBytes { return false }
        return true
    }

    private func largeVideoGenerationChoice(_ tasks: [String]) -> LocalVideoFilePolicy.ImportChoice {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Video Is Too Large for Gemini"
        let available = tasks.allSatisfy { openAIAvailable($0) }
        alert.informativeText = "Create a smaller AI copy for Gemini or switch this project to OpenAI and continue." +
            (available ? "" : "\n\nCheck the OpenAI key, models and connection in Settings > AI.")
        let copy = alert.addButton(withTitle: "Create Smaller AI Copy")
        attachVideoActionMenu(copy, symbol: "film")
        let useOpenAI = alert.addButton(withTitle: "Use OpenAI Instead")
        useOpenAI.isEnabled = available
        attachVideoActionMenu(useOpenAI, symbol: "circle.circle")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        regenerationPromptOpen = true
        defer { regenerationPromptOpen = false }
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .reduce
        case .alertSecondButtonReturn where tasks.allSatisfy({ openAIAvailable($0) }): return .openAI
        default: return .cancel
        }
    }

    func videoImportChoice(_ url: URL, asCloud: Bool) -> LocalVideoFilePolicy.ImportChoice {
        guard LocalVideoFilePolicy.isSupportedVideo(url) else {
            errorTitle = "Unsupported Video File"
            error = "Choose a video that plays on this Mac, such as an MP4 or MOV file."
            return .cancel
        }
        guard let size = try? LocalVideoFilePolicy.size(at: url) else {
            errorTitle = "Video File Unavailable"
            error = "VidiStudio couldn’t open this video. Choose an available video and try again."
            return .cancel
        }
        if size <= LocalVideoFilePolicy.maximumSizeBytes { return .local }
        if !asCloud && usesOpenAIForLocalAnalysis && openAIReady { return .openAI }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Video Is Too Large"
        alert.informativeText = LocalVideoFilePolicy.analysisSizeWarning(size)
        alert.addButton(withTitle: "Choose a Smaller Video")
        alert.addButton(withTitle: "Create Smaller AI Copy")
        if !asCloud {
            let available = openAIReady
            alert.informativeText += available
                ? "\n\nUse OpenAI for this project only. Generate results later."
                : "\n\nVerify the OpenAI API key in Settings > AI."
            let button = alert.addButton(withTitle: "Use OpenAI")
            button.isEnabled = available
            attachVideoActionMenu(button, symbol: "circle.circle")
        }
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .smaller
        case .alertSecondButtonReturn: return .reduce
        case .alertThirdButtonReturn where !asCloud && openAIReady: return .openAI
        default: return .cancel
        }
    }

    @discardableResult
    func importYouTube(at rawURL: String, name: String? = nil, completion: ((StudioProject?) -> Void)? = nil) -> Bool {
        guard !busy else { return false }
        guard validateYouTubeForCreation(rawURL) else { return false }
        Task {
            do {
                guard let id = Self.youtubeVideoID(from: rawURL) else { throw YouTubeFailure("Enter a valid YouTube video link.") }
                let video = try await YouTubeService.shared.video(id)
                openYouTubeVideo(video) { completion?($0) }
            } catch { self.error = error.localizedDescription; completion?(nil) }
        }
        return true
    }
    func validateYouTubeForCreation(_ rawURL: String) -> Bool {
        guard requireInternet("import-youtube") else { return false }
        return true
    }
    func existingProject(forVideoAt url: URL) -> StudioProject? {
        let filename = url.lastPathComponent
        return projects.first {
            !$0.isYouTubeURLProject
                && URL(fileURLWithPath: $0.source).lastPathComponent.caseInsensitiveCompare(filename) == .orderedSame
        }
    }
    func existingProject(forYouTubeURL rawURL: String) -> StudioProject? {
        let candidate = Self.youtubeVideoID(from: rawURL)
        return projects.first { project in
            guard project.isYouTubeURLProject, let existingURL = project.youtubeURL else { return false }
            if let candidate, let existingID = Self.youtubeVideoID(from: existingURL) {
                return candidate == existingID
            }
            return existingURL.trimmingCharacters(in: .whitespacesAndNewlines)
                == rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    static func youtubeVideoID(from rawURL: String) -> String? {
        VidiStudioShareLink.youtubeVideoID(from: rawURL)
    }
    private func projectLocationPanel(startingAt folder: URL) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Project Folder"
        var isDirectory: ObjCBool = false
        panel.directoryURL = FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) && isDirectory.boolValue
            ? folder : folder.deletingLastPathComponent()
        return panel
    }

    func pickProjectLocation(startingAt folder: URL, attachedTo sheet: NSWindow) async -> URL? {
        let panel = projectLocationPanel(startingAt: folder)
        return await panel.beginSheetModal(for: sheet) == .OK ? panel.url?.standardizedFileURL : nil
    }

    func chooseProjectLibrary() {
        guard !busy else { return }
        let panel = projectLocationPanel(startingAt: URL(fileURLWithPath: settings.libraryPath, isDirectory: true))
        panel.message = "Choose the folder where new VidiStudio projects will be created."
        if panel.runModal() == .OK, let url = panel.url {
            settings.libraryPath = url.standardizedFileURL.path
        }
    }
    func chooseFFmpeg() {
        chooseMediaTool(named: "FFmpeg", currentPath: settings.ffmpegPath) {
            settings.ffmpegPath = $0
        }
    }
    func chooseFFprobe() {
        chooseMediaTool(named: "FFprobe", currentPath: settings.ffprobePath) {
            settings.ffprobePath = $0
        }
    }
    func checkEngine() {
        guard !busy else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vidistudio-engine-check-\(UUID().uuidString)")
        let configuration = directory.appendingPathComponent("config.json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(settings).write(to: configuration, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configuration.path)
            execute("doctor", configurationURL: configuration, cleanupURL: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            present(.engineCheck, technicalDetails: error.localizedDescription, context: "Check media tools")
            engineCheckStatus = .failed(UserFacingIssue.engineCheck.message)
        }
    }
    private func chooseMediaTool(named name: String, currentPath: String, assign: (String) -> Void) {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose \(name)"
        panel.message = "Choose the \(name) executable. Leave this setting empty to use the copy bundled with VidiStudio."
        if !currentPath.isEmpty {
            let current = URL(fileURLWithPath: currentPath)
            panel.directoryURL = current.deletingLastPathComponent()
        } else if FileManager.default.fileExists(atPath: "/opt/homebrew/bin") {
            panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true)
        }
        if panel.runModal() == .OK, let url = panel.url {
            guard FileManager.default.isExecutableFile(atPath: url.path) else {
                errorTitle = "Choose a Different File"
                error = "The selected item cannot be used. Choose the \(name) application or leave this setting empty to use VidiStudio’s included copy."
                return
            }
            assign(url.standardizedFileURL.path)
        }
    }
    func cloudAction(_ action: String, project: StudioProject) {
        guard !busy, showsCloudVideoActions(for: project) else { return }
        switch action {
        case "cloud-open":
            if let url = project.cloudConsoleURL { NSWorkspace.shared.open(url) }
        case "cloud-upload":
            guard project.originalCloudVideo != nil, project.cloudVideo == nil, confirmDeletion(title: "Upload video to Cloud Storage?", message: settings.vertexBucket, actionTitle: "Upload") else { return }
            execute(action, project: project)
        case "cloud-remove":
            guard cloudPermissions(for: project)?.delete == true,
                  confirmDeletion(title: "Remove cloud video?", message: "The verified local video will be kept.", actionTitle: "Remove") else { return }
            execute(action, project: project)
        case "cloud-rename":
            guard cloudPermissions(for: project)?.rename == true, let object = project.cloudVideo?["object"] else { return }
            let alert = NSAlert()
            alert.messageText = "Rename Cloud Video"
            let field = NSTextField(string: (object as NSString).lastPathComponent)
            field.frame.size = NSSize(width: 320, height: 26)
            field.setAccessibilityLabel("Video filename")
            alert.accessoryView = field
            alert.addButton(withTitle: "Rename")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            if alert.runModal() == .alertFirstButtonReturn { execute(action, extra: ["--name",field.stringValue], project: project) }
        default: break
        }
    }

    func trashProject(_ project: StudioProject, completion: (() -> Void)? = nil) {
        guard !busy, project.folder != nil else { return }
        if project.ownsCloudVideo, let cloud = project.cloudVideo {
            guard let cloudProject = cloud["project"], let bucket = cloud["bucket"],
                  let object = cloud["object"], let generation = cloud["generation"] else {
                present(.projectDelete, context: "Missing cloud video reference")
                return
            }
            execute("cloud-delete-project-video", extra: [
                "--cloud-owner", project.id, "--source-project", cloudProject, "--source-bucket", bucket,
                "--name", object, "--source-generation", generation
            ], project: project) { deleted in
                guard deleted != nil else { return }
                self.trashLocalProject(project, completion: completion)
            }
            return
        }
        trashLocalProject(project, completion: completion)
    }

    private func trashLocalProject(_ project: StudioProject, completion: (() -> Void)?) {
        guard !busy, let folder = project.folder else { return }
        guard FileManager.default.fileExists(atPath: folder.path) else {
            forgetProject(project)
            NotificationCenter.default.post(name: .vidiStudioProjectDeleted, object: self, userInfo: ["projectID": project.id])
            completion?()
            return
        }
        if let current = Self.loadProject(at: folder), current.id != project.id || current.ownsCloudVideo {
            present(.projectDelete, context: "Project changed after cloud video deletion")
            return
        }
        busy = true
        message = "Moving project to Bin…"
        let activity = DeletionActivityRegistry.shared.begin(title: message, projectName: project.name)
        Task {
            do {
                try await Task.detached { try FileManager.default.trashItem(at: folder, resultingItemURL: nil) }.value
                forgetProject(project)
                reload()
                busy = false
                message = "Project moved to Bin"
                DeletionActivityRegistry.shared.finish(activity)
                NotificationCenter.default.post(name: .vidiStudioProjectDeleted, object: self, userInfo: ["projectID": project.id])
                completion?()
            } catch {
                busy = false
                DeletionActivityRegistry.shared.finish(activity)
                message = "Could not move project to Bin"
                present(.projectDelete, technicalDetails: error.localizedDescription, context: "Move project to Bin")
            }
        }
    }

    func projectWasDeleted(_ id: String) {
        if let project = projects.first(where: { $0.id == id }) {
            forgetProject(project)
        }
        if !busy { reload() }
    }

    /// Removes a project entry whose folder no longer exists. There is nothing
    /// to move to the Bin, so this only clears the app's recent/library record.
    func forgetProject(_ project: StudioProject) {
        projects.removeAll { $0.id == project.id }
        var reports = projectIntegrity
        reports[project.id] = nil
        projectIntegrity = reports
        if selectedID == project.id { selectedID = nil }
        if let path = project.folder?.path {
            var recent = UserDefaults.standard.stringArray(forKey: "recentProjectFolders") ?? []
            let previousCount = recent.count
            recent.removeAll { $0 == path }
            if recent.count != previousCount {
                UserDefaults.standard.set(recent, forKey: "recentProjectFolders")
            }
        }
    }

    func canManageProject(_ action: String, project: StudioProject) -> Bool {
        if action == "youtube-open-browser" { return project.youtubeURL.flatMap(Self.youtubeVideoID) != nil }
        guard !busy, let folder = project.folder else { return false }
        switch action {
        case "project-settings", "rename-project":
            let report = integrityReport(for: project)
            return project.integrityPlaceholder != true && !report.manifestUnreadable && !report.folderMissing
        case "trash-project": return canDeleteProjectVideo(project)
        case "show-in-finder": return FileManager.default.fileExists(atPath: folder.path)
        case "open-configuration": return settings.developerModeEnabled && FileManager.default.fileExists(atPath: folder.appendingPathComponent("project.json").path)
        default: return false
        }
    }

    func requestProjectManagement(_ action: String, project: StudioProject) {
        guard canManageProject(action, project: project) else { return }
        projectManagementRequest = ProjectManagementRequest(action: action, project: project)
    }

    func removeProjectFromList(_ project: StudioProject) {
        guard !busy, let folder = project.folder else { return }
        var visibility = ProjectListVisibility()
        visibility.remove(folder)
        removedProjectFolders = visibility.removedFolders
        if selectedID == project.id { selectedID = nil }
    }

    func confirmTrashProject(_ project: StudioProject, completion: (() -> Void)? = nil) {
        guard !busy, project.folder != nil else { return }
        if !canDeleteProjectVideo(project) {
            error = "Google Cloud must confirm permission to delete the project’s video."
            return
        }
        let folderExists = project.folder.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let damaged = project.integrityPlaceholder == true || integrityReport(for: project).isDamaged
        let title: String
        let message: String
        let actionTitle: String
        if !folderExists {
            title = "Remove “\(project.name)” from VidiStudio?"
            message = "The project folder no longer exists, so there are no files to move to the Bin. This removes the missing project entry from VidiStudio."
            actionTitle = "Remove Project"
        } else if damaged {
            title = "Delete damaged project “\(project.name)”?"
            message = "This project is marked as damaged. The complete project folder, including any remaining transcript, description, narration, and export files, will be moved to the Bin. You can restore it until the Bin is emptied."
            actionTitle = "Move to Bin"
        } else {
            title = "Move “\(project.name)” to the Bin?"
            message = "The complete project folder, including its source video or YouTube link, generated content, narration, and exports, will be moved to the Bin. You can restore it until the Bin is emptied."
            actionTitle = "Move to Bin"
        }
        guard confirmDeletion(title: title, message: message + (project.ownsCloudVideo ? " The project-owned video will also be deleted from Google Cloud Storage."
            : project.referencesCloudVideo ? " The original Cloud Storage video will remain in its bucket." : ""), actionTitle: actionTitle) else { return }
        trashProject(project, completion: completion)
    }
    func deleteGeneratedContent(_ project: StudioProject, components: Set<GeneratedContentComponent>) {
        guard !busy, !components.isEmpty else { return }
        selectedID = project.id
        let arguments = components.sorted { $0.rawValue < $1.rawValue }.flatMap { ["--component", $0.rawValue] }
        execute("delete-generated", extra: arguments, project: project)
    }
    func confirmDeleteGeneratedContent(_ project: StudioProject, component: GeneratedContentComponent) {
        _ = confirmDeleteGeneratedContent(project, components: [component])
    }
    @discardableResult
    func confirmDeleteGeneratedContent(_ project: StudioProject, components: Set<GeneratedContentComponent>) -> Bool {
        guard !busy else { return false }
        languageDeletionComponent = components.count == 1 ? components.first : nil
        languageDeletionProject = project
        return false
    }

    func confirmDeleteExport(_ project: StudioProject, path: String) {
        guard !busy, project.exports.contains(path) else { return }
        let name = URL(fileURLWithPath: path).lastPathComponent
        guard confirmDeletion(
            title: "Delete “\(name)”?",
            message: "The export will be permanently removed from the project to free storage. This cannot be undone.",
            actionTitle: "Delete Export"
        ) else { return }
        deleteExport(project, path: path)
    }
    func deleteExport(_ project: StudioProject, path: String) {
        guard !busy, project.exports.contains(path) else { return }
        selectedID = project.id
        execute("delete-export", extra: ["--name", path], project: project)
    }
    func confirmDeleteSegmentAudio(_ project: StudioProject, cue: Segment, beforeDelete: () -> Void) {
        guard !busy, cue.audio != nil else { return }
        guard confirmDeletion(
            title: "Delete audio for this description?",
            message: "Only the generated narration audio will be deleted. The description text and timing will remain unchanged. This cannot be undone.",
            actionTitle: "Delete Segment Audio"
        ) else { return }
        beforeDelete()
        NotificationCenter.default.post(
            name: .vidiStudioNarrationAudioWillDelete,
            object: self,
            userInfo: ["projectID": project.id]
        )
        selectedID = project.id
        execute("delete-segment-audio", extra: ["--segment", cue.id], project: project)
    }
    func confirmDeleteSegment(_ project: StudioProject, cue: Segment, beforeDelete: () -> Void) {
        _ = confirmDeleteSegments(
            project,
            transcriptIDs: [],
            descriptionIDs: [cue.id],
            beforeDelete: beforeDelete
        )
    }
    @discardableResult
    func confirmDeleteSegments(
        _ project: StudioProject,
        transcriptIDs: Set<String>,
        descriptionIDs: Set<String>,
        beforeDelete: () -> Void
    ) -> Bool {
        let transcriptToDelete = project.transcript.filter { transcriptIDs.contains($0.id) }
        let descriptionsToDelete = project.cues.filter { descriptionIDs.contains($0.id) }
        let count = transcriptToDelete.count + descriptionsToDelete.count
        guard !busy, count > 0 else { return false }
        let title: String
        let message: String
        let actionTitle: String
        if count == 1, transcriptToDelete.count == 1 {
            title = "Delete this transcript segment?"
            message = "The transcript text and timing will be permanently removed. This cannot be undone."
            actionTitle = "Delete Segment"
        } else if count == 1 {
            title = "Delete this Audio Description segment?"
            message = "The description text, timing, and its generated narration audio will be permanently removed. This cannot be undone."
            actionTitle = "Delete Segment"
        } else {
            title = "Delete \(count) selected segments?"
            let transcriptSummary = transcriptToDelete.isEmpty ? nil : "\(transcriptToDelete.count) transcript"
            let descriptionSummary = descriptionsToDelete.isEmpty ? nil : "\(descriptionsToDelete.count) Audio Description"
            let summary = [transcriptSummary, descriptionSummary].compactMap { $0 }.joined(separator: " and ")
            message = "This permanently removes \(summary) segments, including generated narration audio belonging to the selected descriptions. This cannot be undone."
            actionTitle = "Delete Selected"
        }
        guard confirmDeletion(
            title: title,
            message: message,
            actionTitle: actionTitle
        ) else { return false }
        beforeDelete()
        if descriptionsToDelete.contains(where: { $0.audio != nil }) {
            NotificationCenter.default.post(
                name: .vidiStudioNarrationAudioWillDelete,
                object: self,
                userInfo: ["projectID": project.id]
            )
        }
        selectedID = project.id
        saveSegments(
            project.transcript.filter { !transcriptIDs.contains($0.id) },
            cues: project.cues.filter { !descriptionIDs.contains($0.id) }
        )
        return true
    }
    private func confirmDeletion(title: String, message: String, actionTitle: String) -> Bool {
        DeletionConfirmation.ask(title, message: message, action: actionTitle)
    }
    func prepareProjectForEditor(_ project: StudioProject, fromGallery: Bool = false) -> StudioProject? {
        guard !busy else { return nil }
        refreshProjectIntegrity(for: project.id)
        let current = projects.first {
            $0.id == project.id || (project.folder != nil && $0.folder == project.folder)
        } ?? project
        if current.requiresLocalYouTubePlayback && !fromGallery {
            errorTitle = "Video Unavailable"
            error = YouTubeVideo.privateVideoMessage
            return nil
        }
        if current.requiresLocalYouTubePlayback && !confirmPrivateYouTubeOpen() { return nil }
        ProjectOpenHistory.record(current)
        selectedID = current.id
        return current
    }

    @discardableResult
    func openProject() -> StudioProject? {
        guard !busy else { return nil }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = "Choose a VidiStudio folder containing project.json."
        if panel.runModal() == .OK, let chosenFolder = panel.url {
            let folder = ProjectFolderIdentity.normalize(chosenFolder)
            do {
                var p = try Self.decodeViewingProject(Data(contentsOf: folder.appendingPathComponent("project.json")))
                p.folder = folder
                var visibility = ProjectListVisibility()
                visibility.restore(folder)
                removedProjectFolders = visibility.removedFolders
                rememberProjectFolder(folder)
                projects.removeAll { $0.id == p.id }; projects.insert(p, at: 0); selectedID = p.id
                refreshProjectIntegrity(for: p.id)
                return p
            } catch {
                present(.projectOpen, technicalDetails: error.localizedDescription, context: "Open project")
            }
        }
        return nil
    }

    private func rememberProjectFolder(_ folder: URL) {
        var recent = UserDefaults.standard.stringArray(forKey: "recentProjectFolders") ?? []
        recent.removeAll { ProjectFolderIdentity.normalize(URL(fileURLWithPath: $0)) == folder }
        recent.insert(folder.path, at: 0)
        UserDefaults.standard.set(Array(recent.prefix(50)), forKey: "recentProjectFolders")
    }
    private func acceptGeminiCatalog(_ rawModels: [[String: Any]], event: [String: Any], checkedKey: String, keyRevision: UUID) {
        availableGeminiModels = rawModels.compactMap(GeminiModelOption.init(dictionary:))
        geminiModelsLoaded = true
        chooseAvailableGeminiModels()
        DeveloperKeyVerification.shared.accept(checkedKey, revision: keyRevision)
        apiKeyVerified = true
        apiKeyCheckFailureMessage = nil
        aiServiceIssue = nil
        if let plan = event["plan"] as? String {
            settings.geminiPlan = plan
        }
        let planName = (event["plan"] as? String ?? settings.geminiPlan) == "paid" ? "Paid Plan" : "Free Plan"
        apiKeyVerificationMessage = "The entered Gemini API key is valid. \(availableGeminiModels.count) models available (\(planName))."
    }

    // Only the app's library model starts these checks. Each editor can still run its own jobs.
    func refreshProviderCatalogsOnLaunch() {
        if settings.hasPersonalGeminiKey { scheduleCatalogRefresh(.gemini, verification: .shared) }
        if !settings.openAIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            scheduleCatalogRefresh(.openai, verification: .openAI)
        }
    }

    private func scheduleCatalogRefresh(_ service: OnlineService, verification: DeveloperKeyVerification) {
        let revision = verification.revision
        Task { @MainActor in
            // An offline launch waits for the first connection. Key edits or a manual check cancel this wait.
            let network = ConnectivityService.shared
            for await ready in Observations({ verification.revision != revision || network.available(service) }) {
                if ready { break }
            }
            guard revision == verification.revision else { return }
            let gemini = service == .gemini
            let key = gemini ? settings.apiKey : settings.openAIKey
            guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if gemini { refreshingGeminiCatalog = true }
            else {
                openAIKeyStatus = "checking"
                openAIKeyMessage = "Checking OpenAI API key…"
            }
            defer { if gemini { refreshingGeminiCatalog = false } }
            let output = await Self.launchCatalogRequest(gemini: gemini, key: key)
            guard verification.revision == revision, key == (gemini ? settings.apiKey : settings.openAIKey) else { return }
            let result = output.split(separator: 10).compactMap {
                try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]
            }.last { $0["keyStatus"] != nil }
            if !gemini {
                if let result { handleOpenAIKeyResult(result, key: key, revision: revision) }
                else {
                    openAIKeyStatus = "unavailable"
                    openAIKeyMessage = "OpenAI model refresh incomplete. Try again."
                }
            } else if let result, result["keyStatus"] as? String == "invalid" {
                verification.invalidate()
                availableGeminiModels = []
                geminiModelsLoaded = false
                apiKeyVerified = false
                apiKeyVerificationMessage = result["validationMessage"] as? String
                apiKeyCheckFailureMessage = nil
            } else if let result, result["keyValid"] as? Bool == true,
                      let rows = result["models"] as? [[String: Any]], !rows.isEmpty {
                acceptGeminiCatalog(rows, event: result, checkedKey: key, keyRevision: revision)
            } else {
                apiKeyCheckFailureMessage = "Gemini model refresh incomplete. Try again."
            }
        }
    }

    // Do not take the foreground engine slot, change the project selection or let plan detection
    // rewrite the user's config file. Pass only the requested provider's credential to this child.
    private nonisolated static func launchCatalogRequest(gemini: Bool, key: String) async -> Data {
        await Task.detached(priority: .utility) {
            guard let engine = Bundle.main.resourceURL?.appendingPathComponent("Engine/vidistudio-engine") else { return Data() }
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
            defer { try? FileManager.default.removeItem(at: scratch) }
            let process = Process(), output = Pipe()
            process.executableURL = engine
            process.arguments = [gemini ? "check-api-key" : "check-openai-key"]
            var environment = ProcessInfo.processInfo.environment
            for name in ["VIDISTUDIO_API_KEY", "VIDISTUDIO_OPENAI_API_KEY", "VIDISTUDIO_VERTEX_KEY",
                         "VIDISTUDIO_USE_GOOGLE_CLOUD_ANALYSIS", "VIDISTUDIO_SARVAM_API_KEY",
                         "VIDISTUDIO_ELEVENLABS_API_KEY", "GOOGLE_API_KEY", "GEMINI_API_KEY", "OPENAI_API_KEY"] {
                environment.removeValue(forKey: name)
            }
            environment["VIDISTUDIO_CONFIG"] = scratch.path
            environment[gemini ? "VIDISTUDIO_API_KEY" : "VIDISTUDIO_OPENAI_API_KEY"] = key
            process.environment = environment
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return Data() }
            let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: watchdog)
            defer { watchdog.cancel() }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? data : Data()
        }.value
    }

    func loadGeminiModels() {
        guard settings.aiProvider != "vertex" else { return }
        guard !busy else { return }
        DeveloperKeyVerification.shared.invalidate()
        geminiModelsLoaded = false
        guard settings.hasApiKey else {
            apiKeyVerified = nil
            apiKeyVerificationMessage = nil
            apiKeyCheckFailureMessage = nil
            return
        }
        guard requireInternet("check-api-key") else {
            apiKeyCheckFailureMessage = "The key could not be checked because Gemini is unavailable. Reconnect and try again."
            return
        }
        apiKeyCheckFailureMessage = nil
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vidistudio-models-\(UUID().uuidString)")
        let configuration = directory.appendingPathComponent("config.json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let configData = try JSONEncoder().encode(settings)
            try configData.write(to: configuration, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configuration.path)
            apiKeyVerificationMessage = nil
            execute("check-api-key", configurationURL: configuration, cleanupURL: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            apiKeyVerificationMessage = error.localizedDescription
            let issue = UserFacingIssue.forEngine(command: "check-api-key", technicalDetails: error.localizedDescription)
            present(issue, technicalDetails: error.localizedDescription, context: "Load Gemini models")
        }
    }
    func checkGeminiApiKey() {
        loadGeminiModels()
    }
    func retryAIConnection() {
        if activeAIConnection == .developer { checkGeminiApiKey() }
        else { execute("vertex-check") }
    }
    func setDeveloperApiKey(_ value: String) {
        guard value != settings.apiKey else { return }
        DeveloperKeyVerification.shared.invalidate()
        settings.apiKey = value
        if !settings.hasPersonalGeminiKey && !settings.openAIKeyValid { settings.developerMode = false }
        aiServiceIssue = nil
        apiKeyVerified = nil
        apiKeyVerificationMessage = nil
        apiKeyCheckFailureMessage = nil
        availableGeminiModels = []
        geminiModelsLoaded = false
    }

    func deleteGeminiApiKey() {
        guard settings.hasApiKey, !busy else { return }
        setDeveloperApiKey("")
        KeychainStore.delete()
        aiServiceIssue = nil
        apiKeyVerified = nil
        apiKeyVerificationMessage = nil
        availableGeminiModels = []
        geminiModelsLoaded = false
        settings.geminiPlan = "free"
        chooseAvailableGeminiModels()
        persistSettings(reloadProjects: false)
    }
    func geminiModels(for stage: String) -> [GeminiModelOption] {
        guard let policy = VertexModelPolicy.bundled else { return [] }
        let capability = policy.stages[stage] ?? "multimodal"
        let allowed = (policy.preferred[capability] ?? []).filter { !VertexModelPolicy.isRollingAlias($0) }
        guard geminiModelsLoaded else { return allowed.map { GeminiModelOption(name: $0) } }
        let preferred = allowed.compactMap { name in availableGeminiModels.first { $0.name == name } }
        return preferred + availableGeminiModels.filter {
            $0.capability == capability && !allowed.contains($0.name) && !VertexModelPolicy.isRollingAlias($0.name)
        }
    }

    private func chooseAvailableGeminiModels() {
        // A saved model change can change cost. Only seed absent task settings.
        for row in (VertexModelPolicy.bundled?.projectModelGroups ?? []).filter({ !$0.signInOnly }).flatMap(\.rows) {
            guard settings.models[row.id]?.isEmpty != false else { continue }
            let inherited = settings.models[row.fallback ?? row.stage]
            settings.models[row.id] = inherited ?? geminiModels(for: row.stage).first?.name
        }
    }
    @ObservationIgnored private var regenerationPromptOpen = false

    private func confirmRegeneration(_ command: String, project: StudioProject, extra: [String]) -> Bool {
        let action: String
        let message: String
        if command == "regenerate-ai-copy" {
            let savedProject = project.folder.flatMap(Self.loadProject(at:)) ?? project
            guard project.analysisCopy != nil || savedProject.analysisCopy != nil else { return true }
            action = "Regenerate Smaller AI Copy"
            message = "The new copy will replace the current AI copy after it is saved."
        } else {
            guard let kind = StudioProject.generationResultKind(command) else { return true }
            let language = extra.firstIndex(of: "--language").flatMap {
                extra.indices.contains($0 + 1) ? extra[$0 + 1] : nil
            } ?? project.operationLanguage(command)
            let savedProject = project.folder.flatMap(Self.loadProject(at:)) ?? project
            guard savedProject.hasSavedGenerationResult(command, language: language) else { return true }
            let name = kind == "descriptions" ? "Audio Descriptions" : kind.capitalized
            action = "Regenerate " + name
            message = "This creates a new version in “\(project.name)”. Your saved versions will remain available."
        }
        let title = action + "?"
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        let cancel = alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: action).keyEquivalent = ""
        cancel.keyEquivalent = "\u{1b}"
        alert.layout()
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        alert.window.initialFirstResponder = cancel

        regenerationPromptOpen = true
        let announcement = Timer(timeInterval: 0.15, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard alert.window.isVisible, alert.window.isKeyWindow else { return }
                NSAccessibility.post(element: alert.window, notification: .announcementRequested, userInfo: [
                    .announcement: "\(title) \(message)",
                    .priority: NSAccessibilityPriorityLevel.high.rawValue
                ])
            }
        }
        RunLoop.main.add(announcement, forMode: .modalPanel)
        defer {
            announcement.invalidate()
            regenerationPromptOpen = false
        }
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func confirmNarrationVoiceChange(_ command: String, extra: [String], project: StudioProject) -> Bool {
        guard command == "synthesize-tts" else { return true }
        var current = project
        if let folder = project.folder {
            do {
                current = try Self.decodeViewingProject(Data(contentsOf: folder.appendingPathComponent("project.json")))
                current.folder = folder
            } catch {
                present(.projectRead, technicalDetails: error.localizedDescription, context: "Check existing project narration")
                return false
            }
        }
        if extra.contains("--regenerate-all") {
            pendingVoiceMismatchReview = false
            guard current.hasNarrationAudio else { return true }
            let alert = NSAlert()
            alert.messageText = "Regenerate all AD audio in “\(current.name)”?"
            alert.informativeText = "A new narration alternative will be created using \(currentNarrationSummary). Existing narration stays available. Review the result afterward to keep both, replace the selected result, or discard the new result."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Regenerate All AD Audio")
            return alert.runModal() == .alertSecondButtonReturn
        }
        let narratedCues = current.cues.filter { cue in
            if let path = cue.audio, let url = current.url(path), FileManager.default.fileExists(atPath: url.path) {
                return true
            }
            return cue.audio != nil || cue.resolvedAudioVoice != nil
        }
        guard !narratedCues.isEmpty else {
            pendingVoiceMismatchReview = false
            return true
        }
        let targetSegmentID: String? = {
            guard let idx = extra.firstIndex(of: "--segment"), extra.indices.contains(idx + 1) else { return nil }
            return extra[idx + 1]
        }()
        let targetSegment = targetSegmentID.flatMap { id in current.cues.first(where: { $0.id == id }) }
        let selectedEngine = projectSpeech.currentNarrationEngine
        let selectedVoice = currentNarrationVoice
        var existingLabels: [String] = []
        var hasDifferentVoice = false
        for cue in narratedCues {
            let cueEngine = cue.resolvedAudioEngine ?? current.narrationEngine ?? "system"
            let cueVoice = cue.resolvedAudioVoice ?? current.narrationVoice ?? "System default"
            let label = NarrationVoiceFormatting.combinedLabel(voice: cueVoice, engine: cueEngine)
            if !existingLabels.contains(label) {
                existingLabels.append(label)
            }
            if !NarrationVoiceFormatting.voicesMatch(engineA: cueEngine, voiceA: cueVoice, engineB: selectedEngine, voiceB: selectedVoice) {
                hasDifferentVoice = true
            }
        }
        if let pEngine = current.narrationEngine, let pVoice = current.narrationVoice,
           !pEngine.isEmpty, !pVoice.isEmpty,
           !NarrationVoiceFormatting.voicesMatch(engineA: pEngine, voiceA: pVoice, engineB: selectedEngine, voiceB: selectedVoice) {
            hasDifferentVoice = true
            let label = NarrationVoiceFormatting.combinedLabel(voice: pVoice, engine: pEngine)
            if !existingLabels.contains(label) {
                existingLabels.insert(label, at: 0)
            }
        }
        guard hasDifferentVoice else {
            pendingVoiceMismatchReview = false
            return true
        }
        let alert = NSAlert()
        if let targetSegment {
            alert.messageText = targetSegment.audio == nil
                ? "Generate segment narration with a different voice in “\(current.name)”?"
                : "Regenerate segment narration with a different voice in “\(current.name)”?"
            alert.informativeText = "This project already contains narration generated using \(existingLabels.joined(separator: ", ")). You have selected \(currentNarrationSummary). Proceeding will generate narration for this AD segment with the new voice, so the voices in the project will differ and be detailed in Overview. Do you want to proceed?"
        } else {
            alert.messageText = "Generate narration with a different voice in “\(current.name)”?"
            alert.informativeText = "This project already contains narration generated using \(existingLabels.joined(separator: ", ")). You have selected \(currentNarrationSummary). Proceeding will result in different narration voices across the project, which will be detailed in Overview. Do you want to proceed with generating narration?"
        }
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Proceed")
        let confirmed = alert.runModal() == .alertSecondButtonReturn
        pendingVoiceMismatchReview = confirmed
        return confirmed
    }

    private func requireCompleteNarrationForExport(project: StudioProject) -> Bool {
        var current = project
        do {
            guard let folder = project.folder else { return false }
            current = try Self.decodeViewingProject(Data(contentsOf: folder.appendingPathComponent("project.json")))
            current.folder = folder
        } catch {
            present(.exportPreparation, technicalDetails: error.localizedDescription, context: "Prepare export")
            return false
        }
        guard current.hasCompleteExportNarration() else {
            errorTitle = "Narration Isn’t Ready to Export"
            error = "Generate current narration for every AD segment before exporting. Check that each segment fits within the video."
            return false
        }
        return true
    }

    @discardableResult
    func authorizeAIConnection(for command: String, project: StudioProject?, extra: [String] = []) -> Bool {
        if project?.requiresLocalYouTubePlayback == true, OnlineRequirements.privateYouTubeAnalysisCommands.contains(command) {
            present(UserFacingIssue(title: "AI Analysis Unavailable", message: YouTubeVideo.privateAnalysisMessage), context: command)
            return false
        }
        if OnlineRequirements.narrationCommands.contains(command) {
            let speech = project == nil ? voiceSettings : settings.narration(forYouTube: project?.isYouTubeURLProject == true)
            guard speechReady(speech) else {
                present(UserFacingIssue(title: "Narration Unavailable", message: "Check the selected voice and provider in Settings."), context: command)
                return false
            }
            return true
        }
        if !OnlineRequirements.tasks(command, extra: extra).isEmpty {
            guard readyForAI(command, project: project, extra: extra) else {
                present(UserFacingIssue(title: "AI Connection Required", message: "Check the selected providers, models and API keys in Settings > AI."), context: command)
                return false
            }
            return true
        }
        guard OnlineRequirements.requiresAIConnection(command, usesGeminiNarration: false) else { return true }
        let requiresCloudAnalysis = (project?.referencesCloudVideo == true ||
            (project?.cloudVideo?["size"].flatMap { Int64($0) } ?? 0) > LocalVideoFilePolicy.maximumSizeBytes)
            && OnlineRequirements.videoAICommands.contains(command)
        let narration = OnlineRequirements.narrationCommands.contains(command)
        let ready = readyAIConnections.filter {
            $0.supports(existingBucketVideo: requiresCloudAnalysis, narration: narration)
        }
        if ready.contains(activeAIConnection) { return true }
        let fallback = activeAIConnection == .express && ready.contains(.googleSignIn) ? .googleSignIn : ready.first
        guard let connection = fallback else {
            let message = developerKeyRequired ? "Verify the Gemini Developer API key in Settings > AI." : requiresCloudAnalysis ? "Connect Vertex AI with Google sign-in in Settings > AI to analyze this Cloud Storage video."
                : narration ? "Connect Gemini Developer API or sign in to Google for Vertex AI in Settings > AI to generate Gemini narration."
                : aiServiceIssue?.message ?? "Connect an AI provider in Settings > AI."
            present(UserFacingIssue(title: "AI Connection Required", message: message), context: command)
            return false
        }

        let alert = NSAlert()
        alert.messageText = "Switch to \(connection.title)?"
        let projectID = requiresCloudAnalysis ? project?.cloudVideo?["project"] ?? "" : settings.vertexProject
        alert.informativeText = connection == .googleSignIn && !projectID.isEmpty
            ? "VidiStudio will select this connection in Settings > AI and use Cloud project “\(projectID)”."
            : "VidiStudio will select this connection in Settings > AI and continue."
        alert.addButton(withTitle: "Switch and Continue")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, !busy, readyAIConnections.contains(connection) else { return false }
        settings.aiProvider = "developer"
        if connection != .developer { settings.vertexAuth = connection == .express ? "express" : "signin" }
        return true
    }

    func execute(
        _ command: String,
        extra: [String] = [],
        project: StudioProject? = nil,
        configurationURL: URL? = nil,
        cleanupURL: URL? = nil,
        regenerationConfirmed: Bool = false,
        vertexSettingsCheck: Bool = false,
        completion: ((StudioProject?) -> Void)? = nil
    ) {
        guard !busy, !regenerationPromptOpen else { completion?(nil); return }
        let checkingProject = command == "vertex-check" && activeAIConnection == .googleSignIn && settings.canTestVertexConnection ? settings.vertexProject : nil
        var projectCheckID: UUID?
        func reportIssue(_ issue: UserFacingIssue, technicalDetails: String? = nil, context: String) {
            if let project = checkingProject, let id = projectCheckID, UserFacingIssue.disabledVertexAPI(issue.message) != nil {
                VertexProjectAvailability.shared.finish(project, id, enabled: false)
            }
            if vertexSettingsCheck {
                vertexConnectionVerified = false
                vertexConnectionMessage = ""
                vertexConnectionIssue = issue
                if let technicalDetails { UserFacingIssueReporter.record(technicalDetails, context: context) }
            } else {
                present(issue, technicalDetails: technicalDetails, context: context)
            }
        }
        if command == "vertex-check", !settings.canTestVertexConnection { completion?(nil); return }
        if ["vertex-check", "vertex-connect", "vertex-disconnect"].contains(command) {
            vertexConnectionVerified = false
            vertexConnectionMessage = ""
            vertexConnectionIssue = nil
            if command != "vertex-check" { invalidateCloudPermissions() }
        }
        var extra = command == "synthesize-tts" && !extra.contains("--segment") && !extra.contains("--changed") && !extra.contains("--regenerate-all")
            ? extra + ["--regenerate-all"] : extra
        errorTitle = StudioModel.defaultErrorTitle
        if command == "doctor" {
            error = nil
            engineCheckStatus = .checking
        }
        let target = project ?? (["vertex-connect", "vertex-disconnect", "vertex-check", "cloud-import", "cloud-create", "cloud-browse", "cloud-preview", "cloud-list", "cloud-projects", "cloud-object-rename", "cloud-object-delete", "check-sarvam-key", "list-sarvam-models", "import-video", "import-youtube", "doctor", "validate-config", "list-models", "check-api-key", "check-openai-key"].contains(command) ? nil : selected)
        if ["regenerate-ai-copy", "prepare-analysis-video", "check-video-availability"].contains(command),
           target.map({ settings.showsGeminiVideoTools($0) }) != true {
            if let cleanupURL { try? FileManager.default.removeItem(at: cleanupURL) }
            completion?(nil)
            return
        }
        if let target, !regenerationConfirmed, !confirmRegeneration(command, project: target, extra: extra) {
            if let cleanupURL { try? FileManager.default.removeItem(at: cleanupURL) }
            completion?(nil)
            return
        }
        if let target, needsGeminiCopy(command, project: target, extra: extra) {
            let choice = largeVideoGenerationChoice(OnlineRequirements.tasks(command, extra: extra))
            let stop = {
                if let cleanupURL { try? FileManager.default.removeItem(at: cleanupURL) }
                completion?(nil)
            }
            guard choice != .cancel, !busy else { stop(); return }
            let switchProvider = choice == .openAI
            execute(switchProvider ? "set-video-provider" : "regenerate-ai-copy",
                    extra: switchProvider ? ["--project-provider", "openai"] : [], project: target,
                    regenerationConfirmed: true) { [self] updated in
                guard let updated, updated.id == target.id, updated.folder == target.folder,
                      !needsGeminiCopy(command, project: updated, extra: extra),
                      !switchProvider || updated.videoAnalysisProvider == "openai" else { stop(); return }
                execute(command, extra: extra, project: updated, configurationURL: configurationURL,
                        cleanupURL: cleanupURL, regenerationConfirmed: true, completion: completion)
            }
            return
        }
        guard requireInternet(command, project: target, extra: extra) else {
            if let cleanupURL { try? FileManager.default.removeItem(at: cleanupURL) }
            completion?(nil)
            return
        }
        let requiresPlaybackVideo = command == "combine-imported-audio" && !extra.contains("--audio-only")
            || ["export-original-video", "export-final-video", "export-selectable-video", "export-closed-audio-description-video", "export-open-audio-description-video", "export-closed-caption-video", "export-dual-closed-caption-video", "export-open-caption-video", "export-hls"].contains(command)
        if requiresPlaybackVideo, let target, target.isYouTubeURLProject, !target.hasVideoExportSource {
            errorTitle = "Local Playback Video Required"
            error = "Choose a matching local playback video before exporting this project."
            if let cleanupURL { try? FileManager.default.removeItem(at: cleanupURL) }
            completion?(nil)
            return
        }
        guard authorizeAIConnection(for: command, project: target, extra: extra) else {
            if let cleanupURL { try? FileManager.default.removeItem(at: cleanupURL) }
            completion?(nil)
            return
        }
        let vertexVideoTask = target?.isYouTubeURLProject == false && OnlineRequirements.videoAICommands.contains(command)
        if settings.aiProvider == "vertex", settings.vertexAuth == "express", vertexVideoTask {
            let stage = command == "generate-summary" ? "summary" : ["generate-ad-cues", "reanalyze-segment"].contains(command) ? "audio_descriptions" : "youtube_transcript"
            let inlineModel = settings.vertexExpressModels[stage] ?? "gemini-3-flash-preview"
            let limit = inlineModel.hasPrefix("gemini-3") ? 256_000_000 : 15_000_000
            let size = target.flatMap { project in project.folder.flatMap { try? $0.appendingPathComponent(project.analysisCopy?.path ?? project.source).resourceValues(forKeys: [.fileSizeKey]).fileSize } } ?? 0
            if (target?.cloudVideo != nil && target?.analysisCopy == nil) || size > limit {
                let projectID = vertexVideoTask && target?.referencesCloudVideo == true
                    ? target?.cloudVideo?["project"] ?? "" : settings.vertexProject
                guard settings.vertexConnected, !projectID.isEmpty else {
                    error = "Connect Google and choose a Cloud project in Settings > AI for this task."
                    completion?(nil)
                    return
                }
                guard confirmDeletion(title: "Use Google sign-in?", message: "Vertex AI will use project “" + projectID + "”.", actionTitle: "Use Google sign-in") else { completion?(nil); return }
                settings.vertexAuth = "signin"
            }
        }
        if let target, settings.aiProvider == "vertex", vertexVideoTask {
            if settings.vertexAuth == "signin", target.cloudVideo == nil {
                guard settings.vertexConnected else { error = "Sign in with Google in Settings > AI."; return }
                guard confirmDeletion(title: "Upload video to Cloud Storage?", message: settings.vertexBucket, actionTitle: "Upload") else { return }
                execute("cloud-upload", project: target) { updated in
                    guard let updated, updated.cloudVideo != nil else { return }
                    guard self.activeAIConnection == .googleSignIn else {
                        self.errorTitle = "AI Connection Changed"
                        self.error = "Run the analysis again with your selected connection."
                        completion?(nil)
                        return
                    }
                    self.execute(command, extra: extra, project: updated, configurationURL: configurationURL,
                                 cleanupURL: cleanupURL, regenerationConfirmed: true, completion: completion)
                }
                return
            }
        }
        if let target {
            if !extra.contains("--language") { extra += ["--language", target.operationLanguage(command)] }
            let explicitLanguage = extra.firstIndex(of: "--language").flatMap { extra.indices.contains($0 + 1) ? extra[$0 + 1] : nil }
            if (explicitLanguage == nil || explicitLanguage == target.operationLanguage(command)) && !["select-language", "select-section-language", "sync-section-languages", "select-result", "assign-result-language", "assign-result-ai-provider", "review-result", "delete-results", "preview-delete-results", "export-batch"].contains(command) {
                for kind in ["transcript", "summary", "descriptions", "adAudio"] {
                    let rid = target.activeLanguageResultID(kind)
                    if !rid.isEmpty { extra += ["--selected-\(kind == "adAudio" ? "ad-audio" : kind)-id", rid] }
                }
            }
            if let context = sourceResultArguments(command, project: target) { extra += context }
            else { return }
        }
        if let target, ["select-language", "select-section-language", "sync-section-languages", "select-result", "assign-result-language", "review-result"].contains(command) {
            NotificationCenter.default.post(name: .vidiStudioNarrationAudioWillDelete, object: self, userInfo: ["projectID": target.id])
        }
        if let target, !confirmNarrationVoiceChange(command, extra: extra, project: target) { return }
        let webPlaybackNeedsNarration = command == "export-hls"
            && (extra.contains("closed-description") || extra.contains("open-description"))
        if (["export-final-video", "export-selectable-video", "export-closed-audio-description-video", "export-open-audio-description-video", "export-described-audio", "export-audio"].contains(command) || webPlaybackNeedsNarration), let target {
            guard requireCompleteNarrationForExport(project: target) else { return }
        }
        // Confirmation dialogs run their own event loop; recheck after they
        // close so a connection lost during confirmation cannot start work.
        guard requireInternet(command, project: target, extra: extra) else {
            if let cleanupURL { try? FileManager.default.removeItem(at: cleanupURL) }
            completion?(nil)
            return
        }
        guard let engine = Bundle.main.resourceURL?.appendingPathComponent("Engine/vidistudio-engine"), FileManager.default.isExecutableFile(atPath: engine.path) else {
            let issue = UserFacingIssue(
                title: "VidiStudio Needs to Be Reinstalled",
                message: "A required part of VidiStudio is unavailable. Reinstall the application, then try again."
            )
            if command == "doctor" { engineCheckStatus = .failed(issue.message) }
            reportIssue(issue, context: "Missing bundled processing component")
            completion?(nil)
            return
        }
        let requestAIConnection = command == "check-api-key" ? AIConnection.developer : activeAIConnection
        let usesAIConnection = command == "vertex-check" || OnlineRequirements.services(
            command, project: target, settings: settings, extra: extra).contains(.gemini)
        var requestConfiguration = configurationURL
        var requestCleanup = [cleanupURL].compactMap { $0 }
        if requestConfiguration == nil, OnlineRequirements.requiresAIConnection(command, usesGeminiNarration: true) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vidistudio-ai-\(UUID().uuidString)")
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                let config = directory.appendingPathComponent("config.json")
                try JSONEncoder().encode(settings).write(to: config, options: .atomic)
                requestConfiguration = config
                requestCleanup.append(directory)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                for url in requestCleanup { try? FileManager.default.removeItem(at: url) }
                reportIssue(.settingsSave, technicalDetails: error.localizedDescription, context: "Prepare AI request")
                completion?(nil)
                return
            }
        }
        let makingAICopy = extra.contains("--smaller-ai-copy") || command == "regenerate-ai-copy"
        isMakingAICopy = makingAICopy
        let deletionActivity = DeletionActivityRegistry.shared.begin(command: command, projectName: target?.name ?? "Project")
        busy = true
        cancellationRequested = false
        if Self.isExportCommand(command), let target {
            exportActivity = ExportSessionRegistry.shared.begin(
                projectID: target.id, projectName: target.name,
                status: UserFacingProgress.message(for: command), cancel: { [weak self] in
                    self?.cancelCurrentOperation()
                })
        } else {
            exportActivity = nil
        }
        if let target, ["prepare-analysis-video", "check-video-availability"].contains(command) {
            videoPreparationActivity = VideoPreparationActivity(
                projectID: target.id, message: "Checking video availability")
        }
        contentTransferCommand = ["copy-results", "translate-results", "attach-youtube-playback"].contains(command) ? command : nil
        contentTransferProgress = nil
        activeAIProcessing = nil
        processingPlan = Self.analysisSections(for: command, extra: extra)
        processingSection = processingPlan.first ?? Self.initialProcessingSection(for: command)
        announcesGenerationStages = !processingPlan.isEmpty && contentTransferCommand == nil && command != "prepare-analysis-video"
        announcedGenerationStages = GenerationProcessingAnnouncement()
        if command == "synthesize-tts", let target {
            isSynthesizingNarration = true
            narratingTotalCount = target.cues.count
            if let flagIdx = extra.firstIndex(of: "--segment"), extra.indices.contains(flagIdx + 1) {
                let segID = extra[flagIdx + 1]
                narratingQueueIDs = [segID]
                narratingSegmentID = segID
                narratingSegmentIndex = target.cues.firstIndex(where: { $0.id == segID }).map { $0 + 1 }
            } else {
                let changedOnly = extra.contains("--changed")
                let preserveUsable = changedOnly
                let queued = target.cues.enumerated().filter { _, cue in
                    !preserveUsable || SynchronizedAudioStatus.resolve(cue: cue, project: target) != .generated
                }
                narratingQueueIDs = Set(queued.map { $0.element.id })
                narratingSegmentID = queued.first?.element.id
                narratingSegmentIndex = queued.first.map { $0.offset + 1 }
            }
        } else {
            isSynthesizingNarration = false
            narratingSegmentID = nil
            narratingSegmentIndex = nil
            narratingTotalCount = 0
            narratingQueueIDs = []
        }
        var completedExportPath: String?
        var completedExportPaths: [String] = []
        var completionFailed = false
        var exportSummaryMessage: String?
        var importIssue: ImportIssueNotice?
        var completedProjectPath: String?
        progress = 0
        message = makingAICopy ? "Preparing smaller AI copy…" : UserFacingProgress.message(for: command)
        let sarvamKey = settings.sarvamApiKey
        let elevenlabsKey = settings.elevenlabsApiKey
        let apiKey = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let task = Process(); task.executableURL = engine
        let exit = AsyncStream<Void>.makeStream()
        task.terminationHandler = { _ in exit.continuation.finish() }
        let cancelFile = FileManager.default.temporaryDirectory.appendingPathComponent("vidistudio-\(UUID().uuidString).cancel")
        processingCancelFile = cancelFile
        requestCleanup.append(cancelFile)
        task.arguments = [command] + (target?.folder.map { ["--project", $0.path] } ?? []) + extra
        var environment = ProcessInfo.processInfo.environment.merging([
            "VIDISTUDIO_CONFIG": (requestConfiguration ?? StudioSettings.url).path,
            "VIDISTUDIO_PIPER_VOICES": PiperStorage.voicesDirectory.path,
            "VIDISTUDIO_NETWORK_EVENTS": "1",
            "VIDISTUDIO_CANCEL_FILE": cancelFile.path,
            "VIDISTUDIO_YOUTUBE_AVAILABLE": ConnectivityService.shared.available(.youtube) ? "1" : "0",
        ]) { _, new in new }
        environment.removeValue(forKey: "VIDISTUDIO_VERTEX_KEY")
        environment.removeValue(forKey: "VIDISTUDIO_API_KEY")
        let services = OnlineRequirements.services(command, project: target, settings: settings, extra: extra)
        let openAIKey = services.contains(.openai) ? settings.openAIKey : ""
        let openAIRevision = DeveloperKeyVerification.openAI.revision
        for name in ["OPENAI_API_KEY", "VIDISTUDIO_OPENAI_API_KEY", "VIDISTUDIO_SARVAM_API_KEY", "VIDISTUDIO_ELEVENLABS_API_KEY"] {
            environment.removeValue(forKey: name)
        }
        if !openAIKey.isEmpty { environment["VIDISTUDIO_OPENAI_API_KEY"] = openAIKey }
        if services.contains(.gemini) && !apiKey.isEmpty {
            environment["VIDISTUDIO_API_KEY"] = apiKey
        }
        environment.removeValue(forKey: "VIDISTUDIO_USE_GOOGLE_CLOUD_ANALYSIS")
        if services.contains(.sarvam), settings.hasSarvamApiKey { environment["VIDISTUDIO_SARVAM_API_KEY"] = settings.sarvamApiKey }
        environment.removeValue(forKey:"VIDISTUDIO_ELEVENLABS_API_KEY")
        if services.contains(.elevenlabs) { environment["VIDISTUDIO_ELEVENLABS_API_KEY"] = settings.elevenlabsApiKey }
        task.environment = environment
        let output = Pipe(); task.standardOutput = output
        let stderr = Pipe(); task.standardError = stderr
        // Drain stderr independently so verbose native libraries cannot block the engine.
        stderr.fileHandleForReading.readabilityHandler = { handle in _ = handle.availableData }
        process = task
        do { try task.run() } catch {
            stderr.fileHandleForReading.readabilityHandler = nil
            for url in requestCleanup { try? FileManager.default.removeItem(at: url) }
            let detail = error.localizedDescription
            let issue = UserFacingIssue.forEngine(command: command, technicalDetails: detail)
            if command == "doctor" { engineCheckStatus = .failed(issue.message) }
            busy = false
            isMakingAICopy = false
            exportActivity = nil
            processingCancelFile = nil
            cancellationRequested = false
            videoPreparationActivity = nil
            processingSection = nil
            processingPlan = []
            contentTransferCommand = nil
            contentTransferProgress = nil
            isSynthesizingNarration = false
            narratingSegmentID = nil
            narratingSegmentIndex = nil
            narratingTotalCount = 0
            narratingQueueIDs = []
            process = nil
            DeletionActivityRegistry.shared.finish(deletionActivity)
            reportIssue(issue, technicalDetails: detail, context: "Start \(command)")
            completion?(nil)
            return
        }
        showsProcessingCancel = deletionActivity == nil
        let isKeyCheck = command == "check-api-key" || command == "list-models"
        let checkedKey = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyRevision = DeveloperKeyVerification.shared.revision
        var keyCheckGotVerdict = false
        var lastCopyAnnouncement: String?
        let cloudImport = command == "cloud-import" ? CloudImportActivity.shared.begin() : nil
        let connectionWatch = ConnectionRecoveryWatch { [weak self] in self?.cancelCurrentOperation() }
        if let project = checkingProject { projectCheckID = VertexProjectAvailability.shared.begin(project) }
        Task {
            defer {
                if let project = checkingProject, let id = projectCheckID { VertexProjectAvailability.shared.finish(project, id, enabled: nil) }
                connectionWatch.stop()
                DeletionActivityRegistry.shared.finish(deletionActivity)
                CloudImportActivity.shared.finish(cloudImport)
            }
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    guard let data = line.data(using: .utf8), let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    if let target, let provider = event["activeAIProcessingProvider"] as? String {
                        activeAIProcessing = (target.id, provider, event["activeAIProcessingModel"] as? String)
                    }
                    if ["vertex-connect", "vertex-disconnect", "vertex-check"].contains(command),
                       event["networkActive"] == nil, let status = event["message"] as? String {
                        vertexConnectionVerified = command == "vertex-check" && event["vertexModels"] is [[String: Any]] && event["error"] == nil
                        vertexConnectionMessage = vertexConnectionVerified ? "" : status
                        if vertexConnectionVerified, let project = checkingProject, let id = projectCheckID, let models = event["vertexModels"] as? [[String: Any]] {
                            VertexProjectAvailability.shared.finish(project, id, enabled: true, catalog: models.compactMap { $0["name"] as? String })
                        }
                        if vertexConnectionVerified, activeAIConnection == requestAIConnection { aiServiceIssue = nil }
                    }
                    if let buckets = event["cloudBuckets"] as? [String] { cloudBuckets = buckets }
                    if let rows = event["cloudProjects"], let data = try? JSONSerialization.data(withJSONObject: rows),
                       let projects = try? JSONDecoder().decode([CloudProjectChoice].self, from: data) { cloudProjects = projects }
                    if let rows = event["cloudFiles"], let data = try? JSONSerialization.data(withJSONObject: rows),
                       let files = try? JSONDecoder().decode([StorageFileChoice].self, from: data) { cloudFiles = files }
                    if let preview = event["cloudPreview"], let data = try? JSONSerialization.data(withJSONObject: preview),
                       let result = try? JSONDecoder().decode(StorageFilePreview.self, from: data) { cloudPreview = result }
                    if let connected = event["vertexConnected"] as? Bool {
                        settings.vertexConnected = connected
                        if command == "vertex-connect" || command == "vertex-disconnect" {
                            NotificationCenter.default.post(name: .vidiStudioCloudAccountDidChange, object: self)
                        }
                    }
                    if let models = event["vertexModels"] as? [[String: Any]], settings.vertexAuth == "signin" {
                        settings.vertexCatalog = models.compactMap { $0["name"] as? String }
                    }
                    connectionWatch.consume(event)
                    if let rows = event["sarvamModels"] as? [[String: Any]], let data = try? JSONSerialization.data(withJSONObject: rows), let models = try? JSONDecoder().decode([SarvamModelOption].self, from: data), !models.isEmpty {
                        sarvamModels = models
                        sarvamModelStatus = event["sarvamModelsCached"] as? Bool == true ? "Using saved models" : "Models updated"
                    }
                    if event["narrationProvider"] as? String == "elevenlabs", elevenlabsKey == settings.elevenlabsApiKey, let status = event["elevenlabsKeyStatus"] as? String { settings.elevenlabsKeyStatus=status }
                    if event["narrationProvider"] as? String == "sarvam", sarvamKey == settings.sarvamApiKey, let status = event["sarvamKeyStatus"] as? String { settings.sarvamKeyStatus = status; sarvamKeyMessage = event["sarvamKeyMessage"] as? String ?? (status == "verified" ? "API key verified" : "") }
                    if event["failureKind"] as? String == "connectivity" { ConnectivityService.shared.check() }
                    if event["networkActive"] != nil { continue }
                    if command == "check-openai-key" {
                        handleOpenAIKeyResult(event, key: openAIKey, revision: openAIRevision)
                        continue
                    }
                    if event["provider"] as? String == "openai", event["keyStatus"] as? String == "invalid" {
                        handleOpenAIKeyResult(event, key: openAIKey, revision: openAIRevision)
                    }
                    if isKeyCheck && (keyRevision != DeveloperKeyVerification.shared.revision || checkedKey != settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)) { continue }
                    if isKeyCheck, event["keyStatus"] as? String == "missing" {
                        keyCheckGotVerdict = true
                        apiKeyVerified = nil
                        apiKeyVerificationMessage = nil
                        continue
                    }
                    if isKeyCheck, event["keyValid"] as? Bool == false {
                        keyCheckGotVerdict = true
                        aiServiceIssue = nil
                        apiKeyVerified = false
                        apiKeyCheckFailureMessage = nil
                        apiKeyVerificationMessage = event["validationMessage"] as? String
                            ?? "The entered Gemini API key is invalid. Google rejected it. Replace it with a valid key from Google AI Studio."
                        availableGeminiModels = []
                        geminiModelsLoaded = false
                        continue
                    }
                    let eventMessage = event["message"] as? String
                    let eventIsError = event["error"] as? Bool == true
                    let eventIsWarning = event["warning"] as? Bool == true
                    if let text = eventMessage {
                        if event["exportProgress"] == nil {
                            logs.append(text)
                            if logs.count > 200 { logs.removeFirst() }
                        }
                        if !eventIsError && !eventIsWarning && !cancellationRequested {
                            message = text
                            if let cloudImport {
                                CloudImportActivity.shared.update(cloudImport, message: text, fraction: event["progress"] as? Double)
                            }
                            if exportActivity?.cancelling != true { exportActivity?.status = text }
                        }
                    }
                    if let text = event["screenText"] as? String { screenText = text; screenTimestamp = event["timestamp"] as? Double ?? 0 }
                    if isKeyCheck, !eventIsError, event["keyValid"] as? Bool == true, let rawModels = event["models"] as? [[String: Any]] {
                        keyCheckGotVerdict = true
                        acceptGeminiCatalog(rawModels, event: event, checkedKey: checkedKey, keyRevision: keyRevision)
                    }
                    if (command.hasPrefix("cloud-") || makingAICopy), !eventIsError, NSApp.isActive,
                       let status = event["message"] as? String {
                        let step = (event["progress"] as? Double).map { Int(min(1, max(0, $0)) * 10) * 10 }
                        let announcement = makingAICopy ? (step.map { "\(status), \($0) percent" } ?? status) : status
                        if announcement != lastCopyAnnouncement {
                            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                userInfo: [.announcement: announcement, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
                            lastCopyAnnouncement = announcement
                        }
                    }
                    if let value = event["progress"] as? Double {
                        progress = value
                        exportActivity?.update(fraction: value)
                    }
                    if event.keys.contains("exportProgress") {
                        exportActivity?.update(fraction: event["exportProgress"] as? Double)
                    }
                    if contentTransferCommand != nil, let value = event["contentTransferProgress"] as? Double, value.isFinite {
                        contentTransferProgress = max(contentTransferProgress ?? 0, min(1, max(0, value)))
                    }
                    if let section = event["processingSection"] as? String {
                        processingSection = section
                    }
                    if let total = event["narratingTotal"] as? Int {
                        narratingTotalCount = total
                    }
                    if let queue = event["narratingQueue"] as? [String] {
                        narratingQueueIDs = Set(queue)
                    }
                    if let narratingID = event["narratingSegment"] as? String {
                        narratingSegmentID = narratingID
                        if let idx = event["narratingIndex"] as? Int {
                            narratingSegmentIndex = idx
                        }
                    } else if event["narratedSegment"] is String {
                        if let nextID = (event["narratingQueue"] as? [String])?.first {
                            narratingSegmentID = nextID
                            if let p = selected, let nextIdx = p.cues.firstIndex(where: { $0.id == nextID }) {
                                narratingSegmentIndex = nextIdx + 1
                            }
                        } else {
                            narratingSegmentID = nil
                        }
                    }
                    if let state = event["videoPreparation"] as? String, let target {
                        switch state {
                        case "uploading":
                            videoPreparationActivity = VideoPreparationActivity(
                                projectID: target.id, message: "Uploading video")
                        case "processing":
                            videoPreparationActivity = VideoPreparationActivity(
                                projectID: target.id, message: "Preparing video")
                        case "ready":
                            reload()
                            videoPreparationActivity = nil
                        default: break
                        }
                    }
                    if let rawFailures = event["narrationFailures"] as? [[String: Any]] {
                        let failures = rawFailures.compactMap { item -> NarrationFailure? in
                            guard let index = item["index"] as? Int else { return nil }
                            return NarrationFailure(
                                id: index,
                                start: item["start"] as? Double ?? 0,
                                end: item["end"] as? Double ?? 0,
                                duration: item["duration"] as? Double ?? 0,
                                reason: item["reason"] as? String ?? "Unknown error")
                        }
                        if !failures.isEmpty {
                            let generated = event["narrationGenerated"] as? Int ?? 0
                            narrationFailureReport = NarrationFailureReport(
                                title: "Some descriptions need attention",
                                detail: "Narration finished for \(generated) description\(generated == 1 ? "" : "s"). \(failures.count) could not be created.",
                                generated: generated,
                                failures: failures)
                        }
                    }
                    if event["exportSummary"] != nil { exportSummaryMessage = event["message"] as? String }
                    if let path = event["export"] as? String { completedExportPath = path; completedExportPaths.append(path) }
                    if let raw = event["importReport"] as? [String: Any],
                       let data = try? JSONSerialization.data(withJSONObject: raw),
                       let report = try? JSONDecoder().decode(ImportReport.self, from: data),
                       report.kind != "segmentNarration",
                       importReports.last?.id != report.id {
                        importReports.append(report)
                    }
                    if eventIsError { completionFailed = true }
                    if eventIsError && !connectionWatch.interrupted && !cancellationRequested {
                        let detail = eventMessage ?? "The operation stopped without further details."
                        let failureKind = event["aiFailureKind"] as? String
                        if !vertexSettingsCheck, usesAIConnection, event["provider"] as? String != "openai", activeAIConnection == requestAIConnection,
                           let aiIssue = AIServiceIssue.detect(detail, connection: requestAIConnection, failureKind: failureKind) {
                            aiServiceIssue = aiIssue
                        }
                        let issue = UserFacingIssue.forEngine(command: command, technicalDetails: detail,
                                                              connection: usesAIConnection ? requestAIConnection : nil,
                                                              failureKind: failureKind)
                        if command == "vertex-check" { vertexConnectionMessage = issue.message }
                        if let payload = event["importIssue"] as? [String: Any],
                           let data = try? JSONSerialization.data(withJSONObject: payload),
                           let notice = try? JSONDecoder().decode(ImportIssueNotice.self, from: data) {
                            importIssue = notice
                        } else {
                            reportIssue(issue, technicalDetails: detail, context: "Run \(command)")
                        }
                        if command == "doctor" { engineCheckStatus = .failed(issue.message) }
                        if usesAIConnection, event["provider"] as? String != "openai",
                           (detail.localizedCaseInsensitiveContains("api key not valid") || detail.localizedCaseInsensitiveContains("api_key_invalid") || detail.localizedCaseInsensitiveContains("invalid api key"))
                            && requestAIConnection == .developer && apiKey == settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines) {
                            if keyRevision == DeveloperKeyVerification.shared.revision { DeveloperKeyVerification.shared.invalidate() }
                            apiKeyVerified = false
                            apiKeyVerificationMessage = detail
                            availableGeminiModels = []
                            geminiModelsLoaded = false
                        }
                    }
                    if let path = event["project"] as? String {
                        completedProjectPath = path
                        reload()
                        if let p = projects.first(where: { $0.folder?.path == path }) { selectedID = p.id }
                    }
                }
            } catch {
                completionFailed = true
                if !cancellationRequested, !isKeyCheck || checkedKey == settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines) {
                    let detail = error.localizedDescription
                    if !vertexSettingsCheck, usesAIConnection, activeAIConnection == requestAIConnection,
                       let aiIssue = AIServiceIssue.detect(detail, connection: requestAIConnection) {
                        aiServiceIssue = aiIssue
                    }
                    if usesAIConnection, (detail.localizedCaseInsensitiveContains("api key not valid") || detail.localizedCaseInsensitiveContains("api_key_invalid") || detail.localizedCaseInsensitiveContains("invalid api key"))
                        && requestAIConnection == .developer && apiKey == settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines) {
                        if keyRevision == DeveloperKeyVerification.shared.revision { DeveloperKeyVerification.shared.invalidate() }
                        apiKeyVerified = false
                        apiKeyVerificationMessage = detail
                        availableGeminiModels = []
                        geminiModelsLoaded = false
                    }
                    reportIssue(
                        UserFacingIssue.forEngine(command: command, technicalDetails: detail,
                                                  connection: usesAIConnection ? requestAIConnection : nil),
                        technicalDetails: detail,
                        context: "Read \(command) result"
                    )
                }
            }
            exportActivity?.canCancel = false
            for await _ in exit.stream {}
            showsProcessingCancel = false
            processingCancelFile = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            for url in requestCleanup where importIssue == nil || url != cleanupURL {
                try? FileManager.default.removeItem(at: url)
            }
            reload()
            if Self.isExportCommand(command), let folder = target?.folder {
                var finalized: Set<String> = []
                for path in completedExportPaths where URL(fileURLWithPath: path).pathExtension.lowercased() == "mov" && finalized.insert(path).inserted {
                    do {
                        let record = projects.first(where: { $0.id == target?.id })?.exportResults?[path]
                        let described = record?.described ?? ["export-selectable-video", "export-closed-audio-description-video", "export-final-video", "export-open-audio-description-video", "combine-imported-audio"].contains(command)
                        exportActivity?.status = "Finishing accessibility information"
                        exportActivity?.update(fraction: 0.99)
                        try await AppleAccessibilityMetadataWriter().verifyVideoTracks(at: folder.appendingPathComponent(path), requiresDescription: described)
                        message = "Video export complete"
                    } catch {
                        completionFailed = true
                        present(.exportMetadata, technicalDetails: error.localizedDescription, context: "Finish export accessibility information")
                    }
                }
            }
            let staleKeyCheck = isKeyCheck && checkedKey != settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            activeAIProcessing = nil
            let operationWasCancelled = cancellationRequested
            let exportWasCancelled = operationWasCancelled && exportActivity != nil
            busy = false
            isMakingAICopy = false
            exportActivity = nil
            cancellationRequested = false
            processingSection = nil
            processingPlan = []
            contentTransferCommand = nil
            contentTransferProgress = nil
            isSynthesizingNarration = false
            narratingSegmentID = nil
            narratingSegmentIndex = nil
            narratingTotalCount = 0
            narratingQueueIDs = []
            process = nil
            let newProjectFolder: URL?
            if (command == "import-video" || command == "import-youtube"), let path = completedProjectPath,
               task.terminationStatus == 0, !operationWasCancelled, !completionFailed, !connectionWatch.interrupted, importIssue == nil {
                let folder = ProjectFolderIdentity.normalize(URL(fileURLWithPath: path, isDirectory: true))
                let defaultLocation = ProjectFolderIdentity.normalize(URL(fileURLWithPath: settings.libraryPath, isDirectory: true))
                if folder.deletingLastPathComponent().path != defaultLocation.path, Self.loadProject(at: folder) != nil {
                    rememberProjectFolder(folder)
                }
                newProjectFolder = folder
            } else {
                newProjectFolder = nil
            }
            reload()
            if let newProjectFolder, let project = projects.first(where: { $0.folder?.path == newProjectFolder.path }) {
                selectedID = project.id
            }
            videoPreparationActivity = nil
            if connectionWatch.interrupted && !staleKeyCheck {
                reportIssue(UserFacingIssue(title: "Connection Interrupted", message: "The connection did not recover within 30 seconds. Connect to the internet and try again. Completed results remain saved."), context: command)
            }
            if let notice = importIssue {
                if !operationWasCancelled && !connectionWatch.interrupted {
                    let token = notice.token.flatMap { extra.contains($0) ? nil : $0 }
                    if ImportDecision.show(title: notice.title, message: notice.message, canContinue: token != nil) == .proceed,
                       let token {
                        execute(command, extra: extra + ["--accept-import-warning", token], project: target,
                                configurationURL: configurationURL, cleanupURL: cleanupURL, completion: completion)
                        return
                    }
                    message = token == nil ? notice.title : "Import cancelled."
                }
                if let cleanupURL { try? FileManager.default.removeItem(at: cleanupURL) }
                completion?(nil)
                return
            }
            if operationWasCancelled {
                message = makingAICopy ? "AI copy cancelled." : exportWasCancelled ? "Export cancelled." : "Operation cancelled."
                AccessibilityNotification.Announcement(message).post()
            } else if task.terminationStatus != 0 && self.error == nil && !(vertexSettingsCheck && vertexConnectionIssue != nil) && !staleKeyCheck {
                reportIssue(UserFacingIssue.forEngine(command: command, technicalDetails: nil),
                        technicalDetails: nil, context: "\(command) stopped")
            }
            if task.terminationStatus == 0 {
                if let exportSummaryMessage { message = exportSummaryMessage }
                if Self.isAICommand(command) { aiServiceIssue = nil }
                self.errorTitle = StudioModel.defaultErrorTitle
                if !operationWasCancelled, let target,
                   command.hasPrefix("import-") || ["attach-youtube-playback", "remove-youtube-playback", "remove-original-audio", "review-result", "delete-results", "set-video-provider"].contains(command) {
                    NotificationCenter.default.post(name: .vidiStudioImportedContentDidChange, object: self,
                                                    userInfo: ["projectID": target.id])
                }
            } else if isKeyCheck && !staleKeyCheck && !keyCheckGotVerdict {
                apiKeyCheckFailureMessage = self.error ?? "The API key check could not finish. Try again when Gemini is available."
            }
            if command == "doctor" {
                engineCheckStatus = task.terminationStatus == 0
                    ? .ready
                    : .failed(self.error ?? UserFacingIssue.engineCheck.message)
            }
            let completedProject = completedProjectPath.flatMap { path in
                let projectPath = newProjectFolder?.path ?? path
                return projects.first(where: { $0.folder?.path == projectPath })
            } ?? (target.flatMap { t in projects.first(where: { $0.id == t.id }) })
            if command == "cloud-delete-project-video" {
                completion?(task.terminationStatus == 0 && !operationWasCancelled && !connectionWatch.interrupted ? target : nil)
                return
            }
            if command == "synthesize-tts" {
                let shouldShowVoiceReport = pendingVoiceMismatchReview
                pendingVoiceMismatchReview = false
                if shouldShowVoiceReport, task.terminationStatus == 0, !operationWasCancelled,
                   narrationFailureReport == nil, let completedProject {
                    let report = narrationVoiceUsageReport(for: completedProject)
                    if report.hasDifferentVoices {
                        narrationVoiceReport = report
                    }
                }
            }
            CompletionSound.shared.complete(
                command: makingAICopy ? "regenerate-ai-copy" : command, exportEnabled: settings.soundAfterExport, generationEnabled: settings.soundAfterGeneration,
                succeeded: task.terminationStatus == 0 && !completionFailed && !connectionWatch.interrupted,
                cancelled: operationWasCancelled, hasExportOutput: !completedExportPaths.isEmpty,
                hasGeneratedProject: completedProjectPath != nil && completedProject != nil, copyEnabled: settings.soundAfterAICopy)
            completion?(task.terminationStatus == 0 && !operationWasCancelled ? completedProject : nil)
        }
    }

    private static func initialProcessingSection(for command: String) -> String? {
        switch command {
        case "transcribe", "reanalyze-transcript-segment", "undo-transcript", "redo-transcript", "analyze", "regenerate-all": return "transcript"
        case "generate-summary": return "summary"
        case "generate-ad-cues", "reanalyze-segment", "prepare-analysis-video": return "descriptions"
        default: return nil
        }
    }

    /// Ordered generation stages, or the selected copy/translation content types.
    /// Transfers process all selected types together and finish after saving.
    private static func analysisSections(for command: String, extra: [String]) -> [String] {
        if ["copy-results", "translate-results"].contains(command) {
            guard let flag = extra.firstIndex(of: "--input"), extra.indices.contains(flag + 1),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: extra[flag + 1])),
                  let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let kinds = request["kinds"] as? [String] else { return [] }
            return ["transcript", "summary", "descriptions"].filter(kinds.contains)
        }
        let stages: [String]
        switch command {
        case "analyze", "regenerate-all": stages = ["transcript", "summary", "descriptions"]
        case "transcribe", "reanalyze-transcript-segment": stages = ["transcript"]
        case "generate-summary": stages = ["summary"]
        case "generate-ad-cues", "reanalyze-segment", "prepare-analysis-video": stages = ["descriptions"]
        default: return []
        }
        guard command == "analyze", let flagIndex = extra.firstIndex(of: "--start-stage"),
              extra.indices.contains(flagIndex + 1) else { return stages }
        let stageArgument = extra[flagIndex + 1]
        let startStage = ["transcribe": "transcript", "generate-summary": "summary",
                          "generate-ad-cues": "descriptions"][stageArgument] ?? stageArgument
        guard let index = stages.firstIndex(of: startStage) else { return stages }
        return Array(stages[index...])
    }

    /// Combined processing state for a group of section keys (a tab can show
    /// more than one stage, such as the AD Transcript list).
    func sectionProcessingState(for sections: [String]) -> SectionProcessingState {
        guard busy, exportActivity == nil, !processingPlan.isEmpty, !sections.isEmpty else { return .idle }
        if contentTransferCommand != nil { return sections.contains(where: processingPlan.contains) ? .active : .idle }
        let current = processingSection ?? processingPlan.first ?? ""
        guard let currentIndex = processingPlan.firstIndex(of: current) else { return .idle }
        if sections.contains(current) { return .active }
        let queued = sections.contains { section in
            guard let index = processingPlan.firstIndex(of: section) else { return false }
            return index > currentIndex
        }
        return queued ? .queued : .idle
    }

    /// Short, user-facing stage label shown in the project status bar while a
    /// section is processed. Video preparation takes precedence so the Files API
    /// upload step is called out before the stage name.
    var processingStageTitle: String {
        if isMakingAICopy { return "Preparing smaller AI copy" }
        if contentTransferCommand == "translate-results" { return "Translating content" }
        if contentTransferCommand == "copy-results" { return "Copying content" }
        if contentTransferCommand == "attach-youtube-playback" { return "Copying local playback video" }
        if let activity = videoPreparationActivity { return activity.message }
        switch processingSection {
        case "transcript": return "Generating transcript"
        case "summary": return "Generating summary"
        case "descriptions": return "Generating audio descriptions"
        default: return processingPlan.isEmpty ? "Processing project" : "Processing"
        }
    }

    static func isAICommand(_ command: String) -> Bool {
        ["transcribe", "generate-summary", "generate-ad-cues", "analyze", "regenerate-all",
         "reanalyze-segment", "reanalyze-transcript-segment", "rewrite-cue", "capture-frame",
         "check-openai-key", "check-api-key", "list-models", "validate-config", "import-youtube", "align-imported-text",
         "synthesize-tts", "prepare-analysis-video"].contains(command)
    }

    private static func isExportCommand(_ command: String) -> Bool {
        command.hasPrefix("export-") || command == "combine-imported-audio"
    }
    func reanalyzeSegment(_ segment: Segment, hint: String, isDescription: Bool = true) {
        guard let project = selected, !busy else { return }
        guard requireInternet(isDescription ? "reanalyze-segment" : "reanalyze-transcript-segment", project: project) else { return }
        struct ReanalysisRequest: Encodable {
            let id: String
            let start: Double
            let end: Double
            let text: String
            let origin: String?
            let aiOriginalText: String?
            let hint: String
        }
        let request = ReanalysisRequest(
            id: segment.id,
            start: segment.start,
            end: segment.end,
            text: segment.text,
            origin: segment.origin,
            aiOriginalText: segment.aiOriginalText,
            hint: hint
        )
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("vidistudio-refine-\(UUID().uuidString).json")
        do {
            try JSONEncoder().encode(request).write(to: file, options: .atomic)
            execute(isDescription ? "reanalyze-segment" : "reanalyze-transcript-segment", extra: ["--input", file.path], project: project, cleanupURL: file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            present(.projectSave, technicalDetails: error.localizedDescription, context: "Prepare segment analysis")
        }
    }

    func saveCues(_ cues: [Segment]) {
        guard let p = selected, !busy else { return }
        do {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("vidistudio-cues-\(UUID().uuidString).json")
            try JSONEncoder().encode(cues).write(to: file)
            execute("save-cues", extra: ["--input", file.path], project: p)
        } catch {
            present(.projectSave, technicalDetails: error.localizedDescription, context: "Save Audio Description segments")
        }
    }
    func saveSegments(_ transcript: [Segment], cues: [Segment], didSave: ((StudioProject) -> Void)? = nil) {
        guard let project = selected, !busy else { return }
        struct EditableSegments: Encodable {
            let transcript: [Segment]
            let cues: [Segment]
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vidistudio-segments-\(UUID().uuidString)")
        let input = directory.appendingPathComponent("segments.json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(EditableSegments(transcript: transcript, cues: cues)).write(to: input, options: .atomic)
            execute("save-segments", extra: ["--input", input.path], project: project, cleanupURL: directory) { saved in
                if let saved { didSave?(saved) }
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            present(.projectSave, technicalDetails: error.localizedDescription, context: "Save transcript and Audio Description segments")
        }
    }

    func saveSummary(_ text: String, origin: SummaryOrigin? = nil) {
        guard let project = selected, !busy else { return }
        struct EditableSummary: Encodable {
            let summary: String
            let summaryOrigin: String?
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vidistudio-summary-\(UUID().uuidString)")
        let input = directory.appendingPathComponent("summary.json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(EditableSummary(summary: text, summaryOrigin: origin?.rawValue)).write(to: input, options: .atomic)
            execute("save-summary", extra: ["--input", input.path], project: project, cleanupURL: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            present(.projectSave, technicalDetails: error.localizedDescription, context: "Save project summary")
        }
    }

    /// Runs the selected existing-asset imports in a stable order and then the
    /// optional combine. Each command is atomic in the engine; the chain stops
    /// on the first failure so later assets are not touched.
    func importAssets(
        _ selection: ImportAssetSelection,
        into project: StudioProject,
        combine: Bool,
        replaceExisting: Bool = false,
        playbackVideoArguments: [String]? = nil,
        completion: ((StudioProject?) -> Void)? = nil
    ) {
        guard !busy else { return }
        if playbackVideoArguments == nil, let audio = selection.originalAudio {
            importOriginalAudio(audio, into: project, playback: selection.originalAudioPlayback,
                                transcription: selection.originalAudioTranscription, replaceExisting: replaceExisting) { updated in
                guard let updated else { completion?(nil); return }
                var remainder = selection
                remainder.originalAudio = nil
                self.importAssets(remainder, into: updated, combine: combine, replaceExisting: replaceExisting, completion: completion)
            }
            return
        }
        var steps: [(command: String, arguments: [String])] = []
        if let transcript = selection.transcript {
            var arguments = ["--input", transcript.path]
            if let timing = selection.transcriptTiming { arguments += ["--timing-input", timing.path] }
            steps.append(("import-transcript", arguments))
        }
        if let adTranscript = selection.adTranscript {
            var arguments = ["--input", adTranscript.path, "--ad-transcript-mode", selection.adTranscriptMode.rawValue]
            if let timing = selection.adTranscriptTiming { arguments += ["--timing-input", timing.path] }
            steps.append(("import-ad-transcript", arguments))
        }
        if let summary = selection.summary {
            steps.append(("import-summary", ["--input", summary.path]))
        }
        if let audio = selection.adAudio {
            steps.append(("import-ad-audio", ["--input", audio.path, "--audio-mode", selection.adAudioMode.rawValue]))
        }
        steps = steps.map { (command: $0.command, arguments: $0.arguments + ["--language", project.languageCode]) }
        if replaceExisting {
            steps = steps.map { (command: $0.command, arguments: $0.arguments + ["--replace-existing"]) }
        }
        if let playbackVideoArguments {
            steps.insert(("attach-youtube-playback", playbackVideoArguments), at: 0)
        }
        importReports.removeAll()
        var current = project
        var remaining = steps

        func finish(_ result: StudioProject?) {
            guard let result, combine, selection.adAudio != nil else {
                completion?(result)
                return
            }
            execute(
                "combine-imported-audio",
                extra: ["--audio-presentation", "selectable", "--captions", "none", "--media-format", "mov"]
                    + (replaceExisting ? ["--replace-existing"] : []),
                project: result
            ) { combined in completion?(combined ?? result) }
        }

        func runNext() {
            guard let step = remaining.first else {
                finish(current)
                return
            }
            remaining.removeFirst()
            execute(step.command, extra: step.arguments, project: current) { updated in
                guard let updated else {
                    completion?(nil)
                    return
                }
                current = updated
                runNext()
            }
        }
        runNext()
    }

    /// Combines the imported AD asset again without re-importing text.
    func combineImportedAudio(for project: StudioProject, replacingExisting: Bool = false, completion: ((StudioProject?) -> Void)? = nil) {
        guard !busy else { return }
        execute(
            "combine-imported-audio",
            extra: ["--audio-presentation", "selectable", "--captions", "none", "--media-format", "mov"]
                + (replacingExisting ? ["--replace-existing"] : []),
            project: project,
            completion: completion
        )
    }

    func importSegmentNarration(_ audio: URL, into cue: Segment, project: StudioProject, replacingExisting: Bool, completion: ((StudioProject?) -> Void)? = nil) {
        guard !busy else { return }
        execute(
            "import-segment-narration",
            extra: ["--input", audio.path, "--segment", cue.id] + (replacingExisting ? ["--replace-existing"] : []),
            project: project,
            completion: completion
        )
    }

    func clearImportReports() {
        importReports.removeAll()
    }

    /// Requests proposed TXT timings. The proposal is never saved by this call;
    /// the timing editor must review it before import.
    func alignImportedText(
        file: URL,
        mode: ImportedADTranscriptMode,
        project: StudioProject,
        completion: @escaping (Result<ImportTimingProposal, Error>) -> Void
    ) {
        guard !busy else { return }
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("vidistudio-alignment-\(UUID().uuidString).json")
        execute(
            "align-imported-text",
            extra: ["--input", file.path, "--output", output.path, "--ad-transcript-mode", mode.rawValue],
            project: project
        ) { _ in
            defer { try? FileManager.default.removeItem(at: output) }
            do {
                let proposal = try JSONDecoder().decode(ImportTimingProposal.self, from: Data(contentsOf: output))
                completion(.success(proposal))
            } catch {
                completion(.failure(error))
            }
        }
    }
}

func timecode(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "00:00" }
    if seconds >= 3600 { return NarrationTimeFormat.timestamp(seconds) }
    let value = max(0, Int(seconds))
    return String(format: "%02d:%02d", value / 60, value % 60)
}

struct CloudProjectChoice: Decodable, Identifiable {
    let id: String
    let name: String
    var label: String { name == id ? id : "\(name) (\(id))" }
}

struct CloudObjectPermissions: Decodable, Sendable {
    let delete: Bool
    let rename: Bool
}

private struct CloudPermissionResponse: Decodable {
    let cloudPermissions: CloudObjectPermissions?
}

struct StorageFileChoice: Decodable, Identifiable {
    var id: String { name }
    let name: String
    let generation: String
    let video: Bool
    let size: String?
    let contentType: String?
    let storageClass: String?
    let created: String?
    let updated: String?
    let thumbnail: String?
    let projectOwned: Bool?

    var filename: String { name.split(separator: "/").last.map(String.init) ?? name }
    var formattedSize: String { size.flatMap(Int64.init).map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—" }
}

struct StorageFilePreview: Decodable {
    let bucket: String
    let name: String
    let generation: String
    let thumbnail: String?
}
