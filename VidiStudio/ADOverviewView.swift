import SwiftUI

struct ADOverviewView: View {
    @Bindable var studio: StudioModel
    @Environment(\.openSettings) private var openSettings
    let sourceProject: StudioProject
    let shortcuts: EditorShortcutActions
    private let project: StudioProject
    init(studio: StudioModel, project: StudioProject, shortcuts: EditorShortcutActions) {
        self.studio = studio
        self.sourceProject = project
        self.project = project.overviewProject
        self.shortcuts = shortcuts
    }
    private func audioStatus(_ cue: Segment) -> SynchronizedAudioStatus {
        .resolve(cue: cue, project: project)
    }
    private var ready: Int { project.cues.filter { audioStatus($0) == .generated }.count }
    private var stale: Int { project.cues.filter { audioStatus($0) == .needsRegeneration }.count }
    private var missing: Int { project.cues.filter { audioStatus($0) == .notGenerated }.count }
    private var voiceReport: NarrationVoiceReport { studio.narrationVoiceUsageReport(for: project) }
    private var narrationVoicesStatistic: String {
        if voiceReport.voiceSummaries.isEmpty {
            return project.narrationSourceCounts.imported > 0 ? "Imported audio" : "None"
        }
        if voiceReport.hasDifferentVoices {
            let activeCount = voiceReport.voiceSummaries.filter { $0.count > 0 }.count
            return "\(activeCount) voice\(activeCount == 1 ? "" : "s") (\(voiceReport.differentSegments.count) different)"
        }
        return voiceReport.primaryVoiceLabel ?? selectedVoice
    }
    private var narrationControlsDisabled: Bool {
        !sourceProject.overviewMatchesEditingResult || studio.busy || project.cues.isEmpty || !studio.narrationReady
    }
    private var selectedVoice: String {
        if ["sarvam", "openai", "elevenlabs"].contains(studio.projectSpeech.ttsMode) { return studio.projectSpeech.currentNarrationVoice }
        if studio.projectSpeech.ttsMode == "gemini" { return studio.projectSpeech.geminiNarrationVoice.name }
        if studio.projectSpeech.ttsMode == "piper" {
            return NarrationVoiceFormatting.voiceDisplayName(studio.projectSpeech.piperVoiceSignature)
        }
        if !studio.projectSpeech.systemVoice.isEmpty { return studio.projectSpeech.systemVoice }
        if let voice = SystemSpeechVoiceResolver.defaultVoiceDisplayName {
            return "System default (\(voice))"
        }
        return "System default"
    }
    private func statistic(_ title: String, value: String) -> some View {
        HStack { Text(title); Spacer(); Text(value).monospacedDigit() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title): \(value)")
            .accessibilityAddTraits(.isStaticText)
    }
    private func overviewGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
        } label: {
            Text(title).accessibilityAddTraits(.isHeader).accessibilityHeading(.h3)
        }
        .accessibilityGroup(title)
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                overviewGroup("Project details") {
                    statistic("Project name", value: project.name)
                    Divider()
                    statistic("Project type", value: project.isYouTubeURLProject ? "YouTube Video" : "Local Video")
                    Divider()
                    statistic("Video duration", value: NarrationTimeFormat.projectDuration(project.duration))
                        .accessibilityLabel("Video duration: \(NarrationTimeFormat.spokenProjectDuration(project.duration))")
                    Divider()
                    statistic("Viewing language", value: OutputLanguage.title(sourceProject.overviewLanguageCode))
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .topLeading)], spacing: 16) {
                    overviewGroup("Transcript") {
                        statistic("Spoken transcript segments", value: project.transcript.count.formatted())
                        Divider()
                        statistic("Transcript characters", value: project.transcript.reduce(0) { $0 + $1.text.count }.formatted())
                    }
                    overviewGroup("Summary") {
                        statistic("Summary status", value: project.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Unavailable" : "Available")
                        Divider()
                        statistic("Summary characters", value: project.summary.count.formatted())
                    }
                }
                overviewGroup("Saved processing by task") {
                    ForEach(sourceProject.overviewProcessing, id: \.label) { row in
                        InspectorInformationRow(label: row.label, value: row.value)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .topLeading)], spacing: 16) {
                    overviewGroup("Audio description details") {
                        statistic("Description segments", value: String(project.cues.count))
                        Divider()
                        statistic("Total AD characters", value: project.descriptionCharacterCount.formatted())
                        Divider()
                        statistic("Narration audio ready", value: String(ready))
                        Divider()
                        statistic("Audio needs updating", value: String(stale))
                        Divider()
                        statistic("Audio missing or unavailable", value: String(missing))
                        Divider()
                        statistic("Description time", value: timecode(project.cues.reduce(0) { $0 + max(0, $1.end - $1.start) }))
                        Divider()
                        statistic("Narration voices", value: narrationVoicesStatistic)
                        Divider()
                        statistic("Narration sources", value: project.importedNarrationText)
                        if !project.importedNarrationFiles.isEmpty {
                            statistic("Imported audio", value: "\(project.importedNarrationFiles.count) file\(project.importedNarrationFiles.count == 1 ? "" : "s")")
                        }
                        Divider()
                        statistic("Description timing", value: project.hasDescriptionTimingIssues ? "\(project.descriptionTimingIssueCount) need retiming" : "Ready")
                    }
                    GroupBox {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(DescriptionOrigin.allCases, id: \.rawValue) { origin in
                                HStack {
                                    DescriptionOriginLabel(origin: origin)
                                    Spacer()
                                    Text(String(project.cues.filter { $0.provenance == origin }.count)).monospacedDigit()
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(origin.title): \(project.cues.filter { $0.provenance == origin }.count) segments")
                                if origin != DescriptionOrigin.allCases.last {
                                    Divider()
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    } label: { Text("Description origins").accessibilityAddTraits(.isHeader).accessibilityHeading(.h3) }
                    .accessibilityGroup("Description origins")
                }
                if !sourceProject.overviewMatchesEditingResult {
                    Text("To generate narration for this overview language, choose the same language in View Project Language.").font(.callout).foregroundStyle(.secondary)
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        statistic("Speech engine", value: NarrationVoiceFormatting.engineDisplayName(studio.projectSpeech.currentNarrationEngine))
                        statistic("Language", value: studio.projectSpeech.currentNarrationLanguage)
                        statistic("Selected voice", value: studio.currentNarrationSummary)
                        if studio.isSynthesizingNarration {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                    .accessibilityHidden(true)
                                Image(systemName: "waveform.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityHidden(true)
                                Text(studio.activeNarrationStatusText)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.primary)
                            }
                            .padding(.vertical, 4)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(studio.activeNarrationStatusText)
                        }
                        if voiceReport.hasMixedSources || !voiceReport.importedFiles.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Imported narration audio is in this project", systemImage: "square.and.arrow.down")
                                    .font(.subheadline.weight(.semibold))
                                if voiceReport.hasMixedSources {
                                }
                                if voiceReport.importedFiles.count > 1 {
                                    Text("Imported narration comes from \(voiceReport.importedFiles.count) different audio files: \(voiceReport.importedFiles.joined(separator: ", ")).")
                                        .font(.caption).foregroundStyle(.orange)
                                }
                                Text("The selected voice applies only to new narration generation. Imported audio keeps its recorded source.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.teal.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityElement(children: .combine)
                        }
                        if voiceReport.hasDifferentVoices {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Different narration voices are used in this project")
                                            .font(.subheadline.weight(.semibold))
                                        Text(voiceReport.detail)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        ForEach(voiceReport.voiceSummaries) { summary in
                                            let segmentsList = summary.segmentNumbers.isEmpty
                                                ? "0 segments"
                                                : "\(summary.count) segment\(summary.count == 1 ? "" : "s") (AD \(summary.segmentNumbers.map(String.init).joined(separator: ", ")))"
                                            Text("• \(summary.combinedLabel)\(summary.isDifferentVoice ? " — Different voice" : " — Primary voice"): \(segmentsList)")
                                                .font(.caption)
                                                .foregroundStyle(summary.isDifferentVoice ? Color.orange : Color.secondary)
                                        }
                                    }
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityElement(children: .combine)
                        }
                        HStack {
                            Button(project.allADAudioTitle) { shortcuts.run("synthesize-tts") }
                                .help(StudioShortcut.generationHelp("synthesize-tts", studio.projectSpeech.ttsMode == "gemini" && !studio.settings.hasPersonalGeminiKey
                                    ? "Enter your Gemini API key in Settings > AI to synthesize narration with Gemini TTS"
                                    : "Create narration audio for all Audio Description segments"))
                                .requiresInternet(studio.projectSpeech.narrationService)
                                .disabled(narrationControlsDisabled || !shortcuts.canRun("synthesize-tts"))
                            Button("Generate Missing or Changed AD Audio") { studio.execute("synthesize-tts", extra: ["--changed"]) }
                                .help(studio.projectSpeech.ttsMode == "gemini" && !studio.settings.hasPersonalGeminiKey
                                    ? "Enter your Gemini API key in Settings > AI to synthesize narration with Gemini TTS"
                                    : "Generate missing narration and regenerate descriptions with text, timing, or generation issues")
                                .requiresInternet(studio.projectSpeech.narrationService)
                                .disabled(narrationControlsDisabled || !project.canGenerateMissingOrChangedAudio)
                        }
                        HStack {
                            Button("Review Narration Issues") {
                                studio.narrationFailureReport = studio.narrationIssueReport(for: project)
                            }
                            .help("Review missing audio, generation failures, and text or timing changes without generating narration")
                            .disabled(studio.busy)
                            Button("Review Narration Voices") {
                                studio.narrationVoiceReport = voiceReport
                            }
                            .help("Review how many segments use each voice, which segments use a different voice, and segment timing details")
                            .disabled(studio.busy)
                        }
                        if studio.projectSpeech.ttsMode == "gemini" && !studio.settings.hasPersonalGeminiKey {
                            HStack(spacing: 8) {
                                Image(systemName: "key.slash.fill")
                                    .foregroundStyle(.orange)
                                Text("Enter your Gemini API key in Settings > AI to use Gemini TTS.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Button("Voice and Narration Settings") {
                            studio.settingsSection = "Narration"
                            SettingsSectionRequest.request("Narration")
                            openSettings()
                        }
                        .help("Open Settings → Narration to choose the engine, voice, and speech settings")
                    }
                    .padding(.vertical, 4)
                } label: { Text("Create narration audio").accessibilityAddTraits(.isHeader).accessibilityHeading(.h3) }
                    .accessibilityGroup("Create narration audio")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
    }
}

