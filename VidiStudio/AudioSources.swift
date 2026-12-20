import SwiftUI
import AppKit

extension StudioModel {
    func importOriginalAudio(_ file: URL?, into project: StudioProject, playback: Bool? = nil,
                             transcription: Bool? = nil, replaceExisting: Bool = false,
                             completion: ((StudioProject?) -> Void)? = nil) {
        guard !busy, project.allowsOriginalAudioImport else { completion?(nil); return }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("audio-inspection-\(UUID()).json")
        var arguments = ["--output", output.path]
        if let file { arguments += ["--input", file.path] }
        execute("inspect-original-audio", extra: arguments, project: project) { result in
            defer { try? FileManager.default.removeItem(at: output) }
            guard result != nil, let data = try? Data(contentsOf: output),
                  let inspection = try? JSONDecoder().decode(OriginalAudioInspection.self, from: data) else {
                completion?(nil); return
            }
            var accepted = false
            if inspection.status != "matched" {
                switch ImportDecision.show(
                    title: inspection.status == "unverified" ? "Duration Could Not Be Verified" : "Audio Duration Does Not Match",
                    message: inspection.sourceName + "\n\n" + inspection.warning,
                    alternative: "Choose Another File"
                ) {
                case .proceed: accepted = true
                case .alternative:
                    if let chosen = ImportFileKind.originalAudio.choose() {
                        self.importOriginalAudio(chosen, into: project, playback: playback, transcription: transcription,
                                                 replaceExisting: replaceExisting, completion: completion)
                    } else { completion?(nil) }
                    return
                default: completion?(nil); return
                }
            }
            if file != nil, project.originalAudio != nil, !replaceExisting {
                guard ImportDecision.show(title: "Replace Imported Original Audio?",
                    message: "Replace \(project.originalAudio?.sourceName ?? "the existing file") with \(inspection.sourceName)?") == .proceed
                else { completion?(nil); return }
            }
            var extra: [String] = []
            extra += ["--expected-audio-sha256", inspection.sha256, "--expected-video-duration", String(inspection.videoDuration ?? 0)]
            if let file { extra += ["--input", file.path, "--replace-existing"] }
            if accepted { extra.append("--allow-audio-mismatch") }
            if let playback { extra += ["--playback-audio-source", playback ? "imported" : "youtube"] }
            if let transcription { extra += ["--transcription-audio-source", transcription ? "imported" : "youtube"] }
            self.execute(file == nil ? "confirm-original-audio" : "import-original-audio", extra: extra, project: project, completion: completion)
        }
    }
}

struct YouTubeAudioSourceControls: View {
    @Bindable var studio: StudioModel
    let project: StudioProject
    var compact = false
    var showsSection = true

    private var current: StudioProject { studio.projects.first(where: { $0.id == project.id }) ?? project }
    private var sources: AudioSourceSettings { current.audioSources ?? AudioSourceSettings() }

