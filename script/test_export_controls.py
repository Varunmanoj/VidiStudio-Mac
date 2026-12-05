"""Compile the production eligibility code and radio control into a native harness."""
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def declaration(source, marker):
    start = source.index(marker)
    opening = source.index('{', start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]


model = (ROOT/'VidiStudio/StudioModel.swift').read_text()
exports = (ROOT/'VidiStudio/ExportOptionsMenu.swift').read_text()
types = [declaration(model, marker) for marker in (
    'struct Segment:', 'enum DescriptionOrigin:', 'enum SynchronizedAudioStatus:',
    'struct ExportMediaInformation:', 'struct AnalysisVideoAvailability:',
    'struct ProjectPlaybackSettings:', 'struct StudioProject:',
    'enum SummaryOrigin:', 'struct NarrationSourceCounts:',
    'struct ImportedAudioDescription:', 'struct ImportedADTranscript:',
    'struct OriginalAudioAsset:', 'struct AudioSourceSettings:', 'struct AudioSourceProvenance:',
    'struct ImportConflict:', 'struct ImportFlaggedSegment:', 'struct ImportOmittedRow:',
    'struct ImportReport:', 'struct DescriptionTimingAudit:',
    'struct ImportTimingRow:', 'struct ImportTimingProposal:', 'struct AnalysisVideoCopy:',
)]
language = (ROOT/'VidiStudio/LanguageResults.swift').read_text()
inspector = (ROOT/'VidiStudio/YouTubeInspectorInformationView.swift').read_text()
types += [declaration(language, marker) for marker in ('struct SavedSourceAsset:', 'struct ExportResultProvenance:')]
types.append(declaration(inspector, 'struct YouTubePlaybackVideo:'))
types.append((ROOT/'VidiStudio/NarrationTimeFormat.swift').read_text())
types.append('''
struct YouTubeVideo: Codable { var visibility: String; var channelID: String }
struct SavedLanguageResult: Codable { var kind: String; var state: String }
extension StudioProject {
    var savedLanguageResults: [SavedLanguageResult] { languageResults ?? [] }
    var languageCode: String { selectedLanguage ?? "auto" }
}
enum ProjectVideoFile {
    case analysisCopy
    func url(in project: StudioProject) -> URL? { nil }
}
enum LocalVideoFilePolicy {
    static func exceedsMaximumSize(_ url: URL) throws -> Bool { false }
}
struct StudioSettings {}
struct StudioModel { let settings = StudioSettings() }
enum OnlineRequirements {
    static func services(_ command: String, project: StudioProject, settings: StudioSettings, extra: [String]) -> [String] { [] }
}
struct ConnectivityService {
    static let shared = ConnectivityService()
    func available(_ service: String) -> Bool { true }
}
''')
types += [declaration(exports, marker).replace('private enum', 'enum', 1) for marker in (
    'enum VideoCaptionOption:', 'enum StudioExportAction:', 'private enum VideoAudioChoice:',
)]
methods = [declaration(exports, marker).replace('private func', 'func', 1) for marker in (
    'private func canUseVideoAudio(', 'private func canPerform(',
)]
build = ROOT/'build/export-controls-test'
build.mkdir(parents=True, exist_ok=True)
production = build/'ProductionEligibility.swift'
production.write_text('import Foundation\nimport SwiftUI\n' + '\n\n'.join(types)
                      + '\nstruct ExportAvailabilityFixture { var project: StudioProject; var studio: StudioModel? = nil\n'
                      + '\n'.join(methods) + '\n}\n')
env = os.environ | {'DEVELOPER_DIR': '/Applications/Xcode.app/Contents/Developer'}
subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-module-cache-path', str(build/'modules'),
                str(production), str(ROOT/'VidiStudio/ExportRadioGroup.swift'),
                str(ROOT/'tests/export_controls_harness.swift'), '-o', str(build/'export-controls-harness')],
               check=True, env=env)
subprocess.run([str(build/'export-controls-harness')], check=True, env=env)
