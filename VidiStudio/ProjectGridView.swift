import SwiftUI
import AppKit

struct CloudVideoActions: View {
    let studio: StudioModel
    let project: StudioProject

    var body: some View {
        if studio.showsCloudVideoActions(for: project) && project.cloudVideo != nil {
            Button("Open Video in Google Cloud Console", systemImage: "arrow.up.right.square") { studio.cloudAction("cloud-open", project: project) }
            if studio.cloudPermissions(for: project)?.rename == true {
                Button("Rename Cloud Video…", systemImage: "pencil") { studio.cloudAction("cloud-rename", project: project) }
            }
            if studio.cloudPermissions(for: project)?.delete == true {
                Button("Remove Cloud Video…", systemImage: "icloud.slash") { studio.cloudAction("cloud-remove", project: project) }
            }
        } else if studio.showsCloudVideoActions(for: project) && project.originalCloudVideo != nil {
            Button("Upload Video to Cloud Storage…", systemImage: "icloud.and.arrow.up") { studio.cloudAction("cloud-upload", project: project) }
        }
    }
}

struct ProjectGridView: View {
    let studio: StudioModel
    let projects: [StudioProject]
    @Binding var selection: String?
    let busy: Bool
    @Binding var itemSize: Double
    var integrity: [String: ProjectIntegrityReport] = [:]
    var hasApiKey: Bool = true
    var apiKeyVerified: Bool? = nil
    var aiProcessingBlocked: Bool = false
    let open: (StudioProject) -> Void
    let openNewWindow: (StudioProject) -> Void
    let rename: (StudioProject) -> Void
    let delete: (StudioProject) -> Void
    let removeFromList: (StudioProject) -> Void
    let process: (StudioProject, String) -> Void
    let export: (StudioProject) -> Void
    let clear: (StudioProject) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: itemSize), spacing: 12)], spacing: 12) {
                ForEach(projects) { project in
                    Button {
                        selection = project.id
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            ProjectThumbnail(project: project)
                                .frame(height: max(78, itemSize * 0.56)).frame(maxWidth: .infinity)
                                .clipped().background(.quaternary)
                            Text(project.name).font(.headline)
                                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 5) {
                                Image(systemName: project.sourceIconName)
                                    .foregroundStyle(project.isYouTubeURLProject ? .red : .secondary)
                                    .help(project.sourceTitle)
                                    .accessibilityLabel(project.sourceTitle)
                                Text("\(NarrationTimeFormat.projectDuration(project.duration)) · \(project.cues.count) descriptions")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if let report = integrity[project.id], !report.isHealthy {
                                ProjectIntegrityBadge(report: report)
                            }
                            ProjectArtifactStatusRow(project: project)
                        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                            .background(selection == project.id ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .simultaneousGesture(TapGesture(count: 2).onEnded { open(project) })
                    .accessibilityLabel("\(project.name), \(project.sourceTitle), duration \(NarrationTimeFormat.spokenProjectDuration(project.duration)), \(project.projectBrowserAccessibilityLabel)\(integrity[project.id].flatMap { $0.isHealthy ? nil : ", \($0.accessibilityLabel)" } ?? "")")
                    .accessibilityHint("Double-click to open this project in a new window")
                    .accessibilityAction(named: "Open Project") { open(project) }
                    .accessibilityAddTraits(selection == project.id ? [.isSelected] : [])
                    .contextMenu {
                        Group {
                        Button("Open in New Window", systemImage: "macwindow.badge.plus") { openNewWindow(project) }
                        Divider()
                        Button("Rename", systemImage: "pencil") { rename(project) }
                            .disabled(project.integrityPlaceholder == true)
                        if project.youtubeURL.flatMap(StudioModel.youtubeVideoID) != nil {
                            Button("Open in YouTube", systemImage: "arrow.up.right.square") { studio.openYouTubeInBrowser(project) }
                        }
                        CloudVideoActions(studio: studio, project: project).disabled(studio.busy)
        Button("Open Project Settings…", systemImage: "gearshape") { studio.requestProjectManagement("project-settings", project: project) }
            .disabled(!studio.canManageProject("project-settings", project: project))
        Button("Open in Project Folder", systemImage: "folder") {
                            if let folder = project.folder { NSWorkspace.shared.open(folder) }
                        }
                        if studio.settings.developerModeEnabled {
                            Button("Open Project Configuration", systemImage: "doc.text") {
                                openProjectConfiguration(project, studio: studio)
                            }
                        }
                        ProjectAnalysisMenu(project: project, busy: busy, managedAnalysis: studio.managedAnalysisModel(for: project) != nil, hasApiKey: hasApiKey, apiKeyVerified: apiKeyVerified, aiProcessingBlocked: aiProcessingBlocked) { command in
                            process(project, command)
                        }
                        .disabled(project.integrityPlaceholder == true)
                        ProjectExportButton(project: project, busy: busy) {
                            export(project)
                        }
                        .disabled(project.integrityPlaceholder == true)
                        Button("Remove from List", systemImage: "minus.circle") { removeFromList(project) }
                            .accessibilityIdentifier("remove-from-list")
                            .help("Remove this entry from the list. The project files stay in their folder. Use Open Project to add it again.")
                            .disabled(busy)
                        Divider()
                        Button("Choose Content to Delete…", systemImage: "eraser", role: .destructive) { clear(project) }.disabled(busy || project.integrityPlaceholder == true || !project.hasGeneratedContent)
                        if studio.canDeleteProjectVideo(project) {
                            Button("Delete Project…", systemImage: "trash", role: .destructive) { delete(project) }.disabled(busy)
                        }
                        }.disabled(busy)
                    }
                }
            }.padding(12)
            if projects.isEmpty { Text("No projects to show").foregroundStyle(.secondary).padding() }
        }.accessibilityLabel("Project grid")
    }
}

