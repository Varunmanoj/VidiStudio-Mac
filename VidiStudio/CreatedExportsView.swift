import SwiftUI

struct CreatedExportsView: View {
    @Bindable var studio: StudioModel
    let project: StudioProject
    @State private var resultFilter = "all"
    @State private var selectedExport: ExportSelection?

    private var filteredPaths: [String] {
        project.exports.filter { path in
            project.languagesForExport(path).contains(project.languageCode)
            && (resultFilter == "all" || project.exportResults?[path]?.resultIDs.values.contains(resultFilter) == true)
        }
    }
    private var languageGroups: [String] {
        Array(Set(filteredPaths.map(project.languageGroupForExport))).sorted {
            $0 == "multilingual" ? $1 != "multilingual" : $1 == "multilingual" ? false : OutputLanguage.title($0) < OutputLanguage.title($1)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Created Exports")
                .font(.headline)
                .accessibilityAddTraits(.isHeader).accessibilityHeading(.h3)

            Picker("Saved result filter", selection: $resultFilter) {
                Text("All Saved Results").tag("all")
                ForEach(project.savedLanguageResults.filter { $0.language == project.languageCode }) { result in
                    Text("\(OutputLanguage.title(result.language)) · \(result.kindTitle) · \(result.title)").tag(result.id)
                }
            }.pickerStyle(.menu)
            if filteredPaths.isEmpty {
                Text("No matching exports in \(OutputLanguage.title(project.languageCode)).").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(languageGroups, id: \.self) { group in
                VStack(alignment: .leading, spacing: 8) {
                    Text(group == "multilingual" ? "Multilingual" : OutputLanguage.title(group))
                        .font(.subheadline.bold())
                        .accessibilityAddTraits(.isHeader).accessibilityHeading(.h3)
                    ForEach(ExportCategory.allCases) { kind in
                        let paths = filteredPaths.filter { project.languageGroupForExport($0) == group && ExportCategory.resolve(path: $0) == kind }
                        if !paths.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Label(kind == .text ? "Text and Subtitles" : kind.title, systemImage: kind.icon)
                                    .font(.caption.bold())
                                    .accessibilityAddTraits(.isHeader).accessibilityHeading(.h3)
                                ForEach(paths, id: \.self) { path in
                                    VStack(alignment: .leading, spacing: 3) {
                                        exportRow(path: path, kind: kind)
                                        if group == "multilingual" {
                                            Text(project.languagesForExport(path).map(OutputLanguage.title).joined(separator: ", "))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(group == "multilingual" ? "Multilingual exports" : "\(OutputLanguage.title(group)) exports")
            }
        }
        .onChange(of: project.languageCode) { resultFilter = "all" }
        .sheet(item: $selectedExport) { selection in
            ExportInformationView(studio: studio, project: project, selection: selection)
        }
    }

    private func exportRow(path: String, kind: ExportCategory) -> some View {
        let filename = URL(fileURLWithPath: path).lastPathComponent
        var isDirectory: ObjCBool = false
        if let url = project.url(path) {
            _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        }
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
            Label(filename, systemImage: kind.icon)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(filename)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let source = project.exportAudioSources?[path] {
                    Text(source.label).font(.caption).foregroundStyle(.secondary)
                    if let name = source.adSourceName { Text("AD audio: \(name)").font(.caption).foregroundStyle(.secondary) }
                }
            }

            Button {
                selectedExport = ExportSelection(
                    path: path,
                    filename: filename,
                    isDirectory: isDirectory.boolValue
                )
            } label: {
                Image(systemName: "info.circle")
            }
            .labelStyle(.iconOnly)
            .font(.title3)
            .buttonStyle(.borderless)
            .help("Show information for \(filename)")
            .accessibilityLabel("Information for \(filename)")
            .disabled(studio.busy)
        }
        .accessibilityElement(children: .contain)
    }
}

private struct ExportSelection: Identifiable {
    let path: String
    let filename: String
    let isDirectory: Bool
    var id: String { path }
}

private struct ExportInformationView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var studio: StudioModel
    let project: StudioProject
    let selection: ExportSelection
    @State private var choosingContent = false

    var body: some View {
        if choosingContent {
            GeneratedContentDeletionView(studio: studio, project: project, initialExportPath: selection.path)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                Text("Export Information").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(selection.filename).textSelection(.enabled)
                HStack {
                    Button(selection.isDirectory ? "Open Web Player" : "Open File", systemImage: "arrow.up.forward.app") {
                        if let url = project.url(selection.path) {
                            NSWorkspace.shared.open(selection.isDirectory ? url.appendingPathComponent("index.html") : url)
                        }
                        dismiss()
                    }
                    Button("Open Folder", systemImage: "folder") {
                        if let url = project.url(selection.path) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        dismiss()
                    }
                    Button("Choose What to Delete…", systemImage: "trash", role: .destructive) { choosingContent = true }
                }
                .disabled(studio.busy || project.url(selection.path) == nil)
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(24)
            .frame(minWidth: 450, idealWidth: 540)
        }
    }
}
