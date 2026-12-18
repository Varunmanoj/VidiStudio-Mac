import Foundation
import OSLog

struct UserFacingIssue: Equatable {
    let title: String
    let message: String

    func message(developerMode: Bool, technicalDetails: String?, apiKey: String) -> String {
        guard developerMode, let technicalDetails, !technicalDetails.isEmpty else { return message }
        let detail = apiKey.isEmpty ? technicalDetails : technicalDetails.replacingOccurrences(of: apiKey, with: "[redacted]")
        return message + "\n\nTechnical details:\n" + detail
    }

    static let settingsSave = UserFacingIssue(
        title: "Settings Couldn’t Be Saved",
        message: "Your changes could not be saved. Check that VidiStudio can write to its settings folder, then try again."
    )
    static let projectOpen = UserFacingIssue(
        title: "Project Couldn’t Be Opened",
        message: "Choose a VidiStudio project folder that is available on this Mac and try again."
    )
    static let projectRead = UserFacingIssue(
        title: "Project Couldn’t Be Read",
        message: "VidiStudio could not read the latest project information. Close and reopen the project, then try again."
    )
    static let projectSave = UserFacingIssue(
        title: "Changes Couldn’t Be Saved",
        message: "Your changes were not saved. Make sure the project folder is available and has enough free space, then try again."
    )
    static let projectDelete = UserFacingIssue(
        title: "Project Couldn’t Be Moved to the Bin",
        message: "The project is still in its original location. Make sure its folder is available, then try again."
    )
    static let youtubePreview = UserFacingIssue(
        title: "Video Details Couldn’t Be Loaded",
        message: "Check the YouTube link and your internet connection, then try again."
    )
    static let narrationPlayback = UserFacingIssue(
        title: "Narration Couldn’t Be Played",
        message: "This narration audio is not available right now. Generate it again, then try playing it."
    )
    static let speech = UserFacingIssue(
        title: "Speech Isn’t Available",
        message: "Choose an installed Apple or Piper voice in Settings → Narration, then try again."
    )
    static let voicePreview = UserFacingIssue(
        title: "Voice Sample Couldn’t Be Created",
        message: "Check your Gemini settings and internet connection, then try the sample again."
    )
    static let engineCheck = UserFacingIssue(
        title: "VidiStudio Isn’t Ready Yet",
        message: "The media tools could not be checked. Use the included tools, or choose available tools in Settings → Storage, then try again."
    )
    static let exportPreparation = UserFacingIssue(
        title: "Export Couldn’t Be Prepared",
        message: "VidiStudio could not read the latest project information. Reopen the project and try exporting again."
    )
    static let exportMetadata = UserFacingIssue(
        title: "Export Needs Attention",
        message: "The video was created, but its accessibility information could not be finished. Keep the original export and try creating it again."
    )
    static let general = UserFacingIssue(
        title: "VidiStudio Couldn’t Finish",
        message: "Your completed work is safe. Try the action again, or reopen the project if the problem continues."
    )

    static func duplicateProject(isYouTube: Bool, projectName: String? = nil) -> UserFacingIssue {
        let subject = isYouTube ? "A project for this YouTube video" : "A project with this video filename"
        let name = projectName.map { " as “\($0)”" } ?? ""
        let nextStep = isYouTube
            ? "Open it from All Projects."
            : "Open it from All Projects, or rename the file if it’s a different video."
        return UserFacingIssue(title: "Project Already Exists", message: "\(subject) already exists\(name). \(nextStep)")
    }

    static func disabledVertexAPI(_ diagnostic: String) -> UserFacingIssue? {
        guard diagnostic.hasPrefix("The Vertex AI API is not enabled for ") else { return nil }
        return UserFacingIssue(title: "Vertex AI API Not Enabled", message: diagnostic)
    }