    var body: some View {
        if current.allowsOriginalAudioImport {
            ProjectAudioSourcesSection(showsSection: showsSection) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(current.originalAudio.map { "Imported audio: \($0.sourceName)" } ?? "No original audio file imported")
                        .font(.caption).textSelection(.enabled)
                    sourcePicker("Playback audio", key: "--playback-audio-source", value: sources.playback, youtube: "YouTube audio")
                    sourcePicker("Transcription source", key: "--transcription-audio-source", value: sources.transcription, youtube: "YouTube video")
                    Text("Playing: \(sources.playback == "imported" ? "Imported audio: \(current.originalAudio?.sourceName ?? "Missing file")" : "YouTube audio")")
                        .font(.caption)
                    Text("AD audio available: \(current.importedAudioDescription.map { "Imported AD audio: \($0.sourceName)" } ?? "Generated narration")")
                        .font(.caption)
                    if !current.transcript.isEmpty, let source = current.transcriptAudioSource {
                        Text("Existing transcript audio: \(source.origin == "youtube" ? "YouTube video" : source.label)").font(.caption)
                    }
                    if let asset = current.originalAudio {
                        if !current.hasFile(asset.path) {
                            Label("Imported original audio is missing. Choose Audio File to repair it.", systemImage: "exclamationmark.triangle").font(.caption)
                        } else if asset.needsConfirmation(videoDuration: current.duration) {
                            Label("Audio timing needs confirmation", systemImage: "exclamationmark.triangle").font(.caption)
                            Button("Review Audio Timing…") { studio.importOriginalAudio(nil, into: current) }
                        } else if current.duration <= 0 {
                            Text("Duration could not be verified; imported with your confirmation.").font(.caption)
                        } else if abs(asset.duration - current.duration) > 0.100000001 {
                            Text("Different audio duration accepted for this video.").font(.caption)
                        } else {
                            Text("Audio duration matches the video.").font(.caption)
                        }
                    }
                    HStack {
                        Button("Choose Audio File…") {
                            if let file = ImportFileKind.originalAudio.choose() {
                                let alert = NSAlert()
                                alert.messageText = "Use imported original audio"
                                alert.informativeText = "Choose how to use \(file.lastPathComponent). Transcription can be selected separately below."
                                alert.addButton(withTitle: "Keep YouTube playback audio")
                                alert.addButton(withTitle: "Play the imported audio")
                                alert.addButton(withTitle: "Cancel")
                                let answer = alert.runModal()
                                guard answer != .alertThirdButtonReturn else { return }
                                studio.importOriginalAudio(file, into: current, playback: answer == .alertSecondButtonReturn)
                            }
                        }
                        if current.originalAudio != nil {
                            Button("Remove Original Audio…", systemImage: "trash") { studio.removeYouTubeOriginalAudio(current) }
                        }
                    }
                }
                .contextMenu {
                    if current.originalAudio != nil {
                        Button("Remove Original Audio…", systemImage: "trash") { studio.removeYouTubeOriginalAudio(current) }
                            .disabled(!studio.canChangeYouTubePlaybackVideo(current))
                    }
                }
                .disabled(studio.busy)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func sourcePicker(_ title: String, key: String, value: String, youtube: String) -> some View {
        Picker(title, selection: Binding(get: { value }, set: { selected in
            studio.execute("set-audio-sources", extra: [key, selected], project: current)
        })) {
            Text(youtube).tag("youtube")
            if let asset = current.originalAudio {
                Text("Imported audio: \(asset.sourceName)").tag("imported")
            }
        }
        .accessibilityLabel(title)
    }
}

struct OriginalAudioImportFields: View {
    @Binding var selection: ImportAssetSelection
    var iconOnlyRemoval = false
    var canChoose = true
    var blockedMessage = "Remove the local playback video to import original audio."

    private func chooseAudio() {
        guard canChoose, let file = ImportFileKind.originalAudio.choose() else { return }
        selection.originalAudio = file
    }

    private func removeSelection() {
        guard selection.originalAudio != nil else { return }
        selection.originalAudio = nil
        selection.originalAudioPlayback = false
        selection.originalAudioTranscription = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(selection.originalAudio?.lastPathComponent ?? (canChoose ? "No original audio file selected" : blockedMessage))
                    .lineLimit(2).textSelection(.enabled)
                Spacer()
                Button("Choose Audio File…", systemImage: "waveform", action: chooseAudio)
                    .disabled(!canChoose)
                    .accessibilityIdentifier("choose-original-audio")
                if selection.originalAudio != nil {
                    let remove = Button("Remove Selection", systemImage: "xmark", action: removeSelection)
                        .accessibilityLabel("Remove Selection")
                        .help("Remove Selection")
                        .accessibilityIdentifier("clear-original-audio")
                    if iconOnlyRemoval {
                        remove.labelStyle(.iconOnly)
                    } else {
                        remove
                    }
                }
            }
            .contextMenu {
                Button("Choose Audio File…", systemImage: "waveform", action: chooseAudio).disabled(!canChoose)
                if selection.originalAudio != nil {
                    Button("Remove Selection", systemImage: "xmark", action: removeSelection)
                }
            }
            if canChoose, selection.originalAudio != nil {
                sourceChoices("Use original audio", id: "original-audio-playback", useFile: $selection.originalAudioPlayback,
                              youtube: "Keep YouTube playback audio", imported: "Play the imported audio")
                sourceChoices("Transcription source", id: "original-audio-transcription", useFile: $selection.originalAudioTranscription,
                              youtube: "YouTube video", imported: "Chosen original audio file")
            }
        }
    }

    private func sourceChoices(_ title: String, id: String, useFile: Binding<Bool>, youtube: String, imported: String) -> some View {
        Picker(title, selection: useFile) {
            Text(youtube).tag(false)
            Text(imported).tag(true)
        }
        .pickerStyle(.radioGroup)
        .accessibilityIdentifier(id)
        .contextMenu {
            Picker(title, selection: useFile) {
                Label(youtube, systemImage: "play.rectangle").tag(false)
                Label(imported, systemImage: "waveform").tag(true)
            }
            .pickerStyle(.inline)
        }
    }
}

private struct ProjectAudioSourcesSection<Content: View>: View {
    let showsSection: Bool
    @ViewBuilder var content: () -> Content
    var body: some View {
        if showsSection { InspectorSection("Audio sources") { content() } }
        else { content() }
    }
}