/// Narration issues available after generation and from Overview at any time.
struct NarrationFailuresView: View {
    let report: NarrationFailureReport
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: report.failures.isEmpty && report.warnings.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title)
                    .foregroundStyle(report.failures.isEmpty ? (report.warnings.isEmpty ? Color.green : Color.orange) : Color.red)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(report.title)
                        .font(.headline)
                    Text(report.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            if !report.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Warnings", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    ForEach(report.warnings, id: \.self) { warning in
                        Text(warning)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(.secondary)
                    }
                    Text("Warnings do not count as narration errors and do not block export.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Narration warnings")
            }
            if !report.failures.isEmpty {
                Text("Start and end: HH:MM:SS.mmm (hours:minutes:seconds.milliseconds). Duration is in seconds.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .top, spacing: 12) {
                            Text("AD").frame(width: 40, alignment: .leading)
                            Text("Start").frame(width: 110, alignment: .leading)
                            Text("End").frame(width: 110, alignment: .leading)
                            Text("Duration").frame(width: 85, alignment: .leading)
                            Text("Reason").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.vertical, 8)
                        .accessibilityHidden(true)
                        Divider()
                        ForEach(report.failures) { failure in
                            HStack(alignment: .top, spacing: 12) {
                                Text(String(failure.id)).monospacedDigit()
                                    .frame(width: 40, alignment: .leading)
                                    .accessibilityLabel("AD segment \(failure.id)")
                                Text(NarrationTimeFormat.timestamp(failure.start)).monospacedDigit()
                                    .frame(width: 110, alignment: .leading)
                                    .accessibilityLabel("Start: \(NarrationTimeFormat.spokenTime(failure.start))")
                                Text(NarrationTimeFormat.timestamp(failure.end)).monospacedDigit()
                                    .frame(width: 110, alignment: .leading)
                                    .accessibilityLabel("End: \(NarrationTimeFormat.spokenTime(failure.end))")
                                Text(NarrationTimeFormat.duration(failure.duration)).monospacedDigit()
                                    .frame(width: 85, alignment: .leading)
                                    .accessibilityLabel("Duration: \(NarrationTimeFormat.spokenDuration(failure.duration))")
                                Text(failure.reason)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                                    .accessibilityLabel("Reason: \(failure.reason)")
                            }
                            .padding(.vertical, 8)
                            .accessibilityElement(children: .combine)
                            Divider()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minWidth: 800, minHeight: 240, idealHeight: 340, maxHeight: 420)
                .accessibilityLabel("Narration issues")
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .help("Close this narration review")
            }
        }
        .padding(20)
        .frame(minWidth: 840)
    }
}

