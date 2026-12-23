import SwiftUI

enum GeneratedContentComponent: String, CaseIterable, Identifiable, Hashable {
    case transcript
    case summary
    case descriptions
    case narration
    case thumbnails
    case exports
    case history

    var id: String { rawValue }

    var title: String {
        switch self {
        case .transcript: return "Transcript"
        case .summary: return "Summary"
        case .descriptions: return "AD Descriptions"
        case .narration: return "Narration Audio"
        case .thumbnails: return "Thumbnails"
        case .exports: return "Exports"
        case .history: return "Segment Undo History"
        }
    }

    var explanation: String {
        switch self {
        case .transcript: return "Removes transcript dialogue, including those rows from AD Transcript."
        case .summary: return "Removes the generated video summary."
        case .descriptions: return "Removes every AD segment, its narration, and its rows from AD Transcript."
        case .narration: return "Removes synthesized audio while keeping AD text and timing."
        case .thumbnails: return "Removes generated timeline thumbnails."
        case .exports: return "Removes generated subtitle, audio, and video exports."
        case .history: return "Removes the saved transcript and AD segment undo and redo states."
        }
    }

    func hasContent(in project: StudioProject) -> Bool {
        switch self {
        case .transcript:
            return project.hasGeneratedTranscript
        case .summary:
            return !project.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || project.summaryGenerated == true
        case .descriptions:
            return !project.cues.isEmpty || project.descriptionsGenerated == true
        case .narration:
            return project.cues.contains { $0.audio != nil }
        case .thumbnails:
            return !project.thumbnails.isEmpty
        case .exports:
            return !project.exports.isEmpty || project.directoryHasContent("exports")
        case .history:
            return !(project.undoStack ?? []).isEmpty || !(project.redoStack ?? []).isEmpty
                || !(project.transcriptUndoStack ?? []).isEmpty || !(project.transcriptRedoStack ?? []).isEmpty
        }
    }
}

