import json, sys, unittest, tempfile
from pathlib import Path
from types import SimpleNamespace
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'engine'))
import parity
import vidistudio_engine as engine
class Parity(unittest.TestCase):
    def test_shared_multilingual_guidance_applies_only_to_media_understanding(self):
        prompts = {
            'multilingual_media': {'system_instruction': 'Understand every language.', 'user_prompt': 'Preserve original scripts.'},
            'transcript': {'system_instruction': 'Transcript system.', 'user_prompt': 'Transcript user.'},
            'text_rewrite': {'system_instruction': 'Rewrite system.', 'user_prompt': 'Rewrite user.'},
        }
        transcript = parity.media_prompt_pair({'prompts': prompts}, 'transcript')
        self.assertEqual(transcript['system_instruction'], 'Transcript system.\n\nUnderstand every language.')
        self.assertEqual(transcript['user_prompt'], 'Transcript user.\n\nPreserve original scripts.')
        rewrite = parity.media_prompt_pair({'prompts': prompts}, 'text_rewrite')
        self.assertIn('Rewrite system.', rewrite['system_instruction'])
        self.assertIn('Rewrite user.', rewrite['user_prompt'])
        self.assertNotIn('Understand every language.', rewrite['system_instruction'])
        self.assertNotIn('Preserve original scripts.', rewrite['user_prompt'])
        self.assertIn('Preserve the language of the supplied description.', rewrite['system_instruction'])
        self.assertEqual(prompts['text_rewrite']['system_instruction'], 'Rewrite system.')
        self.assertEqual(parity.MULTILINGUAL_MEDIA_PROMPT_KEYS, {
            'transcript', 'youtube_transcript', 'summary', 'audio_descriptions', 'screen_text', 'youtube_screen_text'
        })

    def test_url_validation(self):
        expected='https://www.youtube.com/watch?v=4fYlQtcm6qY'
        self.assertEqual(parity.youtube_url('https://youtu.be/4fYlQtcm6qY'),expected)
        self.assertEqual(parity.youtube_url('https://www.youtube.com/watch?v=4fYlQtcm6qY'),expected)
        for url in ['https://youtube.com.evil.test/watch?v=hYaQffYszuM','file:///tmp/test','https://youtube.com/watch?v=bad']:
            with self.assertRaises(ValueError):parity.youtube_url(url)
    def test_subtitles_and_undo(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);(root/'exports').mkdir();(root/'audio-description').mkdir()
            old={'id':'a','start':1.,'end':2.5,'text':'Hello'}
            project={'name':'Dilemma / Episode: 3','duration':5,'transcript':[old.copy()],'cues':[old | {'start':3.,'end':4.}],'exports':[]}
            parity.remember(project);project['cues'][0]['text']='Edited'
            e=SimpleNamespace(
                atomic_json=engine.atomic_json,
                validate_cues=engine.validate_cues,
                local=engine.local,
                write_text_export=engine.write_text_export,
            )
            args=SimpleNamespace(command='undo-cues')
            parity.execute(args,root,project,e)
            self.assertEqual(project['cues'][0]['text'],'Hello')
            args.command='redo-cues';parity.execute(args,root,project,e)
            self.assertEqual(project['cues'][0]['text'],'Edited')
            args=SimpleNamespace(command='export-subtitles',content='transcript',format='vtt',replace_existing=False)
            parity.execute(args,root,project,e)
            text=(root/project['exports'][0]).read_text()
            self.assertIn('00:00:01.000 --> 00:00:02.500',text)
            self.assertTrue(text.startswith('WEBVTT'))
            self.assertEqual(project['exports'][0],'exports/auto/Dilemma - Episode - 3 - Transcript.vtt')
            with self.assertRaisesRegex(ValueError,'Confirm replacement'):
                parity.execute(args,root,project,e)
            args.replace_existing=True
            parity.execute(args,root,project,e)
            self.assertEqual(project['exports'],['exports/auto/Dilemma - Episode - 3 - Transcript.vtt'])
            project['summary']='A concise project summary.'
            args=SimpleNamespace(command='export-subtitles',content='summary',format='md',replace_existing=False)
            parity.execute(args,root,project,e)
            summary=(root/project['exports'][1]).read_text()
            self.assertEqual(summary,'# Summary\n\nA concise project summary.\n')
            self.assertEqual(project['exports'][1],'exports/auto/Dilemma - Episode - 3 - Summary.md')
            args=SimpleNamespace(command='export-subtitles',content='combined',format='srt',replace_existing=False)
            parity.execute(args,root,project,e)
            self.assertEqual(project['exports'][2],'exports/auto/Dilemma - Episode - 3 - AD Transcript.srt')
            deleted=project['exports'][0]
            args=SimpleNamespace(command='delete-export',name=deleted)
            parity.execute(args,root,project,e)
            self.assertNotIn(deleted,project['exports'])
            self.assertFalse((root/deleted).exists())
            self.assertFalse((root/'metadata/trash').exists())

    def test_api_key_reads_from_environment_not_disk(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = Path(tmp) / 'config.json'
            cfg.write_text(json.dumps({'apiKey': 'plaintext-in-file'}), encoding='utf-8')
            old_cfg = engine.os.environ.get('VIDISTUDIO_CONFIG')
            old_key = engine.os.environ.get('VIDISTUDIO_API_KEY')
            engine.os.environ['VIDISTUDIO_CONFIG'] = str(cfg)
            engine.os.environ['VIDISTUDIO_API_KEY'] = 'from-credential-store'
            try:
                self.assertEqual(engine.config().get('apiKey'), 'from-credential-store')
            finally:
                if old_cfg is None: engine.os.environ.pop('VIDISTUDIO_CONFIG', None)
                else: engine.os.environ['VIDISTUDIO_CONFIG'] = old_cfg
                if old_key is None: engine.os.environ.pop('VIDISTUDIO_API_KEY', None)
                else: engine.os.environ['VIDISTUDIO_API_KEY'] = old_key

    def test_api_key_is_stored_in_keychain_not_config(self):
        root = Path(__file__).resolve().parents[1]
        keychain = root / 'Shared' / 'KeychainStore.swift'
        if not keychain.is_file():
            keychain = root / 'VidiStudio' / 'KeychainStore.swift'
        self.assertTrue(keychain.is_file(), 'macOS must store the Gemini key in the Keychain')
        source = keychain.read_text(encoding='utf-8')
        for token in ('kSecClassGenericPassword', 'SecItemAdd', 'SecItemCopyMatching', 'SecItemUpdate', 'SecItemDelete'):
            self.assertIn(token, source)
        model = (root / 'VidiStudio' / 'StudioModel.swift').read_text(encoding='utf-8')
        self.assertIn('KeychainStore.read()', model)
        self.assertIn('KeychainStore.delete()', model)
        self.assertIn('func deleteGeminiApiKey()', model)
        self.assertIn('VIDISTUDIO_API_KEY', model)
        self.assertIn('VIDISTUDIO_API_KEY', (root / 'engine' / 'vidistudio_engine.py').read_text(encoding='utf-8'))
        gemini_view = (root / 'VidiStudio' / 'GeminiAPISettingsView.swift').read_text(encoding='utf-8')
        self.assertIn('Image(systemName: "trash")', gemini_view)
        self.assertIn('deleteGeminiApiKey()', gemini_view)

    def test_new_project_does_not_require_api_key(self):
        root = Path(__file__).resolve().parents[1]
        model = (root / 'VidiStudio' / 'StudioModel.swift').read_text(encoding='utf-8')
        self.assertIn('func beginNewProject(source: NewProjectSource = .videoFile, host: UUID? = nil)', model)
        entry = model.split('func beginNewProject(', 1)[1].split('\n    }', 1)[0]
        self.assertIn('guard canBeginNewProject else { return }', entry)
        self.assertIn('var canBeginNewProject: Bool { !busy && !isCreatingProject && !isBrowsingCloudVideos }', model)
        self.assertIn('newProjectSource = source', entry)
        self.assertIn('isCreatingProject = true', entry)
        self.assertNotIn('apiKey', entry)
        view = (root / 'VidiStudio' / 'ContentView.swift').read_text(encoding='utf-8')
        self.assertIn('_source = State(initialValue: studio.newProjectSource)', view)
        self.assertNotIn('_cloudImport = State(initialValue: studio.newProjectSource == .cloud)', view)
        self.assertNotIn('openAIKey', entry)
        self.assertNotIn('requestGeminiSettings', model)
        help_page = (root / 'docs' / 'help' / 'projects.html').read_text(encoding='utf-8')
        self.assertIn('does not require a Gemini API key', help_page)

    def test_app_version_parity(self):
        script = Path(__file__).resolve().parents[1] / 'script' / 'sync_version.py'
        if script.exists():
            import subprocess
            res = subprocess.run([sys.executable, str(script), '--check'], capture_output=True, text=True)
            self.assertEqual(res.returncode, 0, f"App versions are out of sync across macOS and Windows:\n{res.stdout}\n{res.stderr}")

if __name__=='__main__':unittest.main()
