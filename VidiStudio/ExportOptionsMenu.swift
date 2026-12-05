import SwiftUI
import AppKit

enum VideoCaptionOption: Hashable {
    case none
    case closed(content: String)
    case open(content: String)
    case dualClosed

    var arguments: [String] {
        switch self {
        case .none:
            return []
        case .closed(let content):
            return ["--captions", "closed", "--content", content]
        case .open(let content):
            return ["--captions", "open", "--content", content]
        case .dualClosed:
            return ["--captions", "dual-closed"]
        }
    }

    var requiredContents: [String] {
        switch self {
        case .none:
            return []
        case .closed(let content), .open(let content):
            return [content]
        case .dualClosed:
            return ["transcript", "combined"]
        }
    }

    var exportTypeSuffix: String {
        switch self {
        case .none:
            return ""
        case .closed(let content):
            return " with \(content == "combined" ? "AD Transcript" : "Transcript") Closed Captions"
        case .open(let content):
            return " with \(content == "combined" ? "AD Transcript" : "Transcript") Open Captions"
        case .dualClosed:
            return " with Transcript and Descriptive Transcript Closed Captions"
        }
    }
}

enum ADSourceChoice: String, CaseIterable, Identifiable {
    case generated, imported
    var id: Self { self }
    var title: String {
        self == .generated ? "Generated narration" : "Imported AD audio"
    }
}

enum StudioExportAction: Hashable {
    case selectableVideo(captions: VideoCaptionOption, format: String)
    case mixedVideo(captions: VideoCaptionOption, format: String)
    case importedSelectableVideo(captions: VideoCaptionOption, format: String)
    case importedMixedVideo(captions: VideoCaptionOption, format: String)
    case importedDescribedAudio(format: String)
    case closedCaptionVideo(content: String, format: String)
    case dualClosedCaptionVideo(format: String)
    case openCaptionVideo(content: String, format: String)
    case originalAudio(format: String)
    case describedAudio(format: String)
    case narrationAudio(format: String)
    case text(content: String, format: String)
    case webPlayback(audio: String, captions: VideoCaptionOption)

    var command: String {
        switch self {
        case .selectableVideo: return "export-closed-audio-description-video"
        case .mixedVideo: return "export-open-audio-description-video"
        case .importedSelectableVideo, .importedMixedVideo, .importedDescribedAudio: return "combine-imported-audio"
        case .closedCaptionVideo: return "export-closed-caption-video"
        case .dualClosedCaptionVideo: return "export-dual-closed-caption-video"
        case .openCaptionVideo: return "export-open-caption-video"
        case .originalAudio: return "export-original-audio"
        case .describedAudio: return "export-described-audio"
        case .narrationAudio: return "export-audio"
        case .text: return "export-subtitles"
        case .webPlayback: return "export-hls"
        }
    }

    var arguments: [String] {
        switch self {
        case .selectableVideo(let captions, let format), .mixedVideo(let captions, let format):
            return captions.arguments + ["--media-format", format]
        case .importedSelectableVideo(let captions, let format):
            return ["--audio-presentation", "selectable"] + captions.arguments + ["--media-format", format]
        case .importedMixedVideo(let captions, let format):
            return ["--audio-presentation", "open"] + captions.arguments + ["--media-format", format]
        case .importedDescribedAudio(let format):
            return ["--audio-only", "--media-format", format]
        case .closedCaptionVideo(let content, let format), .openCaptionVideo(let content, let format):
            return ["--content", content, "--media-format", format]
        case .dualClosedCaptionVideo(let format), .originalAudio(let format), .describedAudio(let format),
             .narrationAudio(let format):
            return ["--media-format", format]
        case .text(let content, let format):
            return ["--content", content, "--format", format]
        case .webPlayback(let audio, let captions):
            return ["--web-audio", audio] + captions.arguments
        }
    }

    func arguments(replacingExisting: Bool) -> [String] {
        arguments + (replacingExisting ? ["--replace-existing"] : [])
    }