    static func vertexAccess(technicalDetails: String, connection: AIConnection?) -> UserFacingIssue? {
        if let disabled = disabledVertexAPI(technicalDetails) { return disabled }
        let detail = technicalDetails.lowercased()
        guard detail.contains("permission_denied") || detail.contains("permission denied")
            || detail.contains("unauthenticated") || detail.hasPrefix("401 ") || detail.hasPrefix("403 ")
            || detail.contains("api key") else { return nil }
        switch connection {
        case .googleSignIn:
            return UserFacingIssue(title: "Vertex AI Access Needs Attention",
                                   message: "Check Google sign-in and your Vertex AI permissions for the Cloud project, then try again.")
        case .express:
            return UserFacingIssue(title: "Vertex AI Express Access Needs Attention",
                                   message: "Check your Vertex AI Express API key and its restrictions in Settings → AI, then try again.")
        default:
            return nil
        }
    }

    static var privateYouTubeRefresh: UserFacingIssue {
        UserFacingIssue(title: "YouTube Details Could Not Be Refreshed", message: YouTubeVideo.privateRefreshMessage)
    }

    static func forEngine(command: String, technicalDetails: String?, connection: AIConnection? = nil,
                          failureKind: String? = nil) -> UserFacingIssue {
        if let failureKind, failureKind.hasPrefix("openai-") {
            // Never infer a Google connection problem from another provider's diagnostic.
            let message: String = switch failureKind {
            case "openai-missing", "openai-invalid", "openai-unchecked", "openai-format": "Check the OpenAI API key in Settings → AI."
            case "openai-restricted": "Check your OpenAI project permissions and model access."
            case "openai-quota": "Check your OpenAI project billing and usage limits."
            case "openai-rateLimit": "OpenAI reached a rate limit. Try again later."
            case "openai-unavailable": "Reload OpenAI models in Settings → AI and choose an available model."
            case "openai-settings": "Check OpenAI reasoning and output detail in Settings → AI."
            case "openai-voice": "Choose an OpenAI voice in Settings → Narration."
            case "openai-connectivity": "Check your internet connection and try again."
            case "openai-service": "OpenAI is temporarily unavailable. Try again later."
            case "openai-size", "openai-media": "Try a shorter clip or a smaller request."
            case "openai-incomplete": "OpenAI returned an incomplete result. Try again."
            case "openai-refusal": "OpenAI declined this request. Review the content before trying again."
            default: "Check your OpenAI model and content, then try again."
            }
            return UserFacingIssue(title: "OpenAI Request Failed", message: message)
        }
        if command == "update-youtube-metadata", technicalDetails == YouTubeVideo.privateVideoMessage {
            return .privateYouTubeRefresh
        }
        if technicalDetails == YouTubeVideo.privateAnalysisMessage || failureKind == "private-youtube-video" {
            return UserFacingIssue(title: "AI Analysis Unavailable", message: YouTubeVideo.privateAnalysisMessage)
        }
        if failureKind == "youtube-video-access" {
            return UserFacingIssue(title: "AI Analysis Unavailable",
                                   message: "AI could not access this YouTube video. " + YouTubeVideo.privateAnalysisMessage)
        }
        if (command == "import-video" || command == "import-youtube"),
           technicalDetails == "This project already exists. Please continue with the existing project or delete the existing project before continuing." {
            return duplicateProject(isYouTube: command == "import-youtube")
        }
        if let technicalDetails, technicalDetails == "This video is too large for Cloud Storage analysis. Choose a smaller video." {
            return UserFacingIssue(title: "Video Is Too Large", message: technicalDetails)
        }
        if command == "cloud-import" || command == "cloud-preview" {
            let allowed = [
                "Google Cloud denied permission to download this video. Check Google sign-in and your access to the object.",
                "VidiStudio could not verify download permission. Check your connection and Google Cloud access, then retry.",
                "The selected file has changed. Refresh the file list and choose it again.",
                "The selected video is no longer available in Cloud Storage. Refresh the file list.",
                "Downloaded video checksum did not match Cloud Storage. Retry the import.",
                "Choose a supported Cloud Storage video.",
                "Choose a bucket in the selected Google Cloud project.",
                "Use Google sign-in in Settings > AI to connect your account."
            ]
            let message = technicalDetails.flatMap { allowed.contains($0) ? $0 : nil }
                ?? "Check Google sign-in, your access to the selected video, and your connection. Then try again."
            return UserFacingIssue(title: "Couldn’t Download the Cloud Video", message: message)
        }
        if let technicalDetails, [
            "Video File projects support files up to 2 GB. Choose a smaller video or use Cloud Storage."
        ].contains(technicalDetails) {
            return UserFacingIssue(title: "Video Is Too Large", message: technicalDetails)
        }
        if command == "attach-youtube-playback", let message = technicalDetails,
           message.hasPrefix("Playback video duration does not match.") ||
            message == "Choose a readable video file with a video track." ||
           message == "Remove the original audio file before importing a local playback video." ||
            message == "Refresh YouTube Details before choosing a local playback video." {
            return UserFacingIssue(title: "Local Playback Video Couldn’t Be Added", message: message)
        }
        if technicalDetails == "Remove the local playback video before importing original audio." {
            return UserFacingIssue(title: "Original Audio Couldn’t Be Added", message: technicalDetails ?? "")
        }
        if let message = technicalDetails, [
            "The original audio changed. Reopen Choose What to Delete and try again.",
            "The local playback video changed. Reopen Choose What to Delete and try again."
        ].contains(message) {
            return UserFacingIssue(title: "Attachment Changed", message: message)
        }
        if let message = technicalDetails, message == YouTubeVideo.privateVideoMessage {
            return UserFacingIssue(title: "Video Unavailable", message: message)
        }
        let detail = technicalDetails?.lowercased() ?? ""
        if detail.contains("storage.objects.get") && detail.contains("gcp-sa-aiplatform") {
            return UserFacingIssue(title: "Vertex AI Needs Video Access",
                                   message: "Ask your Google Cloud administrator to grant the Vertex AI service agent read access to this video, then retry.")
        }
        if let technicalDetails, let issue = vertexAccess(technicalDetails: technicalDetails, connection: connection) {
            return issue
        }
        if command == "generate-summary" {
            return UserFacingIssue(title: "Summary Couldn’t Be Created",
                                   message: "The summary could not be created. Your transcript is safe. Please try again.")
        }
        if command == "cloud-delete-project-video" {
            let message: String
            if detail.contains("changed") || detail.contains("newer cloud video") {
                message = "The cloud video changed. Refresh the project and check its video in Cloud Storage before trying again."
            } else {
                message = "Check Google sign-in, the project and bucket, and your permission to delete the video. Then try again."
            }
            return UserFacingIssue(title: "Couldn’t Delete the Cloud Video", message: message)
        }
        if detail.contains("elevenlabs") { return UserFacingIssue(title:"ElevenLabs Narration Needs Attention", message:technicalDetails ?? "Check your ElevenLabs voice settings and try again.") }
        if detail.contains("sarvam") { return UserFacingIssue(title: "Sarvam Narration Needs Attention", message: technicalDetails ?? "Check your Sarvam voice settings and try again.") }
        if detail.contains("api key") || detail.contains("unauthenticated") || detail.contains("unauthorized")
            || detail.contains("401") || detail.contains("403") {
            return UserFacingIssue(
                title: "Gemini Access Needs Attention",
                message: "Check your Gemini API key in Settings, then try again."
            )
        }
        if detail.contains("quota") || detail.contains("rate limit") || detail.contains("429") {
            return UserFacingIssue(
                title: "Gemini Is Temporarily Unavailable",
                message: "Your Gemini usage limit may have been reached. Wait a little while, then try again."
            )
        }
        if detail.contains("timed out") || detail.contains("timeout") || detail.contains("network")
            || detail.contains("internet") || detail.contains("connection") {
            return UserFacingIssue(
                title: "Connection Interrupted",
                message: "Check your internet connection, then try again. Your completed work is safe."
            )
        }
        if detail.contains("no space") || detail.contains("disk full") || detail.contains("not enough space") {
            return UserFacingIssue(
                title: "More Storage Is Needed",
                message: "Free some space on the drive that contains this project, then try again."
            )
        }
        if detail.contains("permission denied") || detail.contains("not permitted") {
            return UserFacingIssue(
                title: "Folder Access Is Needed",
                message: "Make sure the project folder is available and VidiStudio has permission to use it, then try again."
            )
        }
        if let regex = try? NSRegularExpression(pattern: #"^ad segment ([0-9]+) takes ([0-9]+(?:\.[0-9]+)?)s but has ([0-9]+(?:\.[0-9]+)?)s"#),
           let match = regex.firstMatch(in: detail, range: NSRange(detail.startIndex..., in: detail)) {
            let text = detail as NSString
            let segment = text.substring(with: match.range(at: 1))
            let needed = text.substring(with: match.range(at: 2))
            let available = text.substring(with: match.range(at: 3))
            return UserFacingIssue(
                title: "Narration Doesn’t Fit",
                message: "Audio Description \(segment) takes about \(needed) seconds to speak but has \(available) seconds. In Descriptions, use Rewrite to Fit or edit its text and timing, then generate narration again."
            )
        }
        if detail.contains("narration") && (detail.contains("fit") || detail.contains("too long") || detail.contains("slot")) {
            return UserFacingIssue(
                title: "Narration Doesn’t Fit",
                message: "One or more descriptions are too long for their time slots. In Descriptions, use Rewrite to Fit or edit the text and timing, then generate narration again."
            )
        }
        if command.hasPrefix("import-") || command == "combine-imported-audio" || command == "align-imported-text" {
            return UserFacingIssue(title: "Import Couldn’t Be Completed", message: detail)
        }
        if detail.contains("overlap") || detail.contains("start time") || detail.contains("end time") {
            return UserFacingIssue(
                title: "Timing Needs Attention",
                message: "Adjust the highlighted segment times so they stay inside the video and do not overlap, then save again."
            )
        }
        if detail.contains("api_key_invalid") || detail.contains("api key not valid") || detail.contains("api key is not valid") || detail.contains("invalid api key") {
            return UserFacingIssue(
                title: "Invalid Gemini API Key",
                message: "The entered Gemini API key is invalid. Google rejected it. Replace it with a valid key in Settings → Gemini."
            )
        }

        switch command {
        case "import-video":
            return UserFacingIssue(
                title: "Video Couldn’t Be Added",
                message: "Make sure the video is available on this Mac and the project folder has enough free space, then try again."
            )
        case "import-youtube", "prepare-youtube":
            return UserFacingIssue(
                title: "YouTube Video Couldn’t Be Added",
                message: "Use a YouTube video with visibility set to Public or Unlisted. Private and other restricted visibility settings cannot be analyzed by Gemini. Check the link, your Gemini settings, and your internet connection, then try again."
            )
        case "prepare-video", "probe-video", "generate-thumbnails":
            return UserFacingIssue(
                title: "Video Details Couldn’t Be Prepared",
                message: "The original video was not changed. Make sure it is available, then try again."
            )
        case "transcribe":
            return UserFacingIssue(
                title: "Transcript Couldn’t Be Created",
                message: "Check your Gemini settings and internet connection, then try generating the transcript again."
            )
        case "generate-ad-cues":
            return UserFacingIssue(
                title: "Audio Descriptions Couldn’t Be Created",
                message: "Your transcript and summary are safe. Check your Gemini settings, then try again."
            )
        case "analyze", "regenerate-all":
            return UserFacingIssue(
                title: "Video Analysis Couldn’t Be Completed",
                message: "Your completed work is safe. Check your Gemini settings and internet connection, then try again."
            )
        case "synthesize-tts", "synthesize-changed", "preview-tts":
            return command == "preview-tts" ? .voicePreview : UserFacingIssue(
                title: "Narration Couldn’t Be Created",
                message: "Check your selected voice and speech settings, then try generating narration again."
            )
        case "export-final-video", "export-selectable-video", "export-closed-audio-description-video",
             "export-open-audio-description-video", "export-closed-caption-video",
             "export-dual-closed-caption-video", "export-open-caption-video", "export-original-audio",
             "export-described-audio", "export-audio", "export-subtitles", "export-hls":
            return UserFacingIssue(
                title: "Export Couldn’t Be Created",
                message: "Your source video and existing exports are unchanged. Check that the project drive has enough free space, then try again."
            )
        case "save-cues", "save-segments", "rename-project", "update-metadata":
            return .projectSave
        case "doctor", "validate-config":
            return .engineCheck
        case "list-models", "check-api-key":
            return UserFacingIssue(
                title: "Gemini API Key or Models Couldn’t Be Verified",
                message: "Check your Gemini API key and internet connection, then try again."
            )
        case "reanalyze-transcript-segment":
            return UserFacingIssue(title: "This Transcript Range Couldn’t Be Generated", message: "Existing transcript, Audio Descriptions and narration have been kept. Check the selected range, video availability and Gemini settings. If newly detected dialogue overlaps an Audio Description, review and adjust that description before retrying; speech timing is never changed to fit narration.")
        case "undo-transcript", "redo-transcript":
            return UserFacingIssue(title: "Transcript History Couldn’t Be Restored", message: "The current transcript and Audio Descriptions have been kept. There may be no edit history, or newer descriptions may overlap the transcript you are trying to restore.")
        case "reanalyze-segment":
            return UserFacingIssue(title: "This Section Couldn’t Be Re-Analyzed", message: "Existing descriptions have been kept. Try a wider time range and check your video availability and Gemini settings.")
        case "prepare-analysis-video", "check-video-availability":
            return UserFacingIssue(title: "Video Availability Couldn’t Be Confirmed", message: "Check your internet connection and Gemini settings, then refresh the video status in the inspector.")
        case "capture-frame":
            return UserFacingIssue(
                title: "Frame Text Couldn’t Be Read",
                message: "Move to a clear frame with visible text, then try again."
            )
        default:
            return .general
        }
    }
}

enum UserFacingIssueReporter {
    private static let logger = Logger(subsystem: "Varunmanojkumar.VidiStudio", category: "Internal errors")

