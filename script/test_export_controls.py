"""Compile the production eligibility code and radio control into a native harness."""
from pathlib import Path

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


from native_tests import run

exports = (ROOT/'VidiStudio/ExportOptionsMenu.swift').read_text()
# Only private view methods need extraction. Use the same export actions,
# eligibility, providers, media model and radio group as the app.
choice = declaration(exports, "private enum VideoAudioChoice:").replace("private enum", "enum", 1)
methods = [declaration(exports, marker).replace("private func", "func", 1) for marker in (
    "private func canUseVideoAudio(", "private func canPerform(",
)]
support = "import SwiftUI\n" + choice + """
@MainActor struct ExportAvailabilityFixture {
    var project: StudioProject
    var studio: StudioModel? = nil
""" + "\n".join(methods) + "\n}\n"
if __name__ == "__main__":
    run("export_controls_harness.swift", support=support)