struct ProjectThumbnail: View {
    let project: StudioProject
    @State private var thumbnail: NSImage?
    private var thumbnailPaths: [String] {
        [project.youtubePlaybackVideo?.thumbnail].compactMap { $0 } + project.thumbnails
    }
    private var youtubeThumbnail: URL? {
        if let thumbnail = project.youtubeMetadata?.safeThumbnailURL { return thumbnail }
        guard project.privateYouTubeChannel == nil,
              let source = project.youtubeURL, let url = URLComponents(string: source) else { return nil }
        let videoID = url.host == "youtu.be"
            ? url.path.split(separator: "/").first.map(String.init)
            : url.queryItems?.first(where: { $0.name == "v" })?.value
                ?? url.path.split(separator: "/").last.map(String.init)
        guard let videoID, videoID.count == 11,
              videoID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg")
    }
    var body: some View {
        Group {
            if let thumbnail {
                Image(nsImage: thumbnail).resizable().scaledToFit()
            } else if let youtubeThumbnail {
                AsyncImage(url: youtubeThumbnail) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary)
                }
            } else {
                Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary)
            }
        }.accessibilityHidden(true)
            .task(id: thumbnailPaths) {
                thumbnail = nil
                for path in thumbnailPaths {
                    if let url = project.url(path), let image = NSImage(contentsOf: url) {
                        thumbnail = image
                        break
                    }
                }
            }
    }
}

@MainActor
struct ProjectBrowserActions {
    var showProjects: Binding<Bool>?
    var showInspector: Binding<Bool>?
    var grid: Binding<Bool>?
    var hasProject: Bool
    var listModel: StudioModel? = nil
    var preserveOpenProject = false
    var editorModel: StudioModel? = nil

    var canShowDeleteProject: Bool {
        guard let model = editorModel ?? listModel else { return true }
        return model.canDeleteProjectVideo(model.selected)
    }

    func canRun(_ command: String) -> Bool {
        guard hasProject, let model = editorModel ?? listModel, let project = model.selected else { return false }
        if editorModel == nil && !model.listedProjects.contains(where: { $0.id == project.id }) { return false }
        return model.canManageProject(command, project: project)
    }

    var canRemoveFromList: Bool {
        guard hasProject, let model = listModel, !model.busy, let project = model.selected, project.folder != nil else { return false }
        return model.listedProjects.contains { $0.id == project.id }
    }
    func run(_ command: String) {
        if command != "remove-from-list" {
            guard canRun(command), let model = editorModel ?? listModel, let project = model.selected else { return }
            model.requestProjectManagement(command, project: project)
            return
        }
        guard command == "remove-from-list", canRemoveFromList,
              let model = listModel, let project = model.selected else { return }
        let currentID = model.selectedID
        model.removeProjectFromList(project)
        if preserveOpenProject { model.selectedID = currentID }
    }
}
@MainActor
struct AllProjectsActions {
    let studio: StudioModel
    let project: StudioProject?
    let sourceFilter: Binding<ProjectSourceFilter>
    let languageFilter: Binding<String>
    var aiProviderFilter: Binding<String> = .constant("all")
    let search: Binding<String>
    let projectSort: Binding<ProjectListSort>
    let perform: (String, StudioProject) -> Void
    var languageOptions: [OutputLanguage] = []
    var aiProviderOptions: [String] = ["all"]
    var focusSearch: (() -> Void)? = nil
    var openFilterDialog: (() -> Void)? = nil