    func targetRelativePath(for project: StudioProject) -> String {
        let descriptor: (type: String, extension: String)
        switch self {
        case .selectableVideo(let captions, let format):
            descriptor = ("Closed Audio Description" + captions.exportTypeSuffix, format)
        case .mixedVideo(let captions, let format):
            descriptor = ("Open Audio Description" + captions.exportTypeSuffix, format)
        case .importedSelectableVideo(let captions, let format):
            descriptor = ("Closed Audio Description" + captions.exportTypeSuffix, format)
        case .importedMixedVideo(let captions, let format):
            descriptor = ("Open Audio Description" + captions.exportTypeSuffix, format)
        case .importedDescribedAudio(let format):
            descriptor = ("Final Audio with Audio Description", format)
        case .closedCaptionVideo(let content, let format):
            descriptor = ("\(content == "combined" ? "AD Transcript" : "Transcript") Closed Caption Video", format)
        case .dualClosedCaptionVideo(let format):
            descriptor = ("Transcript and Descriptive Transcript Closed Caption Video", format)
        case .openCaptionVideo(let content, let format):
            descriptor = ("\(content == "combined" ? "AD Transcript" : "Transcript") Open Caption Video", format)
        case .originalAudio(let format):
            descriptor = ("Original Video Audio", format)
        case .describedAudio(let format):
            descriptor = ("Final Audio with Audio Description", format)
        case .narrationAudio(let format):
            descriptor = ("Narration Audio", format)
        case .text(let content, let format):
            let type = [
                "transcript": "Transcript",
                "summary": "Summary",
                "descriptions": "Descriptions",
                "combined": "AD Transcript",
            ][content] ?? "Text"
            descriptor = (type, format)
        case .webPlayback(let audio, let captions):
            let audioName = [
                "original": "Original Audio",
                "closed-description": "Closed Audio Description",
                "open-description": "Open Audio Description",
            ][audio] ?? "Audio"
            let folderName = Self.portableProjectName(project.name)
                + " - Web Playback - " + audioName + captions.exportTypeSuffix
            return "exports/\(project.languageCode)/\(folderName)"
        }
        return "exports/\(project.languageCode)/\(Self.portableProjectName(project.name)) - \(descriptor.type).\(descriptor.extension)"
    }

    static func portableProjectName(_ rawName: String) -> String {
        let illegal = CharacterSet(charactersIn: "<>:\"/\\|?*").union(.controlCharacters)
        var name = ""
        var replacingIllegalRun = false
        for scalar in rawName.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            if illegal.contains(scalar) {
                if !replacingIllegalRun { name.append("-") }
                replacingIllegalRun = true
            } else {
                name.append(String(scalar))
                replacingIllegalRun = false
            }
        }
        name = name.replacingOccurrences(of: #"\s*-\s*"#, with: " - ", options: .regularExpression)
        name = name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let trimming = CharacterSet(charactersIn: " .-")
        name = name.trimmingCharacters(in: trimming)
        if name.isEmpty { name = "Project" }
        name = String(String.UnicodeScalarView(name.unicodeScalars.prefix(100))).trimmingCharacters(in: trimming)
        return name.isEmpty ? "Project" : name
    }
}

enum ExportCategory: String, CaseIterable, Identifiable {
    case video
    case audio
    case text
    case webPlayback

    var id: Self { self }
    var title: String {
        switch self {
        case .webPlayback: return "Web Playback"
        default: return rawValue.capitalized
        }
    }
    var icon: String {
        switch self {
        case .video: return "film"
        case .audio: return "waveform"
        case .text: return "doc.text"
        case .webPlayback: return "globe"
        }
    }

    static func resolve(path: String) -> Self {
        let fileExtension = URL(fileURLWithPath: path).pathExtension.lowercased()
        if ["mkv", "mp4", "mov", "m4v"].contains(fileExtension) { return .video }
        if ["m4a", "mka", "aac", "mp3", "wav"].contains(fileExtension) { return .audio }
        if fileExtension.isEmpty { return .webPlayback }
        return .text
    }
}

private enum VideoAudioChoice: String, CaseIterable, Identifiable {
    case original
    case closedDescription
    case openDescription

    var id: Self { self }
    var title: String {
        switch self {
        case .original: return "Original Audio Only"
        case .closedDescription: return "Closed Audio Description"
        case .openDescription: return "Open Audio Description"
        }
    }
    var webArgument: String {
        switch self {
        case .original: return "original"
        case .closedDescription: return "closed-description"
        case .openDescription: return "open-description"
        }
    }
}