/// Dialog detailing how many segments use each narration voice and which segments use a different voice.
struct NarrationVoicesView: View {
    let report: NarrationVoiceReport
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: report.hasDifferentVoices || !report.importedFiles.isEmpty ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.title)
                    .foregroundStyle(report.hasDifferentVoices || !report.importedFiles.isEmpty ? Color.orange : Color.green)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(report.title)
                        .font(.headline)
                    Text(report.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            if !report.importedFiles.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(report.importedFiles, id: \.self) { file in
                            Label(file, systemImage: "waveform")
                                .font(.callout)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                } label: { Text("Imported audio sources").accessibilityAddTraits(.isHeader).accessibilityHeading(.h3) }
            }
            if !report.voiceSummaries.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(report.voiceSummaries) { summary in
                            let segmentText = summary.segmentNumbers.isEmpty
                                ? "0 segments"
                                : "\(summary.count) segment\(summary.count == 1 ? "" : "s") (AD \(summary.segmentNumbers.map(String.init).joined(separator: ", ")))"
                            HStack {
                                Text("\(summary.combinedLabel)\(summary.isDifferentVoice ? " · Different voice" : " · Primary voice")")
                                    .font(.callout.weight(summary.isDifferentVoice ? .semibold : .regular))
                                    .foregroundStyle(summary.isDifferentVoice ? Color.orange : Color.primary)
                                Spacer()
                                Text(segmentText)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                            if summary.id != report.voiceSummaries.last?.id {
                                Divider()
                            }
                        }
                    }
                    .padding(.vertical, 4)
                } label: { Text("Voice usage by segment count").accessibilityAddTraits(.isHeader).accessibilityHeading(.h3) }
            }
            if !report.allSegments.isEmpty {
                if !report.differentSegments.isEmpty {
                    Text("Segments using a different voice: AD \(report.differentSegments.map { String($0.id) }.joined(separator: ", "))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                Text("Start and end: HH:MM:SS.mmm (hours:minutes:seconds.milliseconds). Duration is in seconds.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .top, spacing: 12) {
                            Text("AD").frame(width: 40, alignment: .leading)
                            Text("Start").frame(width: 110, alignment: .leading)
                            Text("End").frame(width: 110, alignment: .leading)
                            Text("Duration").frame(width: 85, alignment: .leading)
                            Text("Voice & Engine").frame(width: 185, alignment: .leading)
                            Text("Details").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.vertical, 8)
                        .accessibilityHidden(true)
                        Divider()
                        ForEach(report.allSegments) { entry in
                            HStack(alignment: .top, spacing: 12) {
                                Text(String(entry.id)).monospacedDigit()
                                    .frame(width: 40, alignment: .leading)
                                    .accessibilityLabel("AD segment \(entry.id)")
                                Text(NarrationTimeFormat.timestamp(entry.start)).monospacedDigit()
                                    .frame(width: 110, alignment: .leading)
                                    .accessibilityLabel("Start: \(NarrationTimeFormat.spokenTime(entry.start))")
                                Text(NarrationTimeFormat.timestamp(entry.end)).monospacedDigit()
                                    .frame(width: 110, alignment: .leading)
                                    .accessibilityLabel("End: \(NarrationTimeFormat.spokenTime(entry.end))")
                                Text(NarrationTimeFormat.duration(entry.duration)).monospacedDigit()
                                    .frame(width: 85, alignment: .leading)
                                    .accessibilityLabel("Duration: \(NarrationTimeFormat.spokenDuration(entry.duration))")
                                Text(entry.combinedLabel)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(width: 185, alignment: .leading)
                                    .foregroundStyle(entry.usesDifferentVoice ? Color.orange : Color.primary)
                                    .accessibilityLabel("Voice: \(entry.combinedLabel)")
                                Text(entry.reason)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .foregroundStyle(entry.usesDifferentVoice ? Color.orange : Color.secondary)
                                    .textSelection(.enabled)
                                    .accessibilityLabel("Details: \(entry.reason)")
                            }
                            .padding(.vertical, 8)
                            .accessibilityElement(children: .combine)
                            Divider()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minWidth: 800, minHeight: 220, idealHeight: 320, maxHeight: 400)
                .accessibilityLabel("Narration voice segments")
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .help("Close this narration review")
            }
        }
        .padding(20)
        .frame(minWidth: 860)
    }
}
