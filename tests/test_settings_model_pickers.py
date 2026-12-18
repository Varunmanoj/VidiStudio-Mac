import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from tests.test_ad_audio_readiness import declaration


ROOT = Path(__file__).resolve().parents[1]


class SettingsModelPickerTests(unittest.TestCase):
    def test_numbered_model_captions_and_explicit_latest_selection(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            harness = folder / 'main.swift'
            harness.write_text('''
import Foundation
precondition(AIModelDisplay.name("models/gemini-3.8-flash") == "Gemini 3.8 Flash")
precondition(AIModelDisplay.name("gemini-3.5-flash-lite") == "Gemini 3.5 Flash-Lite")
precondition(AIModelDisplay.name("gemini-flash-latest") == "Gemini Flash — Latest")
precondition(GeminiModelVersion.latest([]) == nil)
let ids = ["gemini-3.8-flash", "gemini-4-neon", "gemini-4-carbon"]
precondition(GeminiModelVersion.latest(ids) == "gemini-4-carbon")
precondition(GeminiModelVersion.latest(Array(ids.reversed())) == "gemini-4-carbon")
precondition(GeminiModelVersion.latest(["gemini-3.10-flash", "gemini-3.8-flash"]) == "gemini-3.10-flash")
''')
            source = (ROOT / 'VidiStudio/AIModelDisplay.swift').read_text()
            production = folder / 'Display.swift'
            production.write_text(source.split('/// Count the current contribution')[0])
            subprocess.run(['xcrun', 'swiftc', str(production), str(harness), '-o', str(folder / 'check')], check=True)
            subprocess.run([str(folder / 'check')], check=True)

    def test_project_catalog_and_developer_key_binding(self):
        model = (ROOT / 'VidiStudio/StudioModel.swift').read_text()
        view = (ROOT / 'VidiStudio/GeminiAPISettingsView.swift').read_text()
        fixture = (ROOT / 'tests/settings_model_pickers_harness.swift').read_text()
        replacements = {
            '// PRODUCTION_POLICY': declaration(view, 'struct VertexModelPolicy:'),
            '// SELECT_PROJECT': declaration(model, '    mutating func selectVertexProject('),
            '// CAN_CHOOSE': declaration(model, '    var canChooseDeveloperModels:'),
            '// TASK_MODELS': declaration(model, '    func geminiModels(for stage:'),
            '// BIND_MODEL': declaration(view, '    private func modelBinding('),
        }
        for marker, implementation in replacements.items():
            fixture = fixture.replace(marker, implementation)

        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            swift = folder / 'Fixture.swift'
            swift.write_text(fixture)
            bundled = folder/'Engine/_internal/ai-defaults.json'
            bundled.parent.mkdir(parents=True)
            bundled.write_bytes((ROOT/'engine/ai-defaults.json').read_bytes())
            program = folder / 'model-pickers'
            subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-module-cache-path',
                            str(folder / 'modules'), str(swift),
                            str(ROOT / 'VidiStudio/VertexProjectAvailability.swift'),
                            '-o', str(program)], check=True)
            policy = json.loads((ROOT / 'engine/ai-defaults.json').read_text())['vertexModelPolicy']
            rows = [row for group in policy['projectModelGroups'] if not group['signInOnly']
                    for row in group['rows']]
            self.assertTrue(rows)
            subprocess.run([str(program), *(row[field] for row in rows for field in ('id', 'stage'))],
                           check=True)

    def test_editor_requires_verification_for_the_current_developer_key(self):
        model = (ROOT / 'VidiStudio/StudioModel.swift').read_text()
        online = (ROOT / 'VidiStudio/OnlineRequirements.swift').read_text()
        harness = (ROOT / 'tests/developer_editor_harness.swift').read_text()
        for marker, source, name in [
            ('// AI_CONNECTION', online, 'enum AIConnection:'),
            ('// REQUIRES_KEY', model, '    private var developerKeyRequired:'),
            ('// CONFIGURED', model, '    private var configuredAIConnections:'),
            ('// READY', model, '    private var readyAIConnections:'),
            ('// BLOCKED', model, '    var isAIProcessingBlocked:'),
        ]:
            implementation = declaration(source, name).replace('DeveloperKeyVerification.shared', 'verification')
            harness = harness.replace(marker, implementation)
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            source = folder / 'EditorTests.swift'
            executable = folder / 'editor-tests'
            source.write_text(harness)
            subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-module-cache-path', str(folder / 'modules'),
                            str(ROOT / 'VidiStudio/DeveloperKeyVerification.swift'), str(source), '-o', str(executable)],
                           check=True)
            subprocess.run([str(executable)], check=True)