struct GeneratedContentDeletionView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var studio: StudioModel
    let project: StudioProject
    var initialExportPath: String? = nil
    @State private var dialogSize = CGSize(width: 680, height: 520)
    @State private var language = "all"
    @State private var selection: Set<String> = []
    @State private var components: Set<String> = []
    @State private var exportPaths: Set<String> = []
    private let contentKinds = ["transcript", "summary", "descriptions", "adAudio", "narration", "history", "thumbnails"]
    private func selectAllContentTypes() {
        components.remove("narration")
        components.formUnion(contentKinds.filter { $0 != "narration" })
    }
    private var results: [SavedLanguageResult] {
        project.savedLanguageResults.filter { result in
            (language == "all" || result.language == language) && (components.contains(result.kind)
                || (components.contains("narration") && result.kind == "descriptions")
                || (components.contains("history") && ["transcript", "descriptions"].contains(result.kind)))
        }
    }
    private var exports: [String] {
        project.exports.filter { language == "all" || (project.exportResults?[$0]?.matches(language) ?? (language == "auto")) }
    }
    private var request: [String: Any] {
        var request: [String: Any] = ["resultIDs": Array(selection), "components": Array(components), "exportPaths": Array(exportPaths)]
        if components.contains("youtubePlaybackVideo"), let asset = project.youtubePlaybackVideo {
            request["playbackVideoPath"] = asset.path
        }
        if components.contains("originalAudio"), let asset = project.originalAudio {
            request["originalAudioPath"] = asset.path
        }
        return request
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Delete Content by Language").font(.title2.bold()).accessibilityAddTraits(.isHeader).accessibilityHeading(.h1)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            Picker("Language filter", selection: $language) {
                Text("All Languages").tag("all")
                ForEach(project.deletionLanguages, id: \.self) { code in
                    Text(OutputLanguage.title(code)).tag(code)
                }
            }.pickerStyle(.menu)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Content types").font(.headline).accessibilityAddTraits(.isHeader).accessibilityHeading(.h2)
                        Spacer()
                        Button("Select All", systemImage: "checkmark.square", action: selectAllContentTypes)
                            .accessibilityLabel("Select All Content Types")
                            .accessibilityIdentifier("delete-select-all-types")
                            .contextMenu {
                                Button("Select All Content Types", systemImage: "checkmark.square", action: selectAllContentTypes)
                            }
                    }
                    ForEach(contentKinds, id: \.self) { kind in
                        Toggle(deletionTitle(kind), isOn: componentMembership(kind))

                    }
                    if project.isYouTubeURLProject {
                        Divider()
                        Text("Project attachments").font(.headline).accessibilityAddTraits(.isHeader).accessibilityHeading(.h2)
                        attachmentToggle("originalAudio", identifier: "delete-original-audio", filename: project.originalAudio?.sourceName)
                        attachmentToggle("youtubePlaybackVideo", identifier: "delete-local-playback-video", filename: project.youtubePlaybackVideo?.sourceName)
                    }
                    Divider()
                    HStack {
                        Text("Saved results").font(.headline).accessibilityAddTraits(.isHeader).accessibilityHeading(.h2)
                        Spacer()
                        Button("Select Visible Results") { selection.formUnion(results.map(\.id)) }
                    }
                    ForEach(results) { result in
                        let option = SavedResultOption(result: result, project: project,
                            selected: result.state == "saved" && project.activeLanguageResultID(result.kind, language: result.language) == result.id,
                            includesKind: true, includesLanguage: true, includesDraft: true,
                            currentSelectionLabel: "Selected (current saved result)")
                        Toggle(isOn: membership(result.id, in: $selection)) { option }
                            .accessibilityLabel(option.spokenLabel)
                            .accessibilityIdentifier("delete-saved-result-" + result.id)
                    }
                    Divider()
                    Text("Optional exports").font(.headline).accessibilityAddTraits(.isHeader).accessibilityHeading(.h2)
                    ForEach(exports, id: \.self) { path in
                        Toggle(URL(fileURLWithPath: path).lastPathComponent, isOn: membership(path, in: $exportPaths))
                    }
                }
            }
            Text("Selected: \(selection.count) results, \(exportPaths.count) exports")
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Delete Selected…", role: .destructive) {
                    let reviewedRequest = request
                    studio.previewResultDeletion(request: reviewedRequest, project: project) { preview in
                        let types = components.sorted().map(deletionTitle).joined(separator: ", ")
                        let details = types.isEmpty ? preview.text : preview.text + "\nContent types: " + types
                        guard DeletionConfirmation.ask("Delete selected content permanently?", message: details, action: "Delete Selected") else { return }
                        studio.executeResultRequest("delete-results", request: reviewedRequest, project: project)
                        dismiss()
                    }
                }
                .disabled(studio.busy || ((selection.isEmpty || components.isEmpty) && exportPaths.isEmpty && components.isDisjoint(with: ["thumbnails", "originalAudio", "youtubePlaybackVideo"])))
            }.fixedSize(horizontal: false, vertical: true).layoutPriority(1)
        }.padding(24)
        .frame(width: min(680, dialogSize.width), height: min(650, dialogSize.height))
        .background(SegmentDialogViewport(size: $dialogSize).frame(width: 0, height: 0))
        .onAppear {
            if let initialExportPath {
                exportPaths = project.exports.contains(initialExportPath) ? [initialExportPath] : []
            } else if let component = studio.languageDeletionComponent {
                components = [component.rawValue]
                let kind = component == .narration || component == .history ? "descriptions" : component.rawValue
                language = component == .thumbnails || component == .exports || !project.deletionLanguages.contains(project.languageCode) ? "all" : project.languageCode
                if component == .exports { exportPaths = Set(project.exports) }
                let id = project.activeLanguageResultID(kind)
                if !id.isEmpty { selection = [id] }
            }
        }
        .onChange(of: components) { _, _ in selection.formIntersection(results.map(\.id)) }
        .onChange(of: language) { _, _ in
            selection.formIntersection(results.map(\.id))
            exportPaths.formIntersection(exports)
        }

    }
    private func deletionTitle(_ kind: String) -> String {
        switch kind {
        case "descriptions": "Description Segments and Audio"
        case "narration": "Description Audio Only (Keep Segments)"
        case "history": "Segment Undo History Only"
        case "thumbnails": "Thumbnails (Entire Project)"
        case "originalAudio": "Original Audio File"
        case "youtubePlaybackVideo": "Local Playback Video"
        default: SavedLanguageResult.kindTitle(kind)
        }
    }
    private func attachmentToggle(_ kind: String, identifier: String, filename: String?) -> some View {
        Toggle(deletionTitle(kind), isOn: componentMembership(kind))
            .accessibilityIdentifier(identifier)
            .help(filename ?? "No saved attachment")
            .disabled(filename == nil)
            .contextMenu {
                Button(deletionTitle(kind), systemImage: components.contains(kind) ? "checkmark.square" : "square") {
                    components.formSymmetricDifference([kind])
                }
                .disabled(filename == nil)
            }
    }
    private func componentMembership(_ kind: String) -> Binding<Bool> {
        Binding(get: { components.contains(kind) }, set: { enabled in
            if enabled {
                if kind == "descriptions" { components.remove("narration") }
                if kind == "narration" { components.remove("descriptions") }
                components.insert(kind)
            } else { components.remove(kind) }
        })
    }
    private func membership(_ value: String, in values: Binding<Set<String>>) -> Binding<Bool> {
        Binding(get: { values.wrappedValue.contains(value) }, set: {
            if $0 { values.wrappedValue.insert(value) } else { values.wrappedValue.remove(value) }
        })
    }
}
