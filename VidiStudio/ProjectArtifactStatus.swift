import SwiftUI

enum ProjectArtifactKind: CaseIterable, Identifiable {
    case transcript
    case summary
    case descriptions
    case finalVideo
    case narrationAudio

    var id: Self { self }

    var title: String {
        switch self {
        case .transcript: return "Transcript"
        case .summary: return "Summary"
        case .descriptions: return "AD"
        case .finalVideo: return "Video Export"
        case .narrationAudio: return "Audio Export"
        }
    }

    var iconName: String {
        switch self {
        case .transcript: return "text.bubble"
        case .summary: return "text.alignleft"
        case .descriptions: return "text.below.photo"
        case .finalVideo: return "film"
        case .narrationAudio: return "waveform"
        }
    }
}

private enum ProjectArtifactAvailability {
    case generated
    case notGenerated
    case unavailable

    var badgeIconName: String {
        switch self {
        case .generated: return "checkmark.circle.fill"
        case .notGenerated: return "circle"
        case .unavailable: return "minus.circle"
        }
    }

    var color: Color {
        switch self {
        case .generated: return .green
        case .notGenerated, .unavailable: return .secondary
        }
    }
}

private struct ProjectArtifactState {
    let availability: ProjectArtifactAvailability
    let count: Int
    let accessibilityLabel: String

    init(project: StudioProject, kind: ProjectArtifactKind) {
        switch kind {
        case .transcript:
            count = project.hasGeneratedTranscript ? 1 : 0
            availability = count > 0 ? .generated : .notGenerated
            accessibilityLabel = count > 0 ? "Transcript generated" : "Transcript not generated"
        case .summary:
            let generated = !project.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || project.summaryGenerated == true
            count = generated ? 1 : 0
            availability = generated ? .generated : .notGenerated
            accessibilityLabel = generated ? "Summary generated" : "Summary not generated"
        case .descriptions:
            let generated = !project.cues.isEmpty || project.descriptionsGenerated == true
            count = project.cues.count
            availability = generated ? .generated : .notGenerated
            accessibilityLabel = generated
                ? "Audio descriptions generated, \(count) \(count == 1 ? "segment" : "segments")"
                : "Audio descriptions not generated, 0 segments"
        case .finalVideo:
            let videoExtensions = Set(["mkv", "mp4", "mov", "m4v"])
            count = project.exports.filter { videoExtensions.contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }.count
            if count > 0 {
                availability = .generated
                accessibilityLabel = "\(count) video \(count == 1 ? "export" : "exports") generated"
            } else if project.isYouTubeURLProject && !project.hasVideoExportSource {
                availability = .unavailable
                accessibilityLabel = "Video export unavailable for this YouTube project"
            } else {
                availability = .notGenerated
                accessibilityLabel = "Video export not generated"
            }
        case .narrationAudio:
            let audioExtensions = Set(["m4a", "mka", "aac", "mp3", "wav"])
            count = project.exports.filter { audioExtensions.contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }.count
            availability = count > 0 ? .generated : .notGenerated
            accessibilityLabel = count > 0
                ? "\(count) narration audio \(count == 1 ? "export" : "exports") generated"
                : "Narration audio export not generated"
        }
    }
}

struct ProjectArtifactStatusIcon: View {
    let project: StudioProject
    let kind: ProjectArtifactKind
    var showsCount = false

    private var state: ProjectArtifactState {
        ProjectArtifactState(project: project, kind: kind)
    }

    var body: some View {
        HStack(spacing: 4) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: kind.iconName).font(.system(size: 19)).accessibilityHidden(true)
                    .foregroundStyle(state.availability == .generated ? .primary : .secondary)
                Image(systemName: state.availability.badgeIconName).font(.system(size: 10)).accessibilityHidden(true)
                    .foregroundStyle(state.availability.color)
                    .padding(1)
                    .background(.background, in: Circle())
                    .offset(x: 4, y: 3)
            }
            .frame(width: 26, height: 23)
            if showsCount, state.count > 0 {
                Text(state.count, format: .number)
                    .font(.caption.monospacedDigit())
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.accessibilityLabel)
        .help(state.accessibilityLabel)
    }
}

struct ProjectArtifactStatusRow: View {
    let project: StudioProject

    var body: some View {
        HStack(spacing: 9) {
            ForEach(ProjectArtifactKind.allCases) { kind in
                ProjectArtifactStatusIcon(project: project, kind: kind)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

extension StudioProject {
    var projectBrowserAccessibilityLabel: String {
        ProjectArtifactKind.allCases
            .map { ProjectArtifactState(project: self, kind: $0).accessibilityLabel }
            .joined(separator: ", ")
    }
}

/// Project source kinds matching the New Project dialog's Video File / YouTube
/// Video options, reusing the same SF Symbols so sources read identically
/// across creation, browsing, and filtering.
enum ProjectSourceFilter: String, CaseIterable, Identifiable {
    case all
    case local
    case youtube
    case cloud

    var id: Self { self }

    var title: String {
        switch self {
        case .all: return "All Projects"
        case .cloud: return "Cloud Storage Videos"
        case .local: return "Local Videos"
        case .youtube: return "YouTube Videos"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .all: return "All Projects"
        case .cloud: return "Cloud Storage Videos"
        case .local: return "Local Videos"
        case .youtube: return "YouTube Videos"
        }
    }

    var iconName: String {
        switch self {
        case .all: return "square.stack"
        case .cloud: return "cloud"
        case .local: return "film"
        case .youtube: return "play.rectangle"
        }
    }

    func matches(_ project: StudioProject) -> Bool {
        switch self {
        case .all: return true
        case .cloud: return project.cloudVideo != nil
        case .local: return !project.isYouTubeURLProject && project.cloudVideo == nil
        case .youtube: return project.isYouTubeURLProject
        }
    }
}

extension StudioProject {
    /// SF Symbol shared with the New Project dialog's source picker.
    var sourceIconName: String {
        cloudVideo != nil ? ProjectSourceFilter.cloud.iconName : isYouTubeURLProject ? ProjectSourceFilter.youtube.iconName : ProjectSourceFilter.local.iconName
    }

    var sourceTitle: String {
        if isYouTubeURLProject { return "YouTube video" }
        if cloudVideo != nil { return "Cloud Storage video" }
        return "Local video"
    }

    var accessibleProjectName: String { "\(name), \(sourceTitle)" }
}