    var canShowDeleteProject: Bool { studio.canDeleteProjectVideo(project) }

    func allowsCloudMutation(_ action: String) -> Bool {
        let permissions = studio.cloudPermissions(for: project)
        return action == "cloud-rename" ? permissions?.rename == true : permissions?.delete == true
    }

    func canRun(_ action: String) -> Bool {
        if action == "focus-search" { return focusSearch != nil }
        if action == "clear-search" { return !search.wrappedValue.isEmpty }
        if action == "projects-filter-dialog" { return openFilterDialog != nil }
        if action.hasPrefix("projects-source-") { return true }
        if action.hasPrefix("projects-sort-") { return true }
        if action == "projects-reset-filters" {
            return sourceFilter.wrappedValue != .all || languageFilter.wrappedValue != "all"
                || aiProviderFilter.wrappedValue != "all" || !search.wrappedValue.isEmpty
        }
        guard !studio.busy, let project else { return false }
        if action.hasPrefix("cloud-") {
            guard studio.showsCloudVideoActions(for: project) else { return false }
            if ["cloud-remove", "cloud-rename"].contains(action) { return allowsCloudMutation(action) }
            return action == "cloud-upload" ? project.originalCloudVideo != nil && project.cloudVideo == nil : project.cloudVideo != nil
        }
        if action == "delete-project" { return project.folder != nil && canShowDeleteProject }
        if action == "remove-from-list" { return project.folder != nil && studio.listedProjects.contains { $0.id == project.id } }
        if ["rename-project", "youtube-open-browser", "project-settings", "show-in-finder", "open-configuration"].contains(action) {
            return studio.canManageProject(action, project: project)
        }
        guard project.integrityPlaceholder != true else { return false }
        switch action {
        case "open-selected-project", "open-gallery-window": return project.folder != nil
        case "export": return project.folder != nil
        case "delete-content": return project.hasGeneratedContent
        case "prepare-video": return !project.isYouTubeURLProject || ConnectivityService.shared.available(.youtube)
        case "analyze", "transcribe", "generate-summary", "generate-ad-cues":
            return !project.requiresLocalYouTubePlayback && studio.canUseAI(for: project)
                && ConnectivityService.shared.available(.gemini) && (action != "generate-ad-cues" || project.canGenerateDescriptions)
        default: return false
        }
    }

    func run(_ action: String) {
        guard canRun(action) else { return }
        switch action {
        case "cloud-open", "cloud-upload", "cloud-remove", "cloud-rename": if let project { studio.cloudAction(action, project: project) }
        case "focus-search": focusSearch?()
        case "clear-search": search.wrappedValue = ""; focusSearch?()
        case "projects-filter-dialog": openFilterDialog?()
        case "projects-sort-opened": projectSort.wrappedValue = .lastOpened
        case "projects-sort-name": projectSort.wrappedValue = .name
        case "projects-sort-duration": projectSort.wrappedValue = .duration
        case "projects-sort-type": projectSort.wrappedValue = .type
        case "projects-source-all": sourceFilter.wrappedValue = .all
        case "projects-source-local": sourceFilter.wrappedValue = .local
        case "projects-source-cloud": sourceFilter.wrappedValue = .cloud
        case "projects-source-youtube": sourceFilter.wrappedValue = .youtube
        case "projects-reset-filters":
            search.wrappedValue = ""; sourceFilter.wrappedValue = .all; languageFilter.wrappedValue = "all"
            aiProviderFilter.wrappedValue = "all"
        case "rename-project", "youtube-open-browser", "project-settings", "show-in-finder", "open-configuration":
            if let project { studio.requestProjectManagement(action, project: project) }
        case "remove-from-list": if let project { studio.removeProjectFromList(project) }
        default: if let project { perform(action, project) }
        }
    }
}
private struct AllProjectsKey: FocusedValueKey { typealias Value = AllProjectsActions }
extension FocusedValues {
    var allProjects: AllProjectsActions? {
        get { self[AllProjectsKey.self] }
        set { self[AllProjectsKey.self] = newValue }
    }
}
private struct ProjectBrowserKey: FocusedValueKey { typealias Value = ProjectBrowserActions }
extension FocusedValues {
    var projectBrowser: ProjectBrowserActions? {
        get { self[ProjectBrowserKey.self] }
        set { self[ProjectBrowserKey.self] = newValue }
    }
}