private enum VideoTranscriptChoice: String, CaseIterable, Identifiable {
    case none
    case transcriptClosed
    case transcriptOpen
    case adTranscriptClosed
    case adTranscriptOpen
    case transcriptAndDescriptiveTranscriptClosed

    var id: Self { self }
    var title: String {
        switch self {
        case .none: return "No Transcript"
        case .transcriptClosed: return "Transcript — Closed Captions"
        case .transcriptOpen: return "Transcript — Open Captions"
        case .adTranscriptClosed: return "AD Transcript — Closed Captions"
        case .adTranscriptOpen: return "AD Transcript — Open Captions"
        case .transcriptAndDescriptiveTranscriptClosed:
            return "Transcript and Descriptive Transcript — Two Closed-Caption Tracks"
        }
    }
    var requiredContents: [String] {
        switch self {
        case .none: return []
        case .transcriptClosed, .transcriptOpen: return ["transcript"]
        case .adTranscriptClosed, .adTranscriptOpen: return ["combined"]
        case .transcriptAndDescriptiveTranscriptClosed: return ["transcript", "combined"]
        }
    }
    var captions: VideoCaptionOption {
        switch self {
        case .none: return .none
        case .transcriptClosed: return .closed(content: "transcript")
        case .transcriptOpen: return .open(content: "transcript")
        case .adTranscriptClosed: return .closed(content: "combined")
        case .adTranscriptOpen: return .open(content: "combined")
        case .transcriptAndDescriptiveTranscriptClosed: return .dualClosed
        }
    }
    var rendersIntoVideo: Bool {
        switch self {
        case .transcriptOpen, .adTranscriptOpen: return true
        default: return false
        }
    }
}

private enum AudioExportChoice: String, CaseIterable, Identifiable {
    case original
    case described
    case narration

    var id: Self { self }
    var title: String {
        switch self {
        case .original: return "Original Video Audio"
        case .described: return "Final Audio with Audio Description"
        case .narration: return "Narration Audio Only"
        }
    }
    func action(format: String) -> StudioExportAction {
        switch self {
        case .original: return .originalAudio(format: format)
        case .described: return .describedAudio(format: format)
        case .narration: return .narrationAudio(format: format)
        }
    }
}

struct ExportDialog: View {
    @Environment(\.dismiss) private var dismiss
    private let initialProject: StudioProject
    let studio: StudioModel?
    var sourceProject: StudioProject { studio?.projects.first(where: { $0.id == initialProject.id }) ?? initialProject }
    var project: StudioProject {
        var value = sourceProject
        let code = exportLanguages.sorted().first ?? value.languageCode
        value.selectedLanguage = code
        for kind in ["transcript", "summary", "descriptions", "adAudio"] {
            let rid = exportSelections[code]?[kind] ?? value.activeLanguageResultID(kind, language: code)
            let payload = value.savedLanguageResults.first { $0.id == rid }?.payload
            switch kind {
            case "transcript": value.transcript = payload?.transcript ?? []
            case "summary": value.summary = payload?.summary ?? ""
            case "descriptions": value.cues = payload?.cues ?? []
            default: value.importedAudioDescription = payload?.importedAudioDescription
            }
        }
        return value
    }
    let busy: Bool
    let perform: (StudioExportAction, Bool) -> Void
    @State private var combineTracks = false
    @State private var trackSelection = MediaTrackSelection()
    @State private var trackAudioFormat = "m4a"
    private var canSelectTracks: Bool { project.hasVideoExportSource && (category == .video || category == .audio) }
    private var selectingTracks: Bool { combineTracks && canSelectTracks }
    @State private var exportLanguages: Set<String>
    @State private var exportSelections: [String: [String: String]] = [:]
    @State private var category: ExportCategory
    @State private var videoFormat = "mkv"
    @State private var audioFormat = "wav"
    @State private var videoAudio = VideoAudioChoice.closedDescription
    @State private var adSource: ADSourceChoice
    @State private var videoTranscript = VideoTranscriptChoice.none
    @State private var audioChoice: AudioExportChoice
    @State private var textContent: String
    @State private var textFormat: String
    @State private var webAudio = VideoAudioChoice.closedDescription
    @State private var webTranscript = VideoTranscriptChoice.none
    @State private var openCaptionAction: StudioExportAction?

