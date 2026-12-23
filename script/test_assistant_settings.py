"""Render the production SwiftUI assistant settings with the installed offline checker."""
from pathlib import Path
import os
from native_tests import ROOT, run


if __name__ == '__main__':
    binary = Path(os.getenv('VIDISTUDIO_TEST_ENGINE',
                            '/Applications/VidiStudio.app/Contents/Resources/Engine/vidistudio-engine'))
    if not binary.is_file() or not (binary.parent.parent/'VidiStudio-Plugin.zip').is_file():
        raise SystemExit('Install a signed desktop build with its plugin payload before running this check.')
    run('assistant_settings.swift', str(binary.resolve()), str(ROOT/'build'))
