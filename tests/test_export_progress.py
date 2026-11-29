"""Real media progress, packaged CLI events, and bounded worker cleanup."""
import hashlib
import json
import os
import subprocess
import sys
import unittest
from concurrent.futures import ThreadPoolExecutor
from unittest.mock import patch

from test_engine import engine, ENGINE
import test_export_formats as fixtures


class ExportProgress(unittest.TestCase):
    setUp = fixtures.ExportFormats.setUp

    def test_encoding_emits_intermediate_media_time_and_drains_verbose_errors(self):
        events = []
        with patch.object(engine, 'emit', side_effect=lambda message, **values: events.append(values)):
            engine.run_export([engine.tool('ffmpeg'), '-v', 'error', '-re', '-i', self.root/'source/video.mp4',
                               '-vn', self.root/'paced.wav'], 2, start=0.25, end=0.92)
        fractions = [event['exportProgress'] for event in events]
        self.assertEqual(fractions[0], 0.25)
        self.assertEqual(fractions[-1], 0.92)
        self.assertTrue(any(0.25 < value < 0.90 for value in fractions), fractions)
        self.assertEqual(fractions, sorted(fractions))
        with self.assertRaises(ValueError):
            engine.run_export([engine.tool('ffmpeg'), '-loglevel', 'debug', '-i', self.root/'missing.mp4',
                               self.root/'bad.wav'], 2, timeout=5)
        with self.assertRaises(subprocess.TimeoutExpired):
            engine.run_export([engine.tool('ffmpeg'), '-v', 'error', '-re', '-i', self.root/'source/video.mp4',
                               '-vn', self.root/'timed-out.wav'], 2, timeout=0.3)

    @unittest.skipUnless(sys.platform == 'darwin', 'Uses the macOS Cancel action’s SIGTERM')
    def test_cancel_signal_preserves_previous_file_and_web_playback_exports(self):
        manifest = self.root / 'project.json'
        manifest.write_text(json.dumps(self.project))
        engine_path = os.environ.get('VIDISTUDIO_TEST_ENGINE')
        cli = [engine_path] if engine_path else [sys.executable, str(ENGINE)]
        env = os.environ | {'VIDISTUDIO_CONFIG': str(self.root / 'settings.json')}

        def contents(path):
            files = [path] if path.is_file() else sorted(path.rglob('*'))
            return {item.relative_to(self.root): hashlib.sha256(item.read_bytes()).digest()
                    for item in files if item.is_file()}

        for options in (['export-original-audio', '--media-format', 'wav'],
                        ['export-hls', '--web-audio', 'original']):
            with self.subTest(command=options[0]):
                args = cli + options + ['--project', str(self.root)]
                subprocess.run(args, env=env, capture_output=True, timeout=60, check=True)
                exports = json.loads(manifest.read_text())['exports']
                target = self.root / exports[-1]
                before = contents(target)
                self.assertTrue(before)
                with subprocess.Popen(args + ['--replace-existing'], env=env, stdout=subprocess.PIPE,
                                      stderr=subprocess.STDOUT, text=True) as process:
                    def cancel_at_progress():
                        for line in process.stdout:
                            if 'exportProgress' in json.loads(line):
                                process.terminate()
                                return process.stdout.read()
                        return ''
                    with ThreadPoolExecutor(max_workers=1) as pool:
                        result = pool.submit(cancel_at_progress)
                        try:
                            output = result.result(timeout=30)
                        finally:
                            if process.poll() is None and not result.done():
                                process.kill()
                    self.assertNotEqual(process.wait(timeout=10), 0, output)
                self.assertIn('Processing cancelled', output)
                self.assertEqual(json.loads(manifest.read_text())['exports'], exports)
                self.assertEqual(contents(target), before)
                self.assertFalse(list((self.root / 'exports').rglob('.*generating*')))

    def test_packaged_video_audio_and_web_progress_precedes_completion(self):
        (self.root/'project.json').write_text(json.dumps(self.project))
        prefix = [os.environ['VIDISTUDIO_TEST_ENGINE']] if os.environ.get('VIDISTUDIO_TEST_ENGINE') else [sys.executable, str(ENGINE)]
        for args in (
            ['export-closed-caption-video', '--media-format', 'mkv'],
            ['export-original-audio', '--media-format', 'wav'],
            ['export-hls', '--web-audio', 'original'],
        ):
            with self.subTest(command=args[0]):
                result = subprocess.run([*prefix, *args, '--content', 'transcript', '--project', str(self.root)], capture_output=True, text=True,
                                        env=os.environ | {'VIDISTUDIO_CONFIG': str(self.root/'settings.json')}, timeout=30)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                events = [json.loads(line) for line in result.stdout.splitlines()]
                fractions = [event['exportProgress'] for event in events if 'exportProgress' in event]
                self.assertGreaterEqual(len(fractions), 4, events)
                self.assertTrue(all(0 <= value < 1 for value in fractions), fractions)
                self.assertEqual(fractions, sorted(fractions))
                self.assertEqual(fractions[-1], 0.99)
                self.assertEqual(events[-1]['progress'], 1)
                if args[0] == 'export-hls':
                    self.assertTrue(any('Packaging Web Playback' == event['message'] for event in events))