    private let textTypes: [(title: String, content: String)] = [
        ("Transcript", "transcript"),
        ("Summary", "summary"),
        ("Descriptions", "descriptions"),
        ("AD Transcript", "combined"),
    ]

    init(project: StudioProject, busy: Bool, studio: StudioModel? = nil, perform: @escaping (StudioExportAction, Bool) -> Void) {
        _exportLanguages = State(initialValue: [project.languageCode])
        self.initialProject = project
        self.studio = studio
        self.busy = busy
        self.perform = perform
        let firstText = project.usesStandaloneYouTubeAudio ? "transcript" : ["transcript", "summary", "descriptions", "combined"]
            .first(where: project.canExportText) ?? "transcript"
        let narrationReady = project.hasCompleteExportNarration()
        let importedReady = project.importedAudioDescription != nil
        let hasFullMix = project.importedAudioDescription?.mode == "fullMix"
        let hasProgramAudio = project.hasProgramAudioForExport
        let preferImportedAudio = importedReady && (!narrationReady || (!hasProgramAudio && hasFullMix))
        let hasAudioExport = project.duration.isFinite && project.duration > 0 && (narrationReady || hasProgramAudio || hasFullMix)
        _category = State(initialValue: project.usesStandaloneYouTubeAudio ? (hasAudioExport ? .audio : .text) : .video)
        _adSource = State(initialValue: preferImportedAudio ? .imported : .generated)
        _videoAudio = State(initialValue: narrationReady || importedReady ? .closedDescription : .original)
        _webAudio = State(initialValue: narrationReady ? .closedDescription : .original)
        _videoTranscript = State(initialValue: !narrationReady && project.canExportText("transcript") ? .transcriptClosed : .none)
        if project.isYouTubeURLProject && !hasProgramAudio && !hasFullMix {
            _audioChoice = State(initialValue: narrationReady ? .narration : .original)
        } else {
            _audioChoice = State(initialValue: narrationReady || importedReady ? .described : .original)
        }
        _textContent = State(initialValue: firstText)
        _textFormat = State(initialValue: firstText == "summary" ? "md" : "srt")
        _openCaptionAction = State(initialValue: nil)
    }

    private var availableCategories: [ExportCategory] {
        project.usesStandaloneYouTubeAudio ? [.audio, .text] : ExportCategory.allCases
    }

    private var audioChoices: [AudioExportChoice] {
        [.original, .described, .narration]
    }

    private func audioAction(for choice: AudioExportChoice) -> StudioExportAction {
        if choice == .described, adSource == .imported {
            return .importedDescribedAudio(format: audioFormat)
        }
        return choice.action(format: audioFormat)
    }

    private var textFormats: [String] {
        project.usesStandaloneYouTubeAudio ? ["srt", "vtt"] : textContent == "summary" ? ["md"] : ["srt", "vtt", "txt", "json"]
    }

    private var selectedAction: StudioExportAction? {
        switch category {
        case .video:
            switch videoAudio {
            case .original:
                switch videoTranscript.captions {
                case .none: return nil
                case .closed(let content): return .closedCaptionVideo(content: content, format: videoFormat)
                case .open(let content): return .openCaptionVideo(content: content, format: videoFormat)
                case .dualClosed: return .dualClosedCaptionVideo(format: videoFormat)
                }
            case .closedDescription:
                return adSource == .imported
                    ? .importedSelectableVideo(captions: videoTranscript.captions, format: videoFormat)
                    : .selectableVideo(captions: videoTranscript.captions, format: videoFormat)
            case .openDescription:
                return adSource == .imported
                    ? .importedMixedVideo(captions: videoTranscript.captions, format: videoFormat)
                    : .mixedVideo(captions: videoTranscript.captions, format: videoFormat)
            }
        case .audio:
            return audioAction(for: audioChoice)
        case .text:
            return .text(content: textContent, format: textFormat)
        case .webPlayback:
            return .webPlayback(audio: webAudio.webArgument, captions: webTranscript.captions)
        }
    }

