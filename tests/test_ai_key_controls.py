import sys
import unittest
from pathlib import Path


@unittest.skipUnless(sys.platform == "darwin", "requires native macOS app controls")
class KeyControls(unittest.TestCase):
    def test_provider_warning_persistence_and_copy(self):
        sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "script"))
        from native_tests import run
        run("ai_key_controls.swift")
