import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from tests.test_ad_audio_readiness import declaration


ROOT = Path(__file__).resolve().parents[1]


class SettingsModelPickerTests(unittest.TestCase):
    def test_project_catalog_and_developer_key_binding(self):
        model = (ROOT / 'VidiStudio/StudioModel.swift').read_text()
        view = (ROOT / 'VidiStudio/GeminiAPISettingsView.swift').read_text()
        fixture = (ROOT / 'tests/settings_model_pickers_harness.swift').read_text()
        replacements = {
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