    private var canSave: Bool {
        guard availableCategories.contains(category) else { return false }
        if selectingTracks { return !busy && trackSelection.valid(media: category == .video ? "video" : "audio") }
        guard !busy, !exportLanguages.isEmpty, let selectedAction else { return false }
        return canPerform(selectedAction)
    }

    var body: some View {
        NavigationSplitView {
            List(availableCategories, selection: $category) { option in
                Label(option.title, systemImage: option.icon)
                    .tag(option)
            }
            .listStyle(.sidebar)
            .navigationTitle("Export")
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 230)
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(category.title)
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader).accessibilityHeading(.h1)
                        .accessibilityAddTraits(.isHeader)
                    Text(project.name)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 8)
                Form {
                    if canSelectTracks {
                        Section {
                            ExportOptionToggle("One File with Selected Tracks", isOn: $combineTracks)
                        }
                    }
                    if selectingTracks {
                        Section {
                            if category == .video {
                                Picker("Format", selection: $videoFormat) { ForEach(["mkv", "mp4", "mov", "m4v"], id: \.self) { Text($0.uppercased()).tag($0) } }
                            } else {
                                Picker("Format", selection: $trackAudioFormat) { ForEach(["m4a", "mka"], id: \.self) { Text($0.uppercased()).tag($0) } }
                            }
                        }
                        MediaTrackSelectionView(project: sourceProject, media: category == .video ? "video" : "audio", selection: $trackSelection)
                    } else {
                    ExportLanguageSelectionView(project: sourceProject, languages: $exportLanguages, selections: $exportSelections)
                    switch category {
                    case .video:
                        Section {
                            Picker("Format", selection: $videoFormat) {
                                ForEach(["mkv", "mp4", "mov", "m4v"], id: \.self) { format in
                                    Text(format.uppercased()).tag(format)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                        Section("Audio") {
                            ExportRadioGroup(
                                title: "Audio included in the video",
                                options: VideoAudioChoice.allCases.map { option in
                                    (option, option.title, canUseVideoAudio(option))
                                },
                                selection: $videoAudio
                            )
                            if videoAudio != .original { adSourcePicker }
                        }
                        Section("Transcript and Captions") {
                            ExportRadioGroup(
                                title: "Transcript included in the video",
                                options: VideoTranscriptChoice.allCases.map { option in
                                    (option, option.title, option.requiredContents.allSatisfy(project.canExportText) && (option != .none || videoAudio != .original))
                                },
                                selection: $videoTranscript
                            )
                        }
                    case .audio:
                        Section {
                            Picker("Format", selection: $audioFormat) {
                                ForEach(["wav", "mp3", "m4a"], id: \.self) { format in
                                    Text(format.uppercased()).tag(format)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                        Section("Audio") {
                            ExportRadioGroup(
                                title: "Audio to save",
                                options: audioChoices.map { option in
                                    (option, option.title, canPerform(audioAction(for: option)))
                                },
                                selection: $audioChoice
                            )
                            if audioChoice == .described { adSourcePicker }
                            if project.isYouTubeURLProject && !project.hasLocalProgramAudioForExport {
                                Text(project.canDownloadYouTubeSoundtrack ? "Original audio source: YouTube" :
                                    "For original audio, import an audio file or attach a matching video with sound in Project Settings.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    case .text:
                        Section("Text Content") {
                            ExportRadioGroup(
                                title: "Content",
                                options: textTypes.filter { !project.usesStandaloneYouTubeAudio || $0.content == "transcript" }.map { option in
                                    (option.content, option.title, project.canExportText(option.content))
                                },
                                selection: $textContent
                            )
                            Picker("Format", selection: $textFormat) {
                                ForEach(textFormats, id: \.self) { format in
                                    Text(format == "md" ? "Markdown" : format.uppercased()).tag(format)
                                }
                            }
                        }
                    case .webPlayback:
                        Section("Audio") {
                            ExportRadioGroup(
                                title: "Audio included in Web Playback",
                                options: VideoAudioChoice.allCases.map { option in
                                    (option, option.title, canUseVideoAudio(option))
                                },
                                selection: $webAudio
                            )
                        }
                        Section("Transcript and Captions") {
                            ExportRadioGroup(
                                title: "Transcript included in Web Playback",
                                options: VideoTranscriptChoice.allCases.map { option in
                                    (option, option.title, option.requiredContents.allSatisfy(project.canExportText))
                                },
                                selection: $webTranscript
                            )
                        }
                    }
                    }
                }
                .formStyle(.grouped)
                Divider()
                HStack {
                    Button("Export Help", systemImage: "questionmark.circle") {
                        StudioHelp.open(anchor: "exports")
                    }
                    .labelStyle(.iconOnly)
                    .help("Open Export Help")
                    .accessibilityHint("Opens the Export your work topic in VidiStudio Help")
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .help("Close Export without creating a file")
                    ConnectivityBanner()
                    Button("Save", systemImage: "square.and.arrow.down") { save() }
                        .keyboardShortcut(.defaultAction)
                        .help("Create the selected export in the project's exports folder")
                        .disabled(!canSave)
                }
                .padding(20)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(width: 800, height: 560)
        .smoothPresentation()
        .onChange(of: textContent) {
            if !textFormats.contains(textFormat) {
                textFormat = textFormats[0]
            }
        }
        .alert(
            "Open Captions May Change Video Quality",
            isPresented: Binding(
                get: { openCaptionAction != nil },
                set: { if !$0 { openCaptionAction = nil } }
            ),
            presenting: openCaptionAction
        ) { action in
            Button("Cancel", role: .cancel) {
                openCaptionAction = nil
            }
            Button("Use Closed Captions") {
                openCaptionAction = nil
                preferClosedCaptions()
            }
            .keyboardShortcut(.defaultAction)
            Button("Export with Open Captions") {
                openCaptionAction = nil
                continueSaving(action)
            }
        }

    }

    private var hasGeneratedADSource: Bool { project.hasCompleteExportNarration() }
    private var hasImportedADSource: Bool { project.importedAudioDescription != nil }

    @ViewBuilder
    private var adSourcePicker: some View {
        if hasImportedADSource && hasGeneratedADSource {
            Picker("Audio Description source", selection: $adSource) {
                ForEach(ADSourceChoice.allCases) { source in
                    Text(source.title).tag(source)
                }
            }
            .pickerStyle(.menu)
            .help("Choose whether the described track uses generated narration or the imported AD audio")

        } else if hasImportedADSource {
            Label("Using imported AD audio (\(project.importedADAudioModeLabel))", systemImage: "square.and.arrow.down")
                .font(.caption)
                .help("The imported AD audio is the only described source in this project")
        } else if !hasGeneratedADSource {
            Text("Generate narration or import AD audio to export a described track.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func canUseVideoAudio(_ choice: VideoAudioChoice) -> Bool {
        guard project.hasVideoExportSource else { return false }
        if choice == .original { return true }
        return project.hasCompleteExportNarration() || project.importedAudioDescription != nil
    }

    private func canPerform(_ action: StudioExportAction) -> Bool {
        guard OnlineRequirements.services(action.command, project: project, settings: studio?.settings ?? StudioSettings(), extra: action.arguments)
            .allSatisfy({ ConnectivityService.shared.available($0) }) else { return false }
        if project.usesStandaloneYouTubeAudio, case .text(let kind, let format) = action,
           kind != "transcript" || !["srt", "vtt"].contains(format) { return false }
        if project.isYouTubeURLProject, !project.duration.isFinite || project.duration <= 0 {
            switch action {
            case .originalAudio, .describedAudio, .narrationAudio, .importedDescribedAudio: return false
            default: break
            }
        }
        switch action {
        case .selectableVideo(let captions, _), .mixedVideo(let captions, _):
            guard project.hasVideoExportSource, project.hasCompleteExportNarration(), !project.hasDescriptionTimingIssues else { return false }
            return captions.requiredContents.allSatisfy(project.canExportText)
        case .importedSelectableVideo(let captions, _), .importedMixedVideo(let captions, _):
            guard project.hasVideoExportSource, project.importedAudioDescription != nil, !project.hasDescriptionTimingIssues else { return false }
            return captions.requiredContents.allSatisfy(project.canExportText)
        case .importedDescribedAudio:
            return project.importedAudioDescription != nil && !project.hasDescriptionTimingIssues
                && (!project.isYouTubeURLProject || project.hasProgramAudioForExport || project.importedAudioDescription?.mode == "fullMix")
        case .closedCaptionVideo(let content, _), .openCaptionVideo(let content, _):
            return project.hasVideoExportSource && project.canExportText(content)
        case .dualClosedCaptionVideo:
            return project.hasVideoExportSource && project.canExportText("transcript")
                && project.canExportText("combined")
        case .originalAudio:
            return project.hasProgramAudioForExport
        case .describedAudio:
            return project.hasCompleteExportNarration() && !project.hasDescriptionTimingIssues
                && (!project.isYouTubeURLProject || project.hasProgramAudioForExport)
        case .narrationAudio:
            return project.hasCompleteExportNarration()
        case .text(let content, _):
            return project.canExportText(content)
        case .webPlayback(let audio, let captions):
            let choice: VideoAudioChoice = audio == "original" ? .original : .closedDescription
            guard canUseVideoAudio(choice) else { return false }
            return captions.requiredContents.allSatisfy(project.canExportText)
        }
    }

    private func save() {
        if let action = selectedAction, let studio, !studio.requireInternet(action.command, project: project, extra: action.arguments) { return }
        if selectingTracks { saveSelectedTracks(); return }
        guard canSave, let selectedAction else { return }
        let selectedTranscript = category == .webPlayback ? webTranscript : videoTranscript
        if (category == .video || category == .webPlayback) && selectedTranscript.rendersIntoVideo {
            openCaptionAction = selectedAction
            return
        }
        continueSaving(selectedAction)
    }

    private func saveSelectedTracks() {
        guard canSave, let studio else { return }
        let media = category == .video ? "video" : "audio"
        let format = category == .video ? videoFormat : trackAudioFormat
        let plan = trackSelection.plan(media: media, format: format)
        submitJobs([["command": "export-selected-tracks", "trackPlan": plan, "replaceExisting": false]])
    }

    private func continueSaving(_ action: StudioExportAction) {
        guard !busy, canPerform(action), !exportLanguages.isEmpty else { return }
        guard let studio else { dismiss(); perform(action, false); return }
        var options: [String: Any] = [:]
        var index = 0
        while index < action.arguments.count {
            let argument = action.arguments[index]
            let key = String(argument.dropFirst(2)).replacingOccurrences(of: "-", with: "_")
            if index + 1 < action.arguments.count && !action.arguments[index + 1].hasPrefix("--") {
                options[key] = action.arguments[index + 1]; index += 2
            } else { options[key] = true; index += 1 }
        }
        let jobs: [[String: Any]] = exportLanguages.sorted().map { code in
            var ids: [String: String] = [:]
            for kind in ["transcript", "summary", "descriptions", "adAudio"] {
                let rid = exportSelections[code]?[kind] ?? sourceProject.activeLanguageResultID(kind, language: code)
                if !rid.isEmpty { ids[kind] = rid }
            }
            return ["language": code, "resultIDs": ids, "command": action.command,
                    "options": options, "projectName": sourceProject.name, "replaceExisting": false]
        }
        submitJobs(jobs, action: action)
    }

    private func submitJobs(_ initialJobs: [[String: Any]], action: StudioExportAction? = nil) {
        guard let studio else { return }
        var jobs = initialJobs
        // Freeze names and result IDs before asking about existing destinations.
        var collisions: [(Int, String)] = []
        for (index, job) in jobs.enumerated() {
            if job["command"] as? String == "export-selected-tracks" {
                let media = category == .video ? "video" : "audio"
                let path = trackSelection.path(project: sourceProject, media: media, format: category == .video ? videoFormat : trackAudioFormat)
                if sourceProject.hasFile(path) { collisions.append((index, path)) }
                continue
            }
            let code = job["language"] as! String
            let ids = job["resultIDs"] as! [String: String]
            var target = sourceProject
            target.selectedLanguage = code
            let prefix = String(String.UnicodeScalarView(sourceProject.name.unicodeScalars.prefix(40)))
            let suffix = ids.values.map { String($0.prefix(8)) }.sorted().joined(separator: "-").replacingOccurrences(of: "-", with: ".")
            target.name = prefix + " [" + OutputLanguage.title(code) + (suffix.isEmpty ? "" : " " + suffix) + "]"
            let options = job["options"] as? [String: Any] ?? [:]
            let outputAction = job["command"] as? String == "export-subtitles"
                ? StudioExportAction.text(content: options["content"] as? String ?? "transcript", format: options["format"] as? String ?? "srt") : action!
            let path = outputAction.targetRelativePath(for: target)
            let legacyExists = sourceProject.exports.contains { old in
                let oldCode = sourceProject.exportResults?[old]?.language ?? (old.split(separator: "/").count > 2 ? String(old.split(separator: "/")[1]) : "auto")
                return oldCode == code && URL(fileURLWithPath: old).lastPathComponent == URL(fileURLWithPath: path).lastPathComponent && sourceProject.hasFile(old)
            }
            if sourceProject.hasFile(path) || legacyExists { collisions.append((index, path)) }
        }
        if !collisions.isEmpty {
            let alert = NSAlert()
            alert.messageText = collisions.count == 1 ? "Replace Existing Export?" : "Replace Existing Exports?"
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: min(200, 36 + collisions.count * 36)))
            scroll.hasVerticalScroller = true
            let list = NSTextView(frame: scroll.bounds)
            list.isEditable = false
            list.string = collisions.map { $0.1 }.joined(separator: "\n")
            list.setAccessibilityLabel("Existing export destinations")
            scroll.documentView = list
            alert.accessoryView = scroll
            alert.addButton(withTitle: "Replace Existing")
            alert.addButton(withTitle: "Skip Existing")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            let choice = alert.runModal()
            guard choice != .alertThirdButtonReturn else { return }
            if choice == .alertFirstButtonReturn {
                for (index, _) in collisions { jobs[index]["replaceExisting"] = true }
            }
        }
        studio.executeResultRequest("export-batch", request: ["jobs": jobs], project: sourceProject)
        dismiss()
    }

    private func preferClosedCaptions() {
        if category == .webPlayback {
            switch webTranscript {
            case .transcriptOpen: webTranscript = .transcriptClosed
            case .adTranscriptOpen: webTranscript = .adTranscriptClosed
            default: break
            }
        } else {
            switch videoTranscript {
            case .transcriptOpen: videoTranscript = .transcriptClosed
            case .adTranscriptOpen: videoTranscript = .adTranscriptClosed
            default: break
            }
        }
    }
}

struct ProjectExportButton: View {
    let project: StudioProject
    let busy: Bool
    let showDialog: () -> Void

    var body: some View {
        Button("Export…", systemImage: "square.and.arrow.up", action: showDialog)
        .disabled(busy)
        .help("Choose video, audio, or text export options for \(project.name) (Command-Shift-E in the project editor)")
        .accessibilityHint("Opens Export options. In the project editor, you can also press Command Shift E.")
    }
}

struct ActiveExportProgressView: View {
    private var registry = ExportSessionRegistry.shared

    var body: some View {
        VStack(spacing: 0) {
            ForEach(registry.sessions) { ExportProgressBanner(activity: $0) }
        }
    }
}

struct ExportProgressBanner: View {
    let activity: ExportSession

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
                .accessibilityLabel("Export in progress")
                .accessibilityValue(activity.projectName)

            VStack(alignment: .leading, spacing: 2) {
                Text("Exporting \(activity.projectName)…")
                    .font(.headline)
                    .lineLimit(1)
                Text(activity.cancelling ? "Stopping the export…" : activity.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                HStack {
                    ProgressView(value: activity.fraction)
                        .progressViewStyle(.linear)
                        .accessibilityLabel("Export progress for \(activity.projectName)")
                    if let fraction = activity.fraction {
                        Text("\(Int(fraction * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer(minLength: 12)

            Button(activity.cancelling ? "Cancelling…" : "Cancel Export", systemImage: "stop.circle", action: activity.cancel)
                .help(activity.cancelling ? "The export is stopping" : "Stop this export. Completed exports remain available.")
                .disabled(activity.cancelling || !activity.canCancel)
                .fixedSize()
                .accessibilityHint("Stops the current export. Finished exports already saved remain available.")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
    }
}