    static func record(_ technicalDetails: String, context: String) {
        logger.error("\(context, privacy: .public): \(technicalDetails, privacy: .private)")
    }

    static func message(for error: Error, issue: UserFacingIssue, context: String) -> String {
        record(error.localizedDescription, context: context)
        return issue.message
    }

    /// Piper failures already explain what to download or choose, so they are shown as written.
    static func speechMessage(for error: Error, issue: UserFacingIssue, context: String) -> String {
        if let piper = error as? PiperSpeechError, case .message(let text) = piper {
            record(text, context: context)
            return text
        }
        return message(for: error, issue: issue, context: context)
    }
}

enum UserFacingProgress {
    static func message(for command: String) -> String {
        switch command {
        case "copy-results": return "Copying content…"
        case "translate-results": return "Translating content…"
        case "import-video": return "Adding the video to your project…"
        case "import-youtube": return "Adding the YouTube video…"
        case "prepare-video", "probe-video": return "Reading video details…"
        case "generate-thumbnails": return "Creating timeline pictures…"
        case "analyze", "regenerate-all": return "Analyzing the video…"
        case "transcribe": return "Creating the transcript…"
        case "generate-summary": return "Creating the summary…"
        case "generate-ad-cues": return "Creating Audio Descriptions…"
        case "synthesize-tts", "synthesize-changed": return "Creating narration…"
        case "reanalyze-transcript-segment": return "Analyzing dialogue in the selected time range…"
        case "undo-transcript", "redo-transcript": return "Restoring transcript segments…"
        case "reanalyze-segment": return "Taking a closer look and adjusting descriptions…"
        case "prepare-analysis-video": return "Preparing video for analysis…"
        case "check-video-availability": return "Checking video availability…"
        case "capture-frame": return "Reading text from the selected frame…"
        case "save-cues", "save-segments", "save-summary": return "Saving your changes…"
        case "import-transcript", "import-ad-transcript": return "Importing text…"
        case "import-summary": return "Importing the summary…"
        case "import-ad-audio", "import-segment-narration": return "Importing audio…"
        case "inspect-import": return "Inspecting the selected file…"
        case "align-imported-text": return "Requesting timing from Gemini…"
        case "combine-imported-audio": return "Combining imported Audio Description…"
        case "delete-export", "delete-generated", "delete-segment-audio": return "Updating the project…"
        case "doctor", "validate-config": return "Checking VidiStudio…"
        case "list-models", "check-api-key": return "Checking Gemini API key and models…"
        case let value where value.hasPrefix("export-"): return "Creating your export…"
        default: return "Working on your project…"
        }
    }
}
