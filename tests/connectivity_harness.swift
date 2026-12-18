import Foundation
import AppKit

@main struct ConnectivityHarness {
    @MainActor static func main() async {
        _ = NSApplication.shared
        precondition(OnlineRequirements.acceptsHost("m.youtube.com", service: .youtube))
        precondition(OnlineRequirements.acceptsHost("www.youtube.com", service: .youtube))
        precondition(!OnlineRequirements.acceptsHost("youtube.com.portal.example", service: .youtube))
        precondition(!OnlineRequirements.acceptsHost("login.example", service: .youtube))
        var settings = StudioSettings()
        let manifest = #"{"schemaVersion":2,"id":"test","name":"Test","source":"video.mp4","duration":10,"width":192,"height":108,"hasAudio":true,"createdAt":0,"updatedAt":0,"thumbnails":[],"transcript":[],"summary":"","cues":[],"exports":[],"status":"ready"}"#
        var project = try! JSONDecoder().decode(StudioProject.self, from: Data(manifest.utf8))
        func needs(_ command: String, _ extra: [String] = []) -> [OnlineService] {
            OnlineRequirements.services(command, project: project, settings: settings, extra: extra)
        }
        for command in ["import-video", "prepare-video", "save-summary", "export-audio", "export-subtitles", "doctor", "synthesize-tts"] { precondition(needs(command).isEmpty, command) }
        for command in OnlineRequirements.geminiCommands { precondition(needs(command) == [.gemini], command) }
        for command in ["analyze", "regenerate-all", "transcribe", "generate-summary", "generate-ad-cues",
                        "reanalyze-segment", "rewrite-cue", "capture-frame", "translate-results"] {
            precondition(OnlineRequirements.requiresAIConnection(command, usesGeminiNarration: false), command)
        }
        for command in ["import-video", "save-summary", "check-api-key", "synthesize-tts"] {
            precondition(!OnlineRequirements.requiresAIConnection(command, usesGeminiNarration: false), command)
        }
        precondition(OnlineRequirements.requiresAIConnection("synthesize-tts", usesGeminiNarration: true))
        precondition(AIConnection.allCases.filter { $0.supports(existingBucketVideo: true, narration: false) } == [.googleSignIn])
        precondition(AIConnection.allCases.filter { $0.supports(existingBucketVideo: false, narration: true) } == [.developer, .googleSignIn])
        let suite = "VertexProjectTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = VertexProjectAvailability(defaults: defaults)
        let old = access.begin("off"), current = access.begin("off")
        access.finish("off", current, enabled: false)
        access.finish("off", old, enabled: true)
        precondition(access.blocks("off") && !access.blocks("on"), "Late success must not unlock the disabled project")
        func ready(_ credentials: [AIConnection], _ active: AIConnection) -> [AIConnection] {
            credentials.filter { $0.usable(active: active, restrictedVertexProject: access.blocks("off"), activeServiceFailed: false) }
        }
        precondition(ready(AIConnection.allCases, .googleSignIn).isEmpty, "Stored alternative credentials must not bypass the block")
        precondition(ready([.googleSignIn, .express], .developer).isEmpty, "Developer requires its own usable key")
        precondition(ready(AIConnection.allCases, .developer) == [.developer], "Explicit Developer selection restores only eligible work")
        precondition(!AIConnection.developer.supports(existingBucketVideo: true, narration: false))
        access.finish("off", access.begin("off"), enabled: nil)
        let reopened = VertexProjectAvailability(defaults: defaults)
        precondition(reopened.blocks("off"), "Inconclusive recheck and restart must retain the block")
        reopened.finish("off", reopened.begin("off"), enabled: true)
        precondition(!VertexProjectAvailability(defaults: defaults).blocks("off"), "A confirmed success restores the project after restart")
        for local in ["play", "prepare-video", "save-summary", "copy-results", "export-audio", "synthesize-tts"] {
            precondition(!OnlineRequirements.requiresAIConnection(local, usesGeminiNarration: false), local)
        }
        precondition(needs("translate-results") == [.gemini])
        precondition(needs("copy-results").isEmpty)
        settings.ttsMode = "gemini"; precondition(needs("synthesize-tts") == [.gemini])
        settings.ttsMode = "sarvam"; precondition(needs("synthesize-tts") == [.sarvam])
        settings.ttsMode = "piper"; precondition(needs("synthesize-tts").isEmpty)
        settings.localAIProvider = "openai"
        settings.localProviderOverrides = ["transcript": "gemini-developer"]
        precondition(needs("check-openai-key") == [.openai])
        precondition(needs("transcribe") == [.gemini])
        precondition(needs("reanalyze-segment") == [.openai])
        precondition(needs("analyze") == [.gemini, .openai])
        precondition(needs("analyze", ["--start-stage", "generate-summary"]) == [.openai])
        settings.localProviderOverrides = [:]
        precondition(needs("analyze") == [.openai])
        var voice = settings
        voice.ttsMode = "openai"
        settings.youtubeNarration = NarrationPreferences(voice)
        precondition(needs("synthesize-tts").isEmpty)
        project.sourceType = "youtube"
        for command in ["transcribe", "reanalyze-transcript-segment", "generate-summary",
                        "generate-ad-cues", "reanalyze-segment", "analyze", "rewrite-cue", "capture-frame",
                        "translate-results", "align-imported-text"] {
            precondition(needs(command) == [.gemini], command)
        }
        precondition(needs("synthesize-tts") == [.openai])
        project.sourceType = "upload"
        precondition(needs("synthesize-tts").isEmpty)
        project.sourceType = "youtube"
        precondition(needs("prepare-video") == [.youtube])
        precondition(needs("export-original-audio").isEmpty)
        precondition(needs("combine-imported-audio").isEmpty)
        precondition(needs("export-audio").isEmpty)
        project.duration = 0
        precondition(needs("inspect-original-audio").isEmpty)
        project.sourceType = "upload"
        let connection = ConnectivityService(monitoring: false, probe: { $0 != .gemini })
        precondition(connection.state(.youtube) == .checking)
        await connection.waitForInitialCheck(.youtube)
        precondition(connection.available(.youtube))
        connection.routeChanged(false)
        await connection.waitForInitialCheck(.youtube)
        precondition(OnlineService.allCases.allSatisfy { connection.state($0) == .offline })
        for provider in [OnlineService.gemini, .openai, .sarvam, .elevenlabs] {
            let alert = connection.voiceFailureAlert(provider, fallback: "Sample failed")
            precondition(alert.messageText == "Internet Connection Required")
            precondition(alert.informativeText.contains(provider.name))
            precondition(alert.informativeText.contains("Saved audio"))
            precondition(alert.buttons.count == 1)
            for name in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
                alert.window.appearance = NSAppearance(named: name)
                alert.layout()
                let content = alert.window.contentView!
                let close = alert.buttons[0]
                precondition(close.isEnabled && close.frame.width > 0)
                precondition(content.bounds.contains(content.convert(close.bounds, from: close)))
            }
        }
        for provider in [OnlineService.gemini, .openai, .sarvam, .elevenlabs] {
            settings.ttsMode = provider.rawValue
            for command in ["synthesize-tts", "synthesize-speech", "synthesize-changed", "preview-tts"] { precondition(needs(command) == [provider]) }
            var warning = VoiceSelectionWarning()
            warning.noteConnection(provider, state: .offline)
            precondition(warning.shouldWarn(provider, state: .offline))
            warning.noteConnection(provider, state: .unreachable)
            precondition(!warning.shouldWarn(provider, state: .unreachable))
            warning.noteConnection(provider, state: .available)
            precondition(warning.shouldWarn(provider, state: .offline))
            precondition(!warning.shouldWarn(provider, state: .offline))
            precondition(!warning.shouldWarn(provider, state: .checking))
            precondition(!warning.shouldWarn(provider, state: .unreachable))
            precondition(!warning.shouldWarn(provider, state: .available))
            precondition(warning.shouldWarn(provider, state: .offline))
            precondition(!warning.shouldWarn(nil, state: .available))
            precondition(warning.shouldWarn(provider, state: .offline))
        }
        for (engine, service) in [("gemini", OnlineService.gemini), ("openai", .openai), ("sarvam", .sarvam), ("elevenlabs", .elevenlabs)] {
            precondition(OnlineRequirements.narrationService(engine) == service)
            for state in [ConnectionState.checking, .offline, .unreachable, .available, .offline, .available] {
                precondition(OnlineRequirements.narrationAvailable(engine, canReach: { candidate in
                    candidate == service && state == .available
                }) == (state == .available))
                precondition(!OnlineRequirements.narrationAvailable(engine, canReach: { $0 != service }))
                for local in ["system", "piper"] {
                    precondition(OnlineRequirements.narrationAvailable(local, canReach: { _ in false }))
                }
            }
        }
        // Sample commands can replay cached audio offline; failures present the warning at their UI owner.
        precondition(needs("preview-sarvam-sample").isEmpty)
        connection.routeChanged(true)
        try? await Task.sleep(for: .milliseconds(100))
        precondition(connection.state(.gemini) == .unreachable)
        precondition(connection.available(.youtube) && connection.available(.voices))
        let delayed = ConnectivityService(monitoring: false, probe: { _ in try? await Task.sleep(for: .milliseconds(100)); return true })
        delayed.routeChanged(true); delayed.routeChanged(false)
        try? await Task.sleep(for: .milliseconds(200))
        precondition(OnlineService.allCases.allSatisfy { delayed.state($0) == .offline })
        // The shared monitor is isolated from the host network in these tests.
        ConnectivityService.shared.routeChanged(false)
        var cancelled = false
        let watch = ConnectionRecoveryWatch(gracePeriod: 0.01) { cancelled = true }
        watch.consume(["networkService":"youtube", "networkActive":true])
        try? await Task.sleep(for: .milliseconds(600))
        precondition(cancelled && watch.interrupted); watch.stop()
        cancelled = false
        let local = ConnectionRecoveryWatch(gracePeriod: 0.01) { cancelled = true }
        local.consume(["networkService":"youtube", "networkActive":true])
        local.consume(["networkService":"youtube", "networkActive":false])
        try? await Task.sleep(for: .milliseconds(600))
        precondition(!cancelled); local.stop()
        print("PASS: online requirements, source overrides, connection transitions, stale checks, recovery grace, and local-stage continuation")
    }
}
