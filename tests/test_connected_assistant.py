"""Local only. Run with MCP SDK in the build venv. Never touches the user's projects."""
import asyncio
from contextlib import asynccontextmanager
import hashlib
import json
import os
from pathlib import Path
import queue
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

ENGINE = Path(__file__).resolve().parents[1]/'engine'
sys.path.insert(0, str(ENGINE))
try:
    import mcp
    from mcp.client.stdio import stdio_client, StdioServerParameters
    import assistant_contract as contract
except ModuleNotFoundError:
    mcp = None

EXE = os.environ.get('VIDISTUDIO_TEST_ENGINE')
CMD = [EXE] if EXE else [sys.executable, str(ENGINE/'vidistudio_engine.py')]


class Host:
    """Simulate only the editor's decision pipe. Both service processes are real."""
    def __init__(self, folder, engine=None):
        self.command = [str(engine)] if engine else CMD
        self.project = folder
        self.editors = {}
        self.library = {'private-library-token': folder}
        self.details = {}
        self.choice = 'session'
        self.events = queue.Queue()
        self.history = []
        self.env = dict(os.environ, HOME=str(folder.parent), APPDATA=str(folder.parent),
                        VIDISTUDIO_CONFIG=str(folder.parent/'config.json'), PYTHONUTF8='1')

    def start(self):
        self.process = subprocess.Popen([*self.command, 'assistant-broker','1.0.test'], stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, text=True, encoding='utf8', env=self.env)
        self.pump = threading.Thread(target=self.run,daemon=True)
        self.pump.start()
        self.wait('ready')
        self.send(command='editor',open='yes' if self.project else 'no')

    def run(self):
        for line in self.process.stdout:
            data = json.loads(line)
            self.history.append(data)
            self.events.put(data)
            if 'request' in data:
                answer = dict(reply=data['request'], choice=self.choice if data['event'] in ('approve','library_approve') else 'allow')
                if data['event']=='library':
                    items = []
                    collection = self.editors if data.get('open_only') else self.library
                    for n, (target, folder) in enumerate(collection.items(), 1):
                        name = self.details.get(folder, {}).get('name', 'Example')
                        source = self.details.get(folder, {}).get('source_type','local')
                        items.append(dict(name=name, source_type=source, target=target, path='hidden',
                                          local_playback=self.details.get(folder, {}).get('local_playback',False),
                                          label=f'{name}, Local video ({n} of {len(collection)})'))
                    answer.update(choice=self.choice if data['ask'] else 'allow',
                                  projects=items[data['offset']:][:data['limit']], total=len(items))
                if data.get('library_target'):
                    selected = self.library.get(data.get('library_target'))
                    if not selected:
                        answer['choice'] = 'stale'
                    elif self.details.get(selected, {}).get('source_type','local') not in ('local','youtube'):
                        answer['choice'] = 'unsupported'
                elif data.get('target') or self.editors:
                    selected = self.editors.get(data.get('target'))
                else:
                    selected = self.project
                if selected:
                    answer.update(folder=str(selected), project=self.details.get(selected, {}).get('id', 'demo'))
                self.send(**answer)

    def wait(self, kind, timeout=20):
        end = time.monotonic()+timeout
        while True:
            data = self.events.get(timeout=max(.01,end-time.monotonic()))
            if data['event'] == kind:
                return data

    def send(self, **data):
        if data.get('command') == 'editor':
            data.setdefault('has_local', data.get('open') == 'yes')
            data.setdefault('active_local', data['has_local'])
        self.process.stdin.write(json.dumps(data)+'\n')
        self.process.stdin.flush()

    def stop(self):
        self.process.stdin.close()
        self.process.wait(timeout=12)
        self.pump.join(2)
        self.process.stdout.close()


@asynccontextmanager
async def client(handler=None, program=None, home=None, elicitation=None):
    command = [str(program)] if program else [*CMD,'assistant-stdio']
    env = dict(HOME=str(home), APPDATA=str(home), CFFIXED_USER_HOME=str(home)) if home else None
    async with stdio_client(StdioServerParameters(command=command[0], args=command[1:], env=env)) as streams:
        async with mcp.ClientSession(*streams,message_handler=handler,elicitation_callback=elicitation) as session:
            await session.initialize()
            yield session


def fixture(folder):
    (folder/'source').mkdir(parents=True)
    (folder/'project.json').write_text(json.dumps(dict(id='demo',name='Private label',duration=4, source='source/clip.mp4',
        width=320,height=240,hasAudio=True,transcript=[],cues=[],summary='Original manual summary',
        summaryOrigin='manual',summaryGenerated=True,updatedAt=1,createdAt=1,apiKey='DO_NOT_SEND')))
    return folder


@unittest.skipUnless(mcp, 'Requires the desktop build venv with MCP')
class Integration(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = fixture(Path(temp.name)/'demo')
        self.host = Host(self.folder)
        self.host.start()
        self.addCleanup(self.host.stop)

    async def call(self, session, name, error=False, **kwargs):
        r = await session.call_tool(name, kwargs)
        self.assertEqual(r.isError, error, (name, r.content[0].text[:300]))
        if error:
            return r.content[0].text
        self.assertIsNotNone(r.structuredContent)
        return r.structuredContent

    async def test_discovery_and_scope(self):
        async with client() as c:
            tools = (await c.list_tools()).tools
            self.assertEqual({t.name for t in tools}, set(contract.TOOLS))
            for tool in tools:
                self.assertIsNotNone(tool.annotations)
                self.assertTrue(tool.outputSchema)
                self.assertEqual(tool.annotations.openWorldHint, tool.name == 'check_openai_media_models')
            await self.call(c, 'check_openai_media_models', True, url='https://example.invalid')
            await self.call(c, 'check_openai_media_models', True, input_type='image')
            state = await self.call(c,'get_connection_status')
            self.assertTrue(state['available'] and state['analysis_available'])
            self.assertFalse((await self.call(c,'get_processing_capabilities'))['paid_api_fallback'])
            self.host.project = None
            self.assertIn('library_project_id', await self.call(c,'get_active_project_context',True))
            self.host.project = self.folder
            self.host.choice = 'deny'
            await self.call(c,'get_active_project_context',True)
            self.host.choice = 'once'
            ctx = await self.call(c,'get_active_project_context')
            self.assertNotIn('Private label',json.dumps(ctx))
            self.assertNotIn('DO_NOT_SEND',json.dumps(ctx))
            self.assertNotIn(str(self.folder),json.dumps(ctx))
            self.host.choice = 'deny'
            await self.call(c,'get_processing_preferences',True)
            await self.call(c,'get_existing_summary',True)
            await self.call(c,'get_video_resource',True,resource_id='../../project.json')
            await self.call(c,'get_active_project_context',True,path='/tmp')
            self.host.choice = 'session'
            await self.call(c,'get_active_project_context',permissions=['results'])
            self.host.choice = 'deny'
            self.assertEqual((await self.call(c,'get_existing_summary'))['summary'],'Original manual summary')
            self.host.send(command='revoke')
            await asyncio.sleep(.25)
            await self.call(c,'get_existing_summary',True)

    async def test_closed_local_edits_require_named_fresh_context(self):
        other = fixture(self.folder.parent/'other')
        self.host.library['second'] = other
        self.host.details[other] = {'id':'demo'}
        original = (self.folder/'project.json').read_bytes()
        path = other/'project.json'
        self.host.project = None
        self.host.send(command='editor',open='no')
        async with client() as c:
            first, second = (await self.call(c,'list_projects'))['projects']
            key = dict(library_project_id=second['library_project_id'])
            read = await self.call(c,'get_project_details',**key)
            self.host.choice = 'deny'
            await self.call(c,'get_active_project_context',True,**key)
            self.host.choice = 'session'
            ctx = await self.call(c,'get_active_project_context',permissions=['write','results'],**key)
            self.assertNotEqual(ctx['project_id'],read['project_id'])
            self.assertTrue((await self.call(c,'get_connection_status'))['library_editing'])
            args = {k:ctx[k] for k in ('project_id','project_revision','language')}
            async def save(error, **target):
                return await self.call(c,'save_generated_summary',error,summary='Only second',**args,**target)
            await save(True)
            await save(True,library_project_id=first['library_project_id'])
            await save(True,open_project_id=first['library_project_id'],**key)
            self.host.choice='deny'
            await save(True,**key)
            self.assertEqual(path.read_bytes(),original)
            self.host.project=self.folder
            self.host.send(command='editor',open='yes',active_local=False,has_local=False)
            self.host.send(command='revoke_editors')
            self.host.choice='once'
            result=await save(False,**key)
            self.assertNotEqual(result['project_revision'],ctx['project_revision'])
            self.assertEqual(json.loads(path.read_bytes())['summary'],'Only second')
            self.assertEqual((self.folder/'project.json').read_bytes(),original)
            approvals=[e for e in self.host.history if e.get('confirm_save')]
            self.assertEqual([e['library_target'] for e in approvals],['second','second'])
            self.assertIn(contract.CONFLICT,await save(True,**key))
            del self.host.library['second']
            await self.call(c,'get_existing_summary',True)
            await self.call(c,'get_active_project_context',True,**key)
            self.assertEqual((self.folder/'project.json').read_bytes(),original)

    async def test_closed_youtube_cannot_request_an_edit_context(self):
        self.host.details[self.folder]={'source_type':'youtube'}
        self.host.project=None
        self.host.send(command='editor',open='no')
        async with client() as c:
            row,=(await self.call(c,'list_projects'))['projects']
            self.assertEqual(await self.call(c,'get_active_project_context',True,
                library_project_id=row['library_project_id']),contract.LOCAL_ONLY)
            self.assertFalse(any(e['event']=='approve' for e in self.host.history))

    async def test_no_editor_read_discovery(self):
        self.host.project = None
        self.host.send(command='editor',open='no')
        async with client() as c:
            self.assertEqual({t.name for t in (await c.list_tools()).tools},set(contract.TOOLS))
            self.assertFalse((await self.call(c,'get_connection_status'))['analysis_available'])
            self.host.choice = 'deny'
            await self.call(c,'list_projects',True)
            self.host.choice = 'session'
            listing = await self.call(c,'list_projects')
            row, = listing['projects']
            self.assertEqual(set(row), {'name','label','source_type','read_supported','processing_supported','library_project_id'})
            self.assertEqual(row['name'],'Example')
            self.assertNotIn('private-library-token', str(listing))
            await self.call(c,'get_existing_summary',True)
            self.host.project = self.folder
            self.host.send(command='editor',open='yes')
            await asyncio.sleep(.1)
            self.assertEqual(len((await c.list_tools()).tools),len(contract.TOOLS))
            self.host.choice = 'deny'
            await self.call(c,'get_active_project_context',True)
            self.host.send(command='editor',open='no')
            await asyncio.sleep(.1)
            self.assertEqual({t.name for t in (await c.list_tools()).tools},set(contract.TOOLS))

    async def test_cached_library_catalog_survives_editor_open_and_close(self):
        path = self.analysis_fixture()
        self.host.project = None
        self.host.send(command='editor',open='no')
        async with client() as c:
            # This host snapshots discovery once and ignores all later notifications.
            cached = {t.name for t in (await c.list_tools()).tools}
            self.assertEqual(cached, set(contract.TOOLS))
            self.assertFalse((await self.call(c,'get_connection_status'))['analysis_available'])
            for name in cached - contract.APP_TOOLS:
                self.assertEqual(await self.call(c,name,True),contract.NO_PROJECT)
            await self.call(c,'list_projects')
            self.host.project = self.folder
            self.host.editors = {'window': self.folder}
            self.host.send(command='editor',open='yes')
            await asyncio.sleep(.1)
            self.assertTrue((await self.call(c,'get_connection_status'))['analysis_available'])
            item, = (await self.call(c,'list_projects',open_only=True))['projects']
            target = dict(open_project_id=item['open_project_id'])
            self.host.choice = 'deny'
            await self.call(c,'get_active_project_context',True,**target)
            self.host.choice = 'session'
            run, params = await self.start_analysis(c,**target)
            resource = await self.first_clip(c,run)
            params['analysis_id'] = run['job_id']
            await self.call(c,'save_generated_transcript',segments=[dict(start_ms=0,end_ms=1000,text='[Tone]')],**params)
            saved = path.read_bytes()
            self.host.send(command='editor',open='no')
            await asyncio.sleep(.1)
            await self.call(c,'get_video_resource',True,resource_id=resource)
            await self.call(c,'save_generated_summary',True,summary='No editor',**params)
            self.assertEqual(path.read_bytes(),saved)

    async def test_all_saved_reads_without_editor_are_nonmutating(self):
        path = self.folder/'project.json'
        data = json.loads(path.read_bytes())
        data.update(transcript=[dict(id='speech', start=0, end=.5, text='Hello.')],
                    cues=[dict(id='first', start=1, end=2, text='A red square.'),
                          dict(id='second', start=3, end=4, text='End.')],
                    assistantScreenText={'auto':[dict(segments=[dict(id='tag',start=1,end=2,text='RED')])]})
        path.write_text(json.dumps(data))
        def snapshot():
            return {p.relative_to(self.folder):(p.read_bytes(),p.stat().st_mtime_ns)
                    for p in self.folder.rglob('*') if p.is_file()}
        before = snapshot()
        self.host.project = None
        self.host.send(command='editor',open='no')
        async with client() as c:
            tools = (await c.list_tools()).tools
            self.assertEqual({t.name for t in tools},set(contract.TOOLS))
            self.assertEqual({t.name for t in tools if not t.annotations.readOnlyHint},
                             contract.WRITES | contract.MEDIA | {'analyze_video','cancel_processing'})
            self.assertEqual(len(contract.APP_TOOLS),21)
            self.assertEqual(contract.APP_TOOLS & (contract.WRITES | contract.MEDIA), {'compress_video_for_attachment'})
            self.assertEqual({t.name for t in tools if 'library_project_id' in t.inputSchema['properties']},
                             contract.LIBRARY_READS | contract.WRITES |
                             {'get_active_project_context','analyze_video','compress_video_for_attachment'})
            item, = (await self.call(c,'list_projects'))['projects']
            key = dict(library_project_id=item['library_project_id'])
            self.host.choice = 'deny'
            await self.call(c,'get_project_details',True,**key)
            await self.call(c,'get_transcript',True,**key)
            self.host.choice = 'session'
            for scope in ('write','video','frames','audio'):
                await self.call(c,'get_project_details',True,permissions=[scope],**key)
            ctx = await self.call(c,'get_project_details',permissions=['transcript','results'],**key)
            self.assertTrue(ctx['read_only'] and ctx['summary_available'])
            self.assertEqual((ctx['name'],ctx['duration_ms'],ctx['transcript_segments'],ctx['descriptions']),
                             ('Example',4000,1,2))
            self.assertFalse(ctx['local_media'])
            self.assertNotIn('DO_NOT_SEND',str(ctx))
            self.assertNotIn(str(self.folder),str(ctx))
            self.host.choice = 'deny'
            versions = await self.call(c,'list_saved_results',**key)
            self.assertEqual({r['kind'] for r in versions['results']},{'transcript','summary','descriptions'})
            handle = {k:ctx[k] for k in ('project_id','project_revision')}
            for result in versions['results']:
                params = dict(kind=result['kind'],result_id=result['result_id'])
                saved = await self.call(c,'get_saved_result',**key,**handle,**params)
                self.assertEqual(saved['result']['kind'],result['kind'])
                await self.call(c,'get_saved_result',True,**key,**(handle | dict(project_revision='a'*64)),**params)
            speech = (await self.call(c,'get_transcript',**key))['segments'][0]
            self.assertEqual(speech['text'],'Hello.')
            self.assertEqual((await self.call(c,'get_transcript_segment',id=speech['id'],**key))['segments'],[speech])
            first = await self.call(c,'get_audio_descriptions',limit=1,**key)
            last = await self.call(c,'get_audio_descriptions',offset=first['next_offset'],**key)
            cue, = last['segments']
            self.assertEqual(cue['text'],'End.')
            self.assertEqual((await self.call(c,'get_description_segment',id=cue['id'],**key))['segments'],[cue])
            self.assertEqual((await self.call(c,'get_existing_summary',**key))['summary'],'Original manual summary')
            self.assertEqual((await self.call(c,'get_existing_ocr',**key))['segments'][0]['text'],'RED')
            self.assertTrue((await self.call(c,'get_dialogue_gaps',**key))['segments'])
            self.assertTrue((await self.call(c,'list_target_languages',**key))['choices'])
            self.assertTrue((await self.call(c,'get_processing_preferences',**key))['languages'])
            await self.call(c,'get_processing_preferences',True,stage='summary',**key)
            self.assertTrue((await self.call(c,'validate_description_timing',**key,**handle,
                            language=ctx['language'],segments=[dict(start_ms=1200,end_ms=2800,text='Red.')]))['valid'])
            self.assertFalse(any(e['event'] in ('check','approve','saved','analysis') for e in self.host.history))
        self.assertEqual(snapshot(),before)

    async def test_library_selection_is_separate_from_editor_and_focus(self):
        other = fixture(self.folder.parent/'second')
        path = other/'project.json'
        path.write_text(json.dumps(json.loads(path.read_text()) | dict(summary='Closed project')))
        before = [p.read_bytes() for p in (path,self.folder/'project.json')]
        self.host.library['another-private-token'] = other
        self.host.editors = {'window-A':self.folder}
        async with client() as c:
            editor = (await self.call(c,'list_projects',open_only=True))['projects'][0]['open_project_id']
            allowed = await self.call(c,'get_active_project_context',open_project_id=editor,permissions=['write','results'])
            first = (await self.call(c,'list_projects',limit=1))['projects'][0]
            second = (await self.call(c,'list_projects',offset=1))['projects'][0]
            self.assertNotEqual(first['label'], second['label'])
            self.assertNotEqual(first['library_project_id'],second['library_project_id'])
            self.assertNotIn('open_project_id',second)
            self.assertNotIn('another-private-token',str(second))
            await self.call(c,'get_existing_summary',True,library_project_id=editor)
            await self.call(c,'get_project_details',True,library_project_id=str(path))
            target = dict(library_project_id=second['library_project_id'])
            ctx = await self.call(c,'get_project_details',permissions=['results'],**target)
            self.assertNotEqual(ctx['project_id'],allowed['project_id'])
            state = await self.call(c,'get_connection_status')
            self.assertTrue(state['library_read_only'] and state['local_editor_open'])
            self.assertNotIn('write',state['authorized'])
            self.assertFalse(state['analysis_available'])
            self.assertEqual({t.name for t in (await c.list_tools()).tools},
                             set(contract.TOOLS))
            self.assertEqual((await self.call(c,'get_existing_summary',**target))['summary'],'Closed project')
            await self.call(c,'get_existing_summary',True)
            for name in (contract.WRITES | contract.MEDIA | {'analyze_video'}) - {'compress_video_for_attachment'}:
                self.assertIn('read-only', await self.call(c,name,True))
            await self.call(c,'get_active_project_context',True)
            await self.call(c,'get_active_project_context',True,open_project_id=second['library_project_id'])
            # A cached or directly connected client cannot bypass read-only enforcement.
            with subprocess.Popen([*CMD,'assistant-link'], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  text=True, encoding='utf8') as relay:
                def raw(name, args):
                    relay.stdin.write(json.dumps(dict(tool=name,args=args))+'\n')
                    relay.stdin.flush()
                    return json.loads(relay.stdout.readline())
                original = raw('list_projects',{})['result']['projects'][1]
                closed = raw('get_project_details',dict(library_project_id=original['library_project_id']))['result']
                args = {k:closed[k] for k in ('project_id','project_revision','language')}
                for name,extra in [('save_generated_summary',dict(summary='Blocked')),('analyze_video',{}),
                                   ('select_project_language',{})]:
                    self.assertIn('read-only',raw(name,args | extra)['error'])
            self.host.choice = 'deny'
            self.host.send(command='revoke_editors')
            self.host.send(command='editor', open='no')
            self.assertEqual((await self.call(c,'get_existing_summary',**target))['summary'],'Closed project')
            self.host.send(command='editor',open='yes',active_local=False,has_local=False)
            self.assertEqual((await self.call(c,'get_existing_summary',**target))['summary'],'Closed project')
            self.host.send(command='editor',open='yes')
            await self.call(c,'get_active_project_context',True,open_project_id=editor)
            self.host.choice = 'session'
            new = await self.call(c,'get_active_project_context',open_project_id=editor,permissions=['results'])
            self.assertEqual((await self.call(c,'get_existing_summary'))['summary'],'Original manual summary')
            self.assertNotEqual(new['project_id'],allowed['project_id'])
            for old in (allowed,ctx):
                await self.call(c,'save_generated_summary',True,summary='Wrong project',
                                **{k:old[k] for k in ('project_id','project_revision','language')})
            self.assertFalse(any(e['event']=='saved' for e in self.host.history))
        self.assertEqual([p.read_bytes() for p in (path,self.folder/'project.json')],before)

    async def test_library_key_scope_removal_and_source_changes(self):
        remote = fixture(self.folder.parent/'link')
        self.host.details[remote] = dict(source_type='youtube',name='A link')
        self.host.library['youtube-token'] = remote
        self.host.send(command='editor',open='yes',has_local=False,active_local=False)
        async with client() as c:
            local,link = (await self.call(c,'list_projects'))['projects']
            self.assertTrue(link['read_supported'] and link['library_project_id'])
            self.assertFalse(link['processing_supported'])
            key = dict(library_project_id=local['library_project_id'])
            self.assertEqual((await self.call(c,'get_existing_summary',**key))['summary'],'Original manual summary')
            async with client() as other:
                self.assertIn('no longer available',await self.call(other,'get_existing_summary',True,**key))
            self.host.library.pop('private-library-token')
            self.assertIn('no longer available',await self.call(c,'get_existing_summary',True,**key))
            self.host.library['private-library-token'] = self.folder
            path = self.folder/'project.json'
            path.write_text(json.dumps(json.loads(path.read_bytes()) | dict(youtubeVideoID='link')))
            self.assertEqual(await self.call(c,'get_existing_summary',True,**key),contract.LOCAL_ONLY)

    async def test_saved_youtube_link_metadata_and_content_without_fetching_media(self):
        import youtube_metadata
        self.assertEqual(set(contract.YouTubeMetadata.model_fields), set(youtube_metadata.FIELDS))
        path = self.folder/'project.json'
        ident = 'AbCdEf012_3'
        link = 'https://www.youtube.com/watch?v='+ident
        playlist = dict(id='PL000',title='Series',description='One',count=2,visibility='public',
                        publishedAt='2026-01-01T00:00:00Z',refresh_token='DO_NOT_SEND')
        metadata = dict(videoID=ident, title='Original title', description='Saved description', channelID='channel',
                        channelTitle='Channel', duration=4, visibility='unlisted', publishedAt='2026-01-01T00:00:00Z',
                        thumbnailURL='https://i.ytimg.com/vi/'+ident+'/hqdefault.jpg?key=DO_NOT_SEND',
                        captionsAvailable=True, tags=['intro','sample'], language='hi', audioLanguage='en',
                        categoryID='22', embeddable=False, uploadStatus='processed', liveStatus='none',
                        viewCount='100', likeCount='0', commentCount=8, fetchedAt=time.time()-3600,
                        playlists=[playlist], openedFromPlaylist=playlist, playlistChannelTitle='Publisher',
                        playlistLookupStatus='available', access_token='DO_NOT_SEND')
        data = json.loads(path.read_bytes()) | dict(sourceType='youtube',source='',youtubeURL=link+'&key=DO_NOT_SEND',
                    youtubeMetadata=metadata, youtubePlaybackVideo={'path':'source/clip.mp4'},
                    transcript=[dict(id='row', start=0, end=.5, text='Saved speech')],
                    cues=[dict(id='description', start=1, end=2.5, text='Saved description')],
                    assistantScreenText={'auto':[dict(segments=[dict(id='tag',start=1,end=2,text='TITLE')])]})
        path.write_text(json.dumps(data))
        before = path.read_bytes()
        self.host.details[self.folder] = dict(source_type='youtube', name='A project name')
        self.host.project = None
        self.host.send(command='editor', open='no')
        async with client() as c:
            listing = await self.call(c,'list_projects')
            row, = listing['projects']
            self.assertTrue(row['read_supported'])
            self.assertFalse(row['processing_supported'])
            self.assertNotIn('open_project_id',row)
            self.assertNotIn(ident,str(listing))
            self.assertNotIn('Original title',str(listing))
            key = dict(library_project_id=row['library_project_id'])
            self.host.choice = 'deny'
            await self.call(c,'get_project_details',True,**key)
            self.host.choice = 'session'
            ctx = await self.call(c,'get_project_details',**key)
            self.assertEqual(ctx['source_type'],'youtube')
            self.assertTrue(ctx['read_only'])
            self.assertFalse(ctx['local_media'])
            self.assertEqual(ctx['youtube_url'], link)
            self.assertEqual(ctx['youtube_video_id'], ident)
            self.assertEqual(ctx['youtube_metadata_status'],'saved')
            self.assertNotIn('DO_NOT_SEND',str(ctx))
            self.assertNotIn('source/clip',str(ctx))
            self.assertEqual(ctx['name'],'A project name')
            self.assertEqual(set(ctx['youtube_metadata']),set(youtube_metadata.FIELDS))
            for field in set(youtube_metadata.FIELDS)-{'thumbnailURL','playlists','openedFromPlaylist'}:
                self.assertEqual(ctx['youtube_metadata'][field],metadata[field])
            self.assertEqual(ctx['youtube_metadata']['playlists'][0]['title'],'Series')
            self.assertEqual(ctx['youtube_metadata']['openedFromPlaylist']['count'],2)
            self.assertEqual(ctx['youtube_metadata']['thumbnailURL'],metadata['thumbnailURL'].split('?')[0])
            self.assertEqual(set((await self.call(c,'get_connection_status'))['authorized']),
                             {'projects','metadata','youtube_details'})
            self.host.choice='deny'
            await self.call(c,'get_transcript',True,**key)
            self.host.choice='session'
            self.assertEqual((await self.call(c,'get_transcript',**key))['segments'][0]['text'],'Saved speech')
            self.assertEqual((await self.call(c,'get_existing_summary',**key))['summary'],'Original manual summary')
            self.assertEqual((await self.call(c,'get_audio_descriptions',**key))['segments'][0]['text'],'Saved description')
            self.assertEqual((await self.call(c,'get_existing_ocr',**key))['segments'][0]['text'],'TITLE')
            saved = await self.call(c,'list_saved_results',**key)
            self.assertEqual(len(saved['results']),3)
            for version in saved['results']:
                await self.call(c,'get_saved_result',kind=version['kind'],result_id=version['result_id'],
                                project_id=saved['project_id'],project_revision=saved['project_revision'],**key)
            self.host.send(command='editor',open='yes',has_local=True)
            self.assertEqual((await self.call(c,'get_project_details',**key))['youtube_url'],link)
            self.assertEqual(await self.call(c,'get_processing_preferences',True,stage='summary',**key),contract.LOCAL_ONLY)
            self.assertTrue((await self.call(c,'get_connection_status'))['library_read_only'])
            self.assertIn('analyze_video',{t.name for t in (await c.list_tools()).tools})
            for name in contract.WRITES | contract.MEDIA | {'analyze_video','get_video_resource'}:
                await self.call(c,name,True)
            self.assertFalse(any(e['event'] in ('check','approve','saved','analysis','activity') for e in self.host.history))
            self.assertEqual(before,path.read_bytes())

    async def test_saved_language_order_and_explicit_auto_without_switching(self):
        import language_results as lr
        path = self.folder/'project.json'
        data = json.loads(path.read_bytes()) | dict(sourceType='youtube',source='',
                youtubeURL='https://www.youtube.com/watch?v=AbCdEf012_3')
        lr.migrate(data)
        for code, state in [('hi','saved'), ('mr','saved'), ('fr','draft')]:
            record = lr.record(data,'summary',code,dict(summary=code+' text'),state=state)
            data['languageResults'].append(record)
            if state == 'saved':
                data['activeResultIDs'][code] = dict(summary=record['id'])
        data['selectedLanguage'] = 'hi'
        lr.project(data)
        path.write_text(json.dumps(data))
        before = path.read_bytes()
        self.host.project = None
        self.host.details[self.folder] = dict(source_type='youtube')
        self.host.send(command='editor',open='no')
        async with client() as c:
            key = dict(library_project_id=(await self.call(c,'list_projects'))['projects'][0]['library_project_id'])
            details = await self.call(c,'get_project_details',**key)
            page = await self.call(c,'list_saved_results',limit=1,**key)
            self.assertEqual(page['next_offset'],1)
            self.assertEqual(details['saved_languages'],page['saved_languages'])
            self.assertEqual([r['name'] for r in page['saved_languages']],['Hindi','Auto','Marathi'])
            self.assertEqual(page['results'][0]['language'],'hi')
            self.assertFalse((await self.call(c,'list_saved_results',kind='transcript',**key))['saved_languages'])
            auto = await self.call(c,'list_saved_results',language='auto',**key)
            self.assertEqual(auto['saved_languages'],[dict(code='auto',name='Auto',kinds=['summary'])])
            result = await self.call(c,'get_saved_result',kind='summary',result_id=auto['results'][0]['result_id'],
                                     project_id=auto['project_id'],project_revision=auto['project_revision'],**key)
            self.assertEqual(result['summary'],'Original manual summary')
            self.assertEqual((await self.call(c,'get_project_details',**key))['language'],'hi')
            self.assertFalse((await self.call(c,'get_connection_status'))['editor_open'])
        self.assertEqual(path.read_bytes(),before)

    async def test_saved_transcript_with_blank_speakers_needs_no_editor(self):
        path = self.folder/'project.json'
        rows = [dict(id=f'row-{i}',start=i,end=i+.75,text=f'Line {i}',speaker=speaker)
                for i,speaker in enumerate(('', ' \t ', 'Host'))]
        data = json.loads(path.read_bytes()) | dict(sourceType='youtube',source='',
                youtubeURL='https://www.youtube.com/watch?v=AbCdEf012_3',transcript=rows)
        path.write_text(json.dumps(data))
        before = path.read_bytes()
        self.host.details[self.folder] = dict(source_type='youtube')
        self.host.project = None
        self.host.send(command='editor',open='no')
        async with client() as c:
            key = dict(library_project_id=(await self.call(c,'list_projects'))['projects'][0]['library_project_id'])
            page = await self.call(c,'get_transcript',**key)
            segments = page['segments']
            self.assertEqual([(r['start_ms'],r['end_ms'],r['text']) for r in segments],
                             [(i*1000,i*1000+750,row['text']) for i,row in enumerate(rows)])
            for row in segments[:2]:
                self.assertNotIn('speaker',row)
                single = await self.call(c,'get_transcript_segment',id=row['id'],**key)
                self.assertEqual(single['segments'],[row])
            self.assertEqual(segments[2]['speaker'],'Host')
            saved = await self.call(c,'list_saved_results',**key)
            version, = [v for v in saved['results'] if v['kind']=='transcript']
            result = await self.call(c,'get_saved_result',kind='transcript',result_id=version['result_id'],
                                     project_id=saved['project_id'],project_revision=saved['project_revision'],**key)
            self.assertEqual(result['segments'],segments)
            self.assertFalse((await self.call(c,'get_connection_status'))['editor_open'])
        self.assertEqual(path.read_bytes(),before)

    async def test_unavailable_youtube_metadata_never_invalidates_saved_text(self):
        path = self.folder/'project.json'
        self.host.details[self.folder] = dict(source_type='youtube')
        link = 'https://www.youtube.com/watch?v=AbCdEf012_3'
        data = json.loads(path.read_bytes()) | dict(sourceType='youtube',youtubeURL=link,duration=0,
                                                    source='',transcript=[],cues=[])
        self.host.send(command='editor',open='yes',has_local=False,active_local=False)
        async with client() as c:
            key = dict(library_project_id=(await self.call(c,'list_projects'))['projects'][0]['library_project_id'])
            for value,status in [(None,'not_saved'),(dict(fetchedAt=1),'expired'),
                                 (dict(fetchedAt=time.time(),videoID='00000000000'),'unavailable'),
                                 (dict(fetchedAt=time.time(),title={'token':'DO_NOT_SEND'}),'unavailable')]:
                path.write_text(json.dumps(data | dict(youtubeMetadata=value)))
                details = await self.call(c,'get_project_details',**key)
                self.assertEqual(details['youtube_metadata_status'],status)
                self.assertEqual(details['youtube_url'],link)
                self.assertNotIn('youtube_metadata',details)
                self.assertEqual((await self.call(c,'get_existing_summary',**key))['summary'],'Original manual summary')
                for tool in ('get_transcript','get_audio_descriptions','get_existing_ocr'):
                    self.assertEqual((await self.call(c,tool,**key))['segments'],[])
            path.write_text(json.dumps(data | dict(youtubeURL='file:///DO_NOT_SEND')))
            self.assertNotIn('youtube_url',await self.call(c,'get_project_details',**key))
            path.write_text(json.dumps(data | dict(sourceType='upload',youtubeURL='')))
            await self.call(c,'get_existing_summary',True,**key)

    async def test_choose_project_before_multi_editor_writes(self):
        second = fixture(self.folder.parent/'second')
        self.host.editors = {'window-A':self.folder,'window-B':second}
        self.host.send(command='editor', open='yes', multiple=True)
        original = (self.folder/'project.json').read_bytes()
        async with client() as c:
            self.assertTrue((await self.call(c,'get_connection_status'))['multiple_projects'])
            self.assertIn('ask the user', await self.call(c,'get_active_project_context',True))
            self.host.choice = 'deny'
            await self.call(c,'list_projects',True,open_only=True)
            self.host.choice = 'session'
            all_items = await self.call(c,'list_projects')
            self.assertNotIn('open_project_id', str(all_items))
            first_page = await self.call(c,'list_projects',open_only=True,limit=1)
            second_page = await self.call(c,'list_projects',open_only=True,offset=first_page['next_offset'])
            one, two = first_page['projects'][0], second_page['projects'][0]
            self.assertNotEqual(one['label'],two['label'])
            self.assertNotIn('window-',str([one,two]))
            self.assertNotIn(str(self.folder.parent),str([one,two]))
            a,b = one['open_project_id'],two['open_project_id']
            self.assertNotEqual(a,b)
            await self.call(c,'get_active_project_context',True,open_project_id='a'*32)
            ctx = await self.call(c,'get_active_project_context',open_project_id=b,permissions=['results','write','transcript'])
            fields = {k:ctx[k] for k in ('project_id','language','project_revision')}
            self.assertNotIn('write',(await self.call(c,'get_connection_status'))['authorized'])
            cue = [dict(start_ms=1000,end_ms=2500,text='Blue.')]
            selection=dict(kind='transcript',result_id='a'*32)
            for tool in sorted(contract.WRITES):
                payload = dict(summary='New text') if tool=='save_generated_summary' else dict(segments=cue)
                if tool in ('copy_results','translate_results'):
                    payload=dict(target_language='hi',selections=[selection])
                elif tool in ('select_project_language','generate_narration'):
                    payload={}
                elif tool in contract.RESULT_WRITES:
                    payload=selection
                for choice in ({}, dict(open_project_id=a)):
                    self.assertIn('ask the user',await self.call(c,tool,True,**payload,**fields,**choice))
            self.host.choice = 'deny'
            await self.call(c,'save_generated_summary',True,open_project_id=b,summary='Denied',**fields)
            self.host.choice = 'once'
            for tool, payload in [('save_generated_transcript',dict(segments=[dict(start_ms=0,end_ms=500,text='Hello')])),
                                  ('save_generated_descriptions',dict(segments=cue)),
                                  ('save_generated_summary',dict(summary='Second only'))]:
                saved = await self.call(c,tool,open_project_id=b,**payload,**fields)
                fields['project_revision'] = saved['project_revision']
            self.assertEqual(len([e for e in self.host.history if e.get('confirm_save')]),4)
            self.assertEqual((self.folder/'project.json').read_bytes(),original)
            self.assertIn('Second only',(second/'project.json').read_text())
            new = await self.call(c,'get_active_project_context',open_project_id=a)
            self.assertNotEqual(new['project_id'],ctx['project_id'])
            await self.call(c,'save_generated_summary',True,open_project_id=a,summary='Wrong',**fields)
            self.assertEqual((self.folder/'project.json').read_bytes(),original)
        async with client() as other:
            await self.call(other,'get_active_project_context',True,open_project_id=b)
            self.assertEqual((self.folder/'project.json').read_bytes(),original)

    async def test_no_open_projects_is_not_the_gallery(self):
        self.host.project = None
        self.host.send(command='editor',open='no')
        async with client() as c:
            self.assertFalse((await self.call(c,'get_connection_status'))['multiple_projects'])
            self.assertEqual((await self.call(c,'list_projects',open_only=True))['projects'],[])
            self.assertEqual((await self.call(c,'list_projects'))['total'],1)

    async def test_tool_list_changed_and_shutdown(self):
        signals = asyncio.Queue()
        async def receive(message):
            if isinstance(getattr(message,'root',None),mcp.types.ToolListChangedNotification):
                signals.put_nowait(True)
        async with client(receive) as c:
            self.assertEqual(len((await c.list_tools()).tools),45)
            self.host.send(command='editor',open='no')
            await asyncio.sleep(.1)
            self.assertEqual({t.name for t in (await c.list_tools()).tools},set(contract.TOOLS))
            await self.call(c,'save_generated_ocr',True)
            self.host.send(command='stop')
            await asyncio.wait_for(signals.get(),7)
            self.assertFalse((await c.list_tools()).tools)
            self.assertFalse(json.loads((await c.read_resource('vidistudio://connection/status')).contents[0].text)['available'])
            for tool in contract.TOOLS:
                await self.call(c,tool,True)

    @unittest.skipIf(EXE,'Raw Python peers are deliberately refused by a frozen broker.')
    async def test_replayed_ticket_is_rejected(self):
        import assistant_ipc
        conn = assistant_ipc.connect()
        try:
            packet = dict(ticket=conn.receive()['ticket'],tool='get_connection_status',args={})
            conn.send(packet)
            self.assertNotEqual(conn.receive()['ticket'],packet['ticket'])
            conn.send(packet)
            if os.name == 'nt':
                with self.assertRaises(assistant_ipc.pywintypes.error) as ended:
                    conn.receive()
                self.assertIn(ended.exception.winerror, (109, 232, 233))  # broken or disconnected pipe
            else:
                with self.assertRaises((EOFError, OSError)):
                    conn.receive()
            for _ in range(20):
                if any(item.get('status')=='Authentication failed' for item in self.host.history):
                    break
                await asyncio.sleep(.01)
            self.assertTrue(any(item.get('status')=='Authentication failed' for item in self.host.history))
            self.assertNotIn(packet['ticket'],json.dumps(self.host.history))
        finally:
            conn.close()

    async def test_preference_and_input_limits(self):
        async with client() as c:
            ctx = await self.call(c,'get_active_project_context',permissions=['results','write','transcript'])
            config_path = self.folder.parent/'config.json'
            config_path.write_text(json.dumps(dict(videoProcessing='static',openAIProfile='custom',openAIDetail='high',
                apiKey='DO_NOT_SEND',prompts={'summary':{'user_prompt':'DO_NOT_SEND'}})))
            prefs = await self.call(c,'get_processing_preferences')
            self.assertEqual(prefs['video_processing'],'static')
            self.assertEqual(prefs['output_detail'],'high')
            self.assertEqual(prefs['private_overrides'],['summary'])
            self.assertIn('writing_guidance',prefs)
            self.assertNotIn('DO_NOT_SEND',json.dumps(prefs))
            config_path.write_text(json.dumps(dict(apiKey='DO_NOT_SEND', prompts={
                k:dict(user_prompt='My '+k+' guidance') for k in ('transcript','summary','audio_descriptions')})))
            for stage in ('transcript','summary','audio_descriptions'):
                request=contract.validate('get_processing_preferences',dict(stage=stage))
                self.assertIn('prompts',contract.scopes('get_processing_preferences',request))
                result=await self.call(c,'get_processing_preferences',stage=stage)
                self.assertTrue(result['stage_prompt']['user_prompt'].startswith('My '+stage+' guidance'))
                self.assertNotIn('DO_NOT_SEND',json.dumps(result))
                self.assertTrue(result['stage_prompt']['system_instruction'])
            v = {k:ctx[k] for k in ('project_id','language','project_revision')}
            path = self.folder/'project.json'
            before = path.read_bytes()
            cue = dict(start_ms=10,end_ms=1000,text='Hi')
            for bad in [[],[cue,cue],[dict(cue,text=' ')],[dict(cue,end_ms=4001)],
                        [dict(cue,words=[dict(cue,start_ms=2)])],[dict(cue,start_ms=-1)],
                        [dict(cue,id='0'*32)],[dict(cue,start_ms=True)]]:
                await self.call(c,'save_generated_transcript',True,segments=bad,**v)
            await self.call(c,'list_projects',True,limit=101)
            await self.call(c,'save_generated_summary',True,summary='x',**(v|{'language':'wrong-code'}))
            await self.call(c,'save_generated_ocr',True,segments=[dict(cue,box=[0.9,0.,.4,1.])],**v)
            await self.call(c,'save_generated_ocr',True,segments=[dict(cue,frame_ms=1200)],**v)
            await self.call(c,'get_transcript',True,start_ms=200,end_ms=100)
            await self.call(c,'extract_video_frames',True,count=13)
            self.assertEqual(before,path.read_bytes())

    async def test_approved_project_change_denies_access(self):
        async with client() as c:
            await self.call(c,'get_active_project_context',permissions=['results'])
            self.host.project = fixture(self.folder.parent/'different')
            await self.call(c,'get_existing_summary',True)
            self.assertNotIn('results',(await self.call(c,'get_connection_status'))['authorized'])

    async def test_youtube_editor_advertises_saved_reads_and_blocks_processing(self):
        self.host.editors = {'window-remote': self.folder}
        self.host.details[self.folder] = dict(source_type='youtube',name='A link')
        self.host.send(command='editor', open='yes', has_local=False, active_local=False)
        async with client() as c:
            state = await self.call(c,'get_connection_status')
            self.assertTrue(state['editor_open'])
            self.assertFalse(state['active_project_supported'] or state['local_editor_open'] or state['analysis_available'])
            self.assertEqual(state['state'], 'library')
            self.assertIn('YouTube projects are readable', state['message'])
            self.assertTrue((await self.call(c,'get_processing_capabilities'))['youtube_requires_local_playback'])
            self.assertEqual({t.name for t in (await c.list_tools()).tools},set(contract.TOOLS))
            opened = (await self.call(c,'list_projects',open_only=True))['projects'][0]
            self.assertFalse(opened['processing_supported'])
            self.assertNotIn('open_project_id', opened)
            self.assertEqual(opened['source_type'], 'youtube')
            # Cached calls must not even cause a project approval prompt.
            for name in sorted(set(contract.TOOLS) - contract.APP_TOOLS):
                self.assertEqual(await self.call(c,name,True),contract.LOCAL_ONLY,name)
            self.assertFalse(any(e['event'] in ('approve','check') for e in self.host.history))

    async def test_youtube_metadata_blocks_editor_access_even_with_a_stale_local_window(self):
        path = self.folder/'project.json'
        original = json.loads(path.read_bytes())
        for marker in [dict(sourceType='youtube'),dict(youtubeVideoID='hidden'),
                       dict(youtubeURL='https://www.youtube.com/watch?v=example'),
                       dict(cloudVideo={'bucket':'remote'}),dict(sourceType='url'),
                       dict(source='https://example.invalid/movie.mp4')]:
            with self.subTest(marker=list(marker)):
                path.write_text(json.dumps(original | marker | dict(youtubePlaybackVideo={'path':'source/clip.mp4'})))
                before = path.read_bytes()
                async with client() as c:
                    response = await self.call(c,'get_active_project_context',True,
                                               permissions=['results','write','transcript','audio','video','frames'])
                    self.assertEqual(response,contract.LOCAL_ONLY)
                    self.assertNotIn('youtube.com',response)
                    self.assertFalse((await self.call(c,'get_connection_status'))['authorized'])
                    for name in ('get_existing_summary','get_existing_ocr','get_audio_descriptions',
                                 'get_transcript','get_processing_preferences','prepare_video_for_analysis'):
                        self.assertEqual(await self.call(c,name,True),contract.LOCAL_ONLY)
                    self.assertEqual(before,path.read_bytes())

    async def test_youtube_transition_clears_prepared_resources_despite_stale_editor(self):
        path = self.folder/'project.json'
        original = path.read_bytes()
        ffmpeg = str(Path(EXE).parent/'media'/('ffmpeg.exe' if os.name=='nt' else 'ffmpeg')) if EXE else 'ffmpeg'
        if not shutil.which(ffmpeg):
            self.skipTest('Missing FFmpeg')
        subprocess.run([ffmpeg,'-v','error','-f','lavfi','-i','color=blue:s=320x240:d=4',
                        '-c:v','libx264',str(self.folder/'source/clip.mp4')],check=True)
        async with client() as c:
            await self.call(c,'get_active_project_context',permissions=['video','audio'])
            job = await self.call(c,'prepare_video_for_analysis',strategy='original')
            for _ in range(100):
                if job['state'] not in ('running','queued'):
                    break
                await asyncio.sleep(.04)
                job = await self.call(c,'get_processing_status',job_id=job['job_id'])
            self.assertEqual(job['state'],'completed',job)
            rid = job['resources'][0]['resource_id']
            await self.call(c,'get_video_resource',resource_id=rid)
            path.write_text(json.dumps(json.loads(original) | dict(sourceType='youtube')))
            self.assertEqual(await self.call(c,'get_video_resource',True,resource_id=rid),contract.LOCAL_ONLY)
            self.assertFalse((await self.call(c,'get_connection_status'))['authorized'])
            self.assertEqual(await self.call(c,'get_processing_status',True,job_id=job['job_id']),contract.LOCAL_ONLY)
            path.write_bytes(original)
            await self.call(c,'get_active_project_context',permissions=['video','audio'])
            await self.call(c,'get_video_resource',True,resource_id=rid)
            await self.call(c,'get_processing_status',True,job_id=job['job_id'])

    async def test_mixed_editors_issue_only_local_choices(self):
        remote = fixture(self.folder.parent/'link')
        path = remote/'project.json'
        path.write_text(json.dumps(json.loads(path.read_bytes()) | dict(sourceType='youtube')))
        before = path.read_bytes()
        self.host.editors = {'link':remote, 'upload':self.folder}
        self.host.details = {remote:dict(name='Same',source_type='youtube'),self.folder:dict(name='Same')}
        self.host.send(command='editor',open='yes',multiple=True,active_local=False,has_local=True)
        async with client() as c:
            state = await self.call(c,'get_connection_status')
            self.assertTrue(state['multiple_projects'] and state['local_editor_open'])
            self.assertFalse(state['active_project_supported'] or state['analysis_available'])
            self.assertIn(contract.LOCAL_ONLY,state['message'])
            self.assertEqual(len((await c.list_tools()).tools),len(contract.TOOLS))
            self.assertIn(contract.LOCAL_ONLY,await self.call(c,'get_active_project_context',True))
            link,local=(await self.call(c,'list_projects',open_only=True))['projects']
            self.assertNotIn('open_project_id',link)
            self.assertFalse(link['processing_supported'])
            self.assertTrue(local['processing_supported'])
            token = local['open_project_id']
            ctx=await self.call(c,'get_active_project_context',open_project_id=token,permissions=['results','write'])
            fields={k:ctx[k] for k in ('project_id','project_revision','language')}
            await self.call(c,'save_generated_summary',summary='Local only.',open_project_id=token,**fields)
            self.assertEqual(path.read_bytes(),before)
            self.assertEqual(json.loads((self.folder/'project.json').read_bytes())['summary'],'Local only.')
            self.assertFalse(any(e.get('target')=='link' for e in self.host.history))

    async def test_roundtrip(self):
        async with client() as c:
            ctx = await self.call(c,'get_active_project_context', permissions=['transcript','write','results'])
            version = {k:ctx[k] for k in ('language','project_id','project_revision')}
            args = [dict(start_ms=100, end_ms=900, text='Welcome',speaker='Presenter',
                         words=[dict(start_ms=110, end_ms=850,text='Welcome')])]
            new = await self.call(c,'save_generated_transcript',segments=args,**version)
            await self.call(c,'save_generated_transcript',True,segments=args,**version)
            version['project_revision'] = new['project_revision']
            row = (await self.call(c,'get_transcript'))['segments'][0]
            self.assertEqual((await self.call(c,'get_transcript_segment',id=row['id']))['segments'][0],row)
            self.assertEqual(row['speaker'],'Presenter')
            self.assertEqual(row['words'][0]['end_ms'],850)
            row.pop('words')
            row['text']='Hello'
            new = await self.call(c,'update_transcript_segments',segments=[row],**version)
            version['project_revision'] = new['project_revision']
            self.assertEqual(len((await self.call(c,'get_dialogue_gaps'))['segments']),2)
            bad = [dict(start_ms=50,end_ms=300,text='An overlap')]
            self.assertFalse((await self.call(c,'validate_description_timing',segments=bad,**version))['valid'])
            await self.call(c,'save_generated_descriptions',True,segments=bad,**version)
            cues = [dict(start_ms=1000,end_ms=2300,text='A blue box.'),dict(start_ms=2400,end_ms=4000,text='Black screen.')]
            new = await self.call(c,'save_generated_descriptions',segments=cues,**version)
            version['project_revision'] = new['project_revision']
            old = (await self.call(c,'get_audio_descriptions'))['segments']
            row = (await self.call(c,'get_description_segment',id=old[0]['id']))['segments'][0]
            row['text']='A red box.'
            new = await self.call(c,'update_description_segments',segments=[row],**version)
            current = (await self.call(c,'get_audio_descriptions'))['segments']
            self.assertEqual(current[1],old[1])
            self.assertEqual(current[0]['text'],row['text'])
            version['project_revision'] = new['project_revision']
            new = await self.call(c,'save_generated_ocr',segments=[dict(**cues[0],box=[0.,0.,.5,.5],frame_ms=1500)],**version)
            version['project_revision']=new['project_revision']
            row = (await self.call(c,'get_existing_ocr'))['segments'][0]
            row['text']='Title'
            new = await self.call(c,'update_ocr_segments',segments=[row],**version)
            version['project_revision'] = new['project_revision']
            self.assertEqual((await self.call(c,'get_existing_ocr'))['segments'][0]['text'],'Title')
            new = await self.call(c,'save_generated_summary',summary='Two boxes',chapters=[
                dict(start_ms=0,end_ms=4000,title='Title',summary='Hello')],**version)
            self.assertEqual(len((await self.call(c,'get_existing_summary'))['chapters']),1)
            path = self.folder/'project.json'
            project = json.loads(path.read_text())
            self.assertTrue(any(r['payload'].get('summary')=='Original manual summary' for r in project['languageResults']))
            version['project_revision'] = new['project_revision']
            path.write_text(json.dumps(project | {'updatedAt': 55}))
            await self.call(c,'save_generated_summary',True,summary='Stale',**version)
            self.assertEqual(json.loads(path.read_text())['updatedAt'],55)
            self.assertNotIn('Two boxes', json.dumps(self.host.history))

    async def test_restart_cannot_reuse_permissions_or_handles(self):
        async with client() as c:
            grant = await self.call(c,'get_active_project_context',permissions=['results','write'])
            self.host.send(command='stop')
            await asyncio.to_thread(self.host.process.wait,12)
            self.host.stop()
            self.assertFalse((await c.list_tools()).tools)
            self.host.choice = 'deny'
            self.host.start()
            self.assertEqual(len((await c.list_tools()).tools),len(contract.TOOLS))
            await self.call(c,'get_existing_summary',True)
            self.host.choice = 'session'
            fresh = await self.call(c,'get_active_project_context',permissions=['write'])
            self.assertNotEqual(grant['project_id'],fresh['project_id'])
            await self.call(c,'save_generated_summary',True,summary='stale',language=grant['language'],
                            project_id=grant['project_id'],project_revision=grant['project_revision'])

    async def test_concurrent_saves_preserve_first_commit(self):
        async with client() as first,client() as second:
            async def version(c):
                data=await self.call(c,'get_active_project_context',permissions=['write'])
                return {k:data[k] for k in ('language','project_id','project_revision')}
            a,b=await version(first),await version(second)
            self.assertEqual(a['project_revision'],b['project_revision'])
            self.assertNotEqual(a['project_id'],b['project_id'])
            results=await asyncio.gather(first.call_tool('save_generated_summary',dict(a,summary='First candidate')),
                                         second.call_tool('save_generated_summary',dict(b,summary='Other candidate')))
            self.assertEqual(sum(1 for item in results if not item.isError),1)
            saved=json.loads((self.folder/'project.json').read_bytes())
            self.assertIn(saved['summary'],('First candidate','Other candidate'))
            self.assertEqual(sum(1 for item in saved['languageResults'] if item.get('assistantGenerated')),1)
            self.assertTrue(any(item['payload'].get('summary')=='Original manual summary' for item in saved['languageResults']))

    async def test_corrupt_video_is_not_served_as_original(self):
        path=self.folder/'source/clip.mp4'
        path.write_bytes(b'Unrelated file content.')
        async with client() as c:
            await self.call(c,'get_active_project_context',permissions=['audio','video','frames'])
            for name,params in [('prepare_video_for_analysis',dict(strategy='original')),
                                ('extract_video_frames',dict(sampling='interval'))]:
                job=await self.call(c,name,**params)
                for _ in range(100):
                    if job['state'] not in ('running','queued'):
                        break
                    await asyncio.sleep(.05)
                    job=await self.call(c,'get_processing_status',job_id=job['job_id'])
                self.assertEqual(job['state'],'failed',job)
                self.assertFalse(job['resources'])
                self.assertNotIn('Unrelated file content.',json.dumps(job))
                self.assertNotIn(str(path),json.dumps(job))
        self.assertEqual(path.read_bytes(),b'Unrelated file content.')

    async def test_large_copy_budget_overlap_and_resume(self):
        ffmpeg = str(Path(EXE).parent/'media'/('ffmpeg.exe' if os.name=='nt' else 'ffmpeg')) if EXE else 'ffmpeg'
        if not shutil.which(ffmpeg):
            self.skipTest('Missing FFmpeg')
        path=self.folder/'source/clip.mp4'
        subprocess.run([ffmpeg,'-v','error','-f','lavfi','-i','testsrc2=s=640x360:d=4:r=25',
                        '-c:v','libx264','-preset','ultrafast','-qp','0',str(path)],check=True)
        # Generate a valid large ISO BMFF free box even with different libx264 builds.
        with path.open('ab') as out:
            out.write((5_000_008).to_bytes(4,'big')+b'free'+bytes(5_000_000))
        self.assertGreater(path.stat().st_size,4_000_000)
        original=hashlib.sha256(path.read_bytes()).digest()
        async with client() as c:
            await self.call(c,'get_active_project_context',permissions=['video','audio'])
            async def job(**options):
                item=await self.call(c,'prepare_video_for_analysis',**options)
                for _ in range(200):
                    if item['state'] not in ('queued','running'):
                        break
                    await asyncio.sleep(.05)
                    item=await self.call(c,'get_processing_status',job_id=item['job_id'])
                return item
            self.assertEqual((await job(strategy='original'))['state'],'failed')
            optimized=await job(strategy='auto',target_mb=1)
            self.assertEqual(optimized['state'],'completed',optimized)
            self.assertLessEqual(optimized['resources'][0]['size'],1_000_000)
            first=await job(strategy='segmented',segment_ms=2500,overlap_ms=300,scene_aware=True)
            self.assertEqual(first['state'],'completed',first)
            self.assertEqual(first['next_start_ms'],first['resources'][0]['end_ms']-300)
            retry=await job(strategy='segmented',segment_ms=2500,overlap_ms=300,scene_aware=True)
            self.assertEqual(first['job_id'],retry['job_id'])
            second=await job(strategy='segmented',start_ms=first['next_start_ms'],segment_ms=2500,overlap_ms=300)
            self.assertEqual(second['resources'][0]['start_ms'],first['next_start_ms'])
            self.assertEqual(second['resources'][0]['end_ms'],4000)
            self.assertIsNone(second.get('next_start_ms'))
            self.assertEqual((await job(strategy='segmented',segment_ms=1500,overlap_ms=750))['state'],'failed')
            started=await self.call(c,'extract_video_frames',sampling='interval',count=12,interval_ms=250)
            cancelled=await self.call(c,'cancel_processing',job_id=started['job_id'])
            self.assertEqual(cancelled['state'],'cancelled')
            self.assertFalse(cancelled['resources'])
            self.host.send(command='clear')
            await asyncio.sleep(.15)
            await self.call(c,'get_video_resource',True,resource_id=first['resources'][0]['resource_id'])
        self.assertEqual(hashlib.sha256(path.read_bytes()).digest(),original)

    def analysis_fixture(self, sound=True):
        ffmpeg = str(Path(EXE).parent/'media'/('ffmpeg.exe' if os.name=='nt' else 'ffmpeg')) if EXE else 'ffmpeg'
        if not shutil.which(ffmpeg):
            self.skipTest('Missing FFmpeg')
        extra = ['-f','lavfi','-i','sine=frequency=440:d=1','-c:a','aac'] if sound else []
        subprocess.run([ffmpeg,'-v','error','-f','lavfi','-i','color=blue:s=320x240:d=4',
                        *extra,'-c:v','libx264',str(self.folder/'source/clip.mp4')],check=True)
        path = self.folder/'project.json'
        info = json.loads(path.read_bytes())
        for key in ('summary','summaryOrigin','summaryGenerated'):
            info.pop(key,None)
        path.write_text(json.dumps(info | dict(hasAudio=sound)))
        return path

    async def start_analysis(self, c, **target):
        context = await self.call(c,'get_active_project_context',**target,
                                  permissions=['transcript','results','audio','video','frames','write'])
        params = {k:context[k] for k in ('project_id','project_revision','language')} | target
        job = await self.call(c,'analyze_video',**params)
        self.assertEqual(job['analysis']['stage'],'transcript')
        return job, params

    async def first_clip(self, c, run):
        for i in range(120):
            media = await self.call(c,'get_processing_status',job_id=run['analysis']['media_job_id'])
            if media['state'] not in ('queued','running'):
                break
            await asyncio.sleep(.05)
        self.assertEqual(media['state'],'completed',media)
        item, = media['resources']
        await self.call(c,'get_video_resource',resource_id=item['resource_id'])
        return item['resource_id']

    async def test_full_analysis_order_verified_saves_progress_and_provenance(self):
        await self.check_analysis_order(False)

    async def test_full_analysis_without_editor(self):
        self.host.project=None
        self.host.send(command='editor',open='no')
        await self.check_analysis_order(True)

    def attach_youtube(self, path):
        copy = self.folder/'playback'/('a'*32+'.mp4')
        copy.parent.mkdir()
        (self.folder/'source/clip.mp4').rename(copy)
        asset = dict(path=copy.relative_to(self.folder).as_posix(), duration=4, hasAudio=True,
                     sourceName=r'C:\private\Original clip.mp4', useYouTubePlayer=True)
        data = json.loads(path.read_bytes()) | dict(sourceType='youtube', source='', hasAudio=False,
                youtubeURL='https://www.youtube.com/watch?v=AbCdEf012_3', youtubePlaybackVideo=asset)
        path.write_text(json.dumps(data))
        self.host.details[self.folder] = dict(source_type='youtube', local_playback=True)
        self.host.project = None
        self.host.send(command='editor',open='no')
        return copy

    async def test_youtube_playback_check_only_and_stale_attachment(self):
        path = self.analysis_fixture()
        copy = self.attach_youtube(path)
        before = path.read_bytes()
        async with client() as c:
            row, = (await self.call(c,'list_projects'))['projects']
            self.assertTrue(row['processing_supported'])
            target = dict(library_project_id=row['library_project_id'])
            self.host.choice='deny'
            await self.call(c,'check_local_playback_video',True,**target)
            self.host.choice='session'
            check = await self.call(c,'check_local_playback_video',**target)
            self.assertEqual(check['local_video_name'],'Original clip.mp4')
            self.assertEqual(check['local_video_size'],copy.stat().st_size)
            self.assertTrue(check['processing_supported'] and check['local_video_available'])
            self.assertNotIn('private',str(check))
            details = await self.call(c,'get_project_details',**target)
            self.assertEqual(check,{k:details[k] for k in check})
            self.assertTrue(details['has_audio'] and details['local_media'])
            self.assertFalse(any(e['event'] in ('approve','analysis','saved','activity') for e in self.host.history))
            self.assertEqual(path.read_bytes(),before)
            data = json.loads(before)
            data['youtubePlaybackVideo']['duration']=20
            path.write_text(json.dumps(data))
            mismatch = await self.call(c,'check_local_playback_video',**target)
            self.assertFalse(mismatch['processing_supported'])
            self.assertEqual(mismatch['playback_status'],'timing_mismatch')
            await self.call(c,'get_active_project_context',True,**target)
            path.write_bytes(before)
            ctx = await self.call(c,'get_active_project_context',**target)
            self.assertEqual(ctx['source_type'],'youtube')
            copy.unlink()
            await self.call(c,'analyze_video',True,**target,**{k:ctx[k] for k in ('project_id','project_revision','language')})
            missing = await self.call(c,'check_local_playback_video',**target)
            self.assertTrue(missing['local_video_attached'])
            self.assertFalse(missing['local_video_available'] or missing['processing_supported'])
            self.assertEqual(path.read_bytes(),before)

    async def test_full_analysis_youtube_playback_without_editor(self):
        await self.check_analysis_order(True, youtube=True)

    async def check_analysis_order(self, library, youtube=False):
        path = self.analysis_fixture()
        if youtube:
            self.attach_youtube(path)
        before = path.read_bytes()
        async with client() as c, client() as other:
            target = {}
            if library:
                item, = (await self.call(c,'list_projects'))['projects']
                target = dict(library_project_id=item['library_project_id'])
                self.host.choice='once'
            run, params = await self.start_analysis(c,**target)
            self.assertEqual(run['progress'],0)
            self.assertEqual(run,await self.call(c,'analyze_video',**params))
            self.assertEqual(path.read_bytes(),before)
            job = run['job_id']
            if not library:
                await self.call(other,'get_active_project_context')
            await self.call(other,'get_processing_status',True,job_id=job)
            await self.call(other,'cancel_processing',True,job_id=job)
            row = dict(start_ms=0,end_ms=1000,text='[Tone]')
            await self.call(c,'save_generated_transcript',True,segments=[row],**params)
            params['analysis_id'] = job
            await self.call(c,'save_generated_summary',True,summary='Too soon',**params)
            await self.call(c,'save_generated_transcript',True,segments=[row],**params)
            rid = await self.first_clip(c,run)
            await self.call(c,'save_generated_transcript',True,segments=[],**params)
            await self.call(c,'save_generated_transcript',True,segments=[row],confirmed_no_speech=True,**params)
            self.assertEqual(path.read_bytes(),before)
            notice = []
            async def progress(number,total,message):
                notice.append((number,total,message))
            stages = [
                ('transcript',dict(segments=[row])),
                ('summary',dict(summary='# A Blue Screen\n\nA tone sounds against a blue background.')),
                ('descriptions',dict(segments=[dict(start_ms=1250,end_ms=3500,text='A blue screen.')]))]
            for index,(kind,body) in enumerate(stages):
                state = await self.call(c,'get_processing_status',job_id=job)
                self.assertEqual(state['analysis']['stage'],kind)
                if index:
                    self.assertEqual(state['analysis']['next_tool'],'get_analysis_context')
                    await self.call(c,'save_generated_'+kind,True,**params,**body)
                    await self.call(other,'get_analysis_context',True,job_id=job)
                    await self.call(c,'get_analysis_context',True,job_id=job,offset=1)
                    handoff = await self.call(c,'get_analysis_context',job_id=job,limit=1)
                    self.assertEqual(handoff['transcript']['segments'][0]['text'],'[Tone]')
                    self.assertEqual(handoff['transcript']['project_revision'],params['project_revision'])
                    if index == 1:
                        self.assertIsNone(handoff['summary'])
                        self.assertIsNone(handoff['dialogue_gaps'])
                    if index == 2:
                        self.assertEqual(handoff['summary']['summary'],stages[1][1]['summary'])
                        self.assertEqual(handoff['summary']['chapters'],[])
                        self.assertTrue(handoff['dialogue_gaps']['segments'])
                    state = await self.call(c,'get_processing_status',job_id=job)
                stage = 'audio_descriptions' if kind == 'descriptions' else kind
                prefs = await self.call(c,'get_processing_preferences',stage=stage)
                self.assertTrue(prefs['stage_prompt']['system_instruction'])
                self.assertTrue(prefs['stage_prompt']['user_prompt'])
                self.assertEqual(set(prefs['stage_prompt']), {'system_instruction','user_prompt'})
                tool = state['analysis']['next_tool']
                self.assertEqual(tool,'save_generated_'+kind)
                if kind == 'descriptions':
                    await self.call(c,tool,True,segments=[row],**params)
                    self.assertEqual((await self.call(c,'get_processing_status',job_id=job))['analysis'],state['analysis'])
                result = await c.call_tool(tool,params|body,progress_callback=progress)
                self.assertFalse(result.isError,result.content[0])
                saved = result.structuredContent
                self.assertEqual(saved['analysis']['completed'], [s[0] for s in stages[:index+1]])
                self.assertEqual(saved['analysis']['project_revision'],saved['project_revision'])
                self.assertEqual(notice[-1],(index+1,3,saved['analysis']['message']))
                await self.call(c,tool,True,**params,**body)
                params['project_revision'] = saved['project_revision']
                await self.call(c,'get_video_resource',True,resource_id=rid)
            finished = await self.call(c,'get_processing_status',job_id=job)
            self.assertEqual((finished['progress'],finished['state'],finished['analysis']['next_tool']),(100,'completed',None))
            self.assertEqual([n[0] for n in notice],[1,2,3])
            data = json.loads(path.read_bytes())
            records = [r for r in data['languageResults'] if r.get('assistantGenerated')]
            self.assertEqual([r['kind'] for r in records],['transcript','summary','descriptions'])
            self.assertEqual(records[2]['sourceResultIDs'],{r['kind']:r['id'] for r in records[:2]})
            self.assertEqual(len([e for e in self.host.history if e['event']=='saved']),3)
            self.assertNotIn(job,path.read_text())
            if youtube:
                self.assertEqual(data['youtubePlaybackVideo'],json.loads(before)['youtubePlaybackVideo'])
                self.assertEqual(data['sourceType'],'youtube')
                self.host.choice='deny'
                params.pop('analysis_id')
                await self.call(c,'generate_narration',True,**params)
                self.assertEqual(json.loads(path.read_bytes()),data)

    async def test_analysis_reads_all_saved_pages_chapters_and_no_gap(self):
        # Two contiguous rows leave no valid place for a description. Require
        # both pages for each handoff, even when the gap list is empty.
        path = self.analysis_fixture()
        async with client() as c:
            run, params = await self.start_analysis(c)
            job = params['analysis_id'] = run['job_id']
            await self.first_clip(c,run)
            rows = [dict(start_ms=0,end_ms=2000,text='First line',speaker='One'),
                    dict(start_ms=2000,end_ms=4000,text='Second line',speaker='Two')]
            chapter = dict(start_ms=0,end_ms=4000,title='Dialogue',summary='Two speakers.')
            result = await self.call(c,'save_generated_transcript',segments=rows,**params)
            for stage,values in [('summary',dict(summary='A conversation.',chapters=[chapter])),
                                 ('descriptions',dict(segments=[],confirmed_no_gap=True))]:
                params['project_revision'] = result['project_revision']
                tool = 'save_generated_'+stage
                before = path.read_bytes()
                page = await self.call(c,'get_analysis_context',job_id=job,limit=1)
                self.assertEqual(page['analysis']['context_offset'],1)
                self.assertEqual(page['transcript']['segments'][0]['speaker'],'One')
                if stage == 'descriptions':
                    self.assertEqual(page['summary']['chapters'],[chapter])
                    self.assertNotIn('00:00',page['summary']['summary'])
                    self.assertIn('A conversation.',page['summary']['summary'])
                    self.assertEqual(page['dialogue_gaps']['total'],0)
                await self.call(c,tool,True,**values,**params)
                await self.call(c,'get_analysis_context',True,job_id=job,offset=2)
                self.assertEqual(path.read_bytes(),before)
                page = await self.call(c,'get_analysis_context',job_id=job,offset=1,limit=1)
                self.assertEqual(page['analysis']['next_tool'],tool)
                self.assertEqual(page['transcript']['segments'][0]['text'],'Second line')
                result = await self.call(c,tool,**values,**params)
            self.assertEqual(result['analysis']['state'],'completed')
            self.assertEqual(result['count'],0)
            data = json.loads(path.read_bytes())
            self.assertEqual(data['cues'],[])
            records = [r for r in data['languageResults'] if r.get('assistantGenerated')]
            self.assertEqual(records[1]['sourceResultIDs'],{'transcript':records[0]['id']})
            self.assertEqual(records[2]['sourceResultIDs'],{r['kind']:r['id'] for r in records[:2]})

    async def test_analysis_denied_save_then_another_editor_changed_input(self):
        path = self.analysis_fixture()
        second = fixture(self.folder.parent/'other')
        other = second/'project.json'
        original = other.read_bytes()
        self.host.editors = {'A': self.folder, 'B': second}
        self.host.send(command='editor', open='yes', multiple=True)
        async with client() as c, client() as editor:
            choices = (await self.call(c,'list_projects',open_only=True))['projects']
            run, params = await self.start_analysis(c, open_project_id=choices[0]['open_project_id'])
            job = params['analysis_id'] = run['job_id']
            await self.first_clip(c,run)
            row = dict(start_ms=0,end_ms=1000,text='Original')
            self.host.choice = 'once'
            saved = await self.call(c,'save_generated_transcript',segments=[row],**params)
            params['project_revision'] = saved['project_revision']
            context = await self.call(c,'get_analysis_context',job_id=job)
            self.assertEqual(context['transcript']['segments'][0]['text'],'Original')
            before = path.read_bytes()
            self.host.choice = 'deny'
            await self.call(c,'save_generated_summary',True,summary='Denied',**params)
            self.assertEqual(path.read_bytes(),before)
            self.assertEqual((await self.call(c,'get_processing_status',job_id=job))['analysis']['completed'],['transcript'])
            self.host.choice = 'once'
            target = (await self.call(editor,'list_projects',open_only=True))['projects'][0]['open_project_id']
            selected = await self.call(editor,'get_active_project_context',open_project_id=target)
            await self.call(editor,'save_generated_transcript',open_project_id=target,
                            segments=[row | dict(text='Revised')],
                            **{k:selected[k] for k in ('project_id','project_revision','language')})
            revised = path.read_bytes()
            self.assertNotEqual(revised,before)
            self.assertEqual(json.loads(revised)['transcript'][0]['text'],'Revised')
            self.assertEqual(await self.call(c,'get_analysis_context',True,job_id=job),contract.CONFLICT)
            await self.call(c,'save_generated_summary',True,summary='Based on obsolete text',**params)
            self.assertEqual((await self.call(c,'get_processing_status',job_id=job))['state'],'failed')
            self.assertEqual(path.read_bytes(),revised)
            self.assertEqual(other.read_bytes(),original)

    async def test_analysis_silence_and_explicit_no_gap(self):
        path = self.analysis_fixture(sound=False)
        async with client() as c:
            run, params = await self.start_analysis(c)
            await self.first_clip(c,run)
            params['analysis_id'] = run['job_id']
            result = await self.call(c,'save_generated_transcript',segments=[],confirmed_no_speech=True,**params)
            self.assertEqual(result['count'],0)
            params['project_revision'] = result['project_revision']
            self.assertEqual((await self.call(c,'get_analysis_context',job_id=run['job_id']))['transcript']['total'],0)
            result = await self.call(c,'save_generated_summary',summary='Silent blue screen.',**params)
            await self.call(c,'get_analysis_context',job_id=run['job_id'])
            params['project_revision'] = result['project_revision']
            result = await self.call(c,'save_generated_descriptions',segments=[
                dict(start_ms=100,end_ms=3200,text='The screen is blue.')],**params)
            self.assertEqual(result['analysis']['state'],'completed')
            self.assertEqual(json.loads(path.read_bytes())['transcript'],[])
            params['project_revision'] = result['project_revision']
            del params['analysis_id']
            await self.call(c,'save_generated_transcript',True,segments=[],confirmed_no_speech=True,**params)
            await self.call(c,'save_generated_descriptions',True,segments=[],confirmed_no_gap=True,**params)

    async def test_copy_translate_exact_versions_partial_rows_chapters_and_atomicity(self):
        path = self.folder/'project.json'
        async with client() as c:
            ctx=await self.call(c,'get_active_project_context',permissions=['transcript','results','write'])
            ref={k:ctx[k] for k in ('project_id','project_revision','language')}
            async def save(tool,**options):
                reply=await self.call(c,tool,**ref,**options)
                ref['project_revision']=reply['project_revision']
                return reply['results']
            word=dict(start_ms=10,end_ms=400,text='Hello')
            speech=await save('save_generated_transcript',segments=[
                dict(start_ms=0,end_ms=500,text='Hello',speaker='Sam',words=[word]),
                dict(start_ms=500,end_ms=1000,text='Everyone',speaker='Sam')])
            first=speech[0]
            rows=(await self.call(c,'get_transcript'))['segments']
            newer,=await save('update_transcript_segments',segments=[dict(id=rows[0]['id'],start_ms=0,end_ms=500,text='Greetings')])
            self.assertNotEqual(first['result_id'],newer['result_id'])
            chapter=dict(start_ms=0,end_ms=4000,title='Welcome',summary='A greeting.')
            summary,=await save('save_generated_summary',summary='A person greets us.',chapters=[chapter])
            description,=await save('save_generated_descriptions',segments=[dict(start_ms=1200,end_ms=3500,text='A blue square.')])
            cue=(await self.call(c,'get_audio_descriptions'))['segments'][0]
            choices=[dict(kind=r['kind'],result_id=r['result_id']) for r in (first,summary,description)]
            choices[0]['segment_ids']=[rows[0]['id']]
            translations=[choices[0]|dict(translations=[dict(id=rows[0]['id'],text='नमस्ते')]),
                          choices[1]|dict(summary='एक व्यक्ति हमारा अभिवादन करता है।',
                                         chapters=[dict(title='स्वागत',summary='अभिवादन।')]),
                          choices[2]|dict(translations=[dict(id=cue['id'],text='एक नीला वर्ग।')])]
            before=path.read_bytes()
            self.host.choice='deny'
            await self.call(c,'translate_results',True,target_language='hi',selections=translations,**ref)
            self.host.choice='once'
            for code,bad in [('auto',translations),('xyz',translations),('hi',translations[:2]+[choices[2]]),
                             ('hi',[translations[0],translations[0]]),('hi',[translations[1]|dict(chapters=[])]),
                             ('hi',[translations[0]|dict(segment_ids=[rows[1]['id']])]),
                             ('hi',[translations[0]|dict(translations=[dict(id=rows[0]['id'],text='Hindi',start_ms=10)])])]:
                await self.call(c,'translate_results',True,target_language=code,selections=bad,**ref)
                self.assertEqual(path.read_bytes(),before)
            for selection in [choices[0]|dict(segment_ids=['0'*32]),choices[1]|dict(segment_ids=[rows[0]['id']])]:
                await self.call(c,'copy_results',True,target_language='mr',selections=[selection],**ref)
            self.assertEqual(path.read_bytes(),before)
            stale=ref.copy()
            copied=await save('copy_results',target_language='en',selections=choices)
            self.assertEqual([r['count'] for r in copied],[1,1,1])
            await self.call(c,'translate_results',True,target_language='hi',selections=translations,**stale)
            translated=await save('translate_results',target_language='hi',selections=translations)
            self.assertEqual([r['language'] for r in translated],['hi']*3)
            self.assertEqual((await self.call(c,'get_transcript'))['segments'][0]['text'],'Greetings')
            data=json.loads(path.read_bytes())
            self.assertEqual(data['selectedLanguage'],'auto')
            self.assertEqual(len([r for r in data['languageResults'] if r['language']=='hi']),3)
            for v in translated:
                content=await self.call(c,'get_saved_result',kind=v['kind'],result_id=v['result_id'],
                                        project_id=ref['project_id'],project_revision=ref['project_revision'])
                if v['kind']=='summary':
                    self.assertEqual(content['summary'],translations[1]['summary'])
                    self.assertEqual(content['chapters'],[chapter | translations[1]['chapters'][0]])
                else:
                    item,=content['segments']
                    self.assertEqual(item['text'],'नमस्ते' if v['kind']=='transcript' else 'एक नीला वर्ग।')
                    self.assertNotIn('words',item)
                self.assertTrue(v['assistant_generated'])
            for record in data['languageResults']:
                if record['language']=='hi':
                    self.assertEqual(record['aiProcessing']['text']['provider'],'connected-assistant')
            self.assertEqual(translated[0]['sources']['transcript'],first['result_id'])
            confirm=[e for e in self.host.history if e.get('tool')=='translate_results' and e.get('confirm_save')]
            self.assertIn('Auto → Hindi',confirm[-1]['operation'])
            self.assertNotIn('नमस्ते',str(confirm))
            for code,text in [('en','Hello'),('hi','नमस्ते'),('auto','Greetings')]:
                ref['language']=code
                await save('select_project_language')
                view=await self.call(c,'get_transcript')
                self.assertEqual(view['language'],code)
                row=view['segments'][0]
                self.assertEqual([row[k] for k in ('text','start_ms','end_ms','speaker')],[text,0,500,'Sam'])
                if code=='en':
                    self.assertEqual(row['words'],[word])
                else:
                    self.assertNotIn('words',row)
                saved=await self.call(c,'get_existing_summary')
                self.assertEqual(len(saved['chapters']),1)
                self.assertEqual(saved['chapters'][0]['title'],'स्वागत' if code=='hi' else 'Welcome')

    async def test_saved_results_session_scope_and_separate_read_permissions(self):
        async with client() as first, client() as other:
            await self.call(first,'get_active_project_context')
            listing=await self.call(first,'list_saved_results')
            item,=listing['results']
            self.assertNotIn('Original manual summary',str(listing))
            key=dict(kind='summary',result_id=item['result_id'])
            second=await self.call(other,'get_active_project_context',permissions=['results'])
            await self.call(other,'get_saved_result',True,**key,project_id=second['project_id'],project_revision=second['project_revision'])
            self.host.choice='deny'
            await self.call(first,'get_saved_result',True,**key,project_id=listing['project_id'],project_revision=listing['project_revision'])
            self.assertEqual([e['permissions'] for e in self.host.history if e.get('tool')=='get_saved_result' and e['event']=='approve'],[['results']])

    async def test_language_choices_in_chat_and_mcp_form(self):
        before = (self.folder/'project.json').read_bytes()
        async with client() as c:
            await self.call(c,'get_active_project_context')
            options = await self.call(c,'list_target_languages',ask_user=True)
            self.assertEqual(options['action'],'ask_in_chat')
            self.assertNotIn('auto',[e['code'] for e in options['choices']])
            self.assertIn({'code':'hi','name':'Hindi'},options['choices'])
            self.assertEqual(len(options['choices']),110)
            names = [item['name'] for item in options['choices']]
            self.assertIn('Which language would you like to translate into?',options['message'])
            self.assertIn('1. '+names[0]+'\n',options['message'])
            self.assertIn('10. '+names[9]+'\n',options['message'])
            self.assertNotIn('11. ',options['message'])
            self.assertEqual(options['next_offset'],10)
            more = await self.call(c,'list_target_languages',ask_user=True,offset=options['next_offset'])
            self.assertIn('11. '+names[10]+'\n',more['message'])
            self.assertEqual(more['next_offset'],20)
            end = await self.call(c,'list_target_languages',ask_user=True,offset=100)
            self.assertIn('110. '+names[-1]+'\n',end['message'])
            self.assertIsNone(end['next_offset'])
            await self.call(c,'list_target_languages',True,ask_user=True,offset=110)
            no_form = await self.call(c,'list_target_languages',presentation='form',ask_user=True,search='mara')
            self.assertEqual(no_form['action'],'ask_in_chat')
            self.assertIn('1. Marathi\n',no_form['message'])
            filtered = await self.call(c,'list_target_languages',search='mara')
            self.assertEqual(filtered['choices'],[{'code':'mr','name':'Marathi'}])
            copied = await self.call(c,'list_target_languages',mode='copy',source_language='hi')
            self.assertNotIn('hi',[e['code'] for e in copied['choices']])
            self.assertIn({'code':'auto','name':'Auto'},copied['choices'])
            await self.call(c,'list_target_languages',True,source_language='bad')
        requests = []
        async def ask(ctx,params):
            requests.append(params)
            if len(requests)==1:
                return mcp.types.ElicitResult(action='accept',content={'language':'Hindi (hi)'})
            return mcp.types.ElicitResult(action='cancel')
        async with client(elicitation=ask) as c:
            await self.call(c,'get_active_project_context')
            chat = await self.call(c,'list_target_languages',ask_user=True)
            self.assertEqual(chat['action'],'ask_in_chat')
            self.assertFalse(requests)
            answer = await self.call(c,'list_target_languages',ask_user=True,presentation='form')
            self.assertEqual(answer['action'],'selected')
            self.assertEqual(answer['selected'],{'code':'hi','name':'Hindi'})
            offered = requests[0].requestedSchema['properties']['language']
            self.assertNotIn('default',offered)
            self.assertIn('Hindi (hi)',offered['enum'])
            self.assertNotIn('Private label',str(requests[0]))
            cancelled=await self.call(c,'list_target_languages',ask_user=True,presentation='form')
            self.assertEqual(cancelled['action'],'cancelled')
            self.assertFalse(cancelled.get('selected'))
        self.assertEqual((self.folder/'project.json').read_bytes(),before)

    async def test_saved_versions_selection_segment_history_and_draft(self):
        await self.check_segment_history(closed=False)

    async def test_closed_local_saved_versions_and_segment_history(self):
        await self.check_segment_history(closed=True)

    async def check_segment_history(self, closed):
        path = self.folder/'project.json'
        if closed:
            self.host.project = None
            self.host.send(command='editor',open='no')
        async with client() as c:
            target = {}
            if closed:
                row = (await self.call(c,'list_projects'))['projects'][0]
                target['library_project_id'] = row['library_project_id']
            context = await self.call(c,'get_active_project_context',permissions=['transcript','results','write'],**target)
            ref = {k:context[k] for k in ('project_id','project_revision','language')} | target
            async def change(tool,**kwargs):
                saved=await self.call(c,tool,**ref,**kwargs)
                ref['project_revision']=saved['project_revision']
                return saved['results'][0]
            for kind,base in [('transcript',0),('descriptions',2000)]:
                rows = [dict(start_ms=base,end_ms=base+850,text='First'),
                        dict(start_ms=base+900,end_ms=base+1800,text='Second')]
                a=await change('save_generated_'+kind,segments=rows)
                self.assertFalse(a['can_undo'])
                doc={key:ref[key] for key in ('project_id','project_revision')}
                current=await self.call(c,'get_saved_result',kind=kind,result_id=a['result_id'],**doc,**target)
                edit=current['segments'][0]|{'text':'Revised'}
                b=await change('update_'+('transcript' if kind=='transcript' else 'description')+'_segments',
                               base_result_id=a['result_id'],segments=[edit])
                self.assertTrue(b['can_undo'])
                self.assertEqual(b['sources'][kind],a['result_id'])
                self.assertEqual((b['version'],a['version']),(2,1))
                await self.call(c,'update_'+('transcript' if kind=='transcript' else 'description')+'_segments',
                                True,base_result_id=a['result_id'],segments=[edit],**ref)
                before=path.read_bytes()
                listing=await self.call(c,'list_saved_results',kind=kind,limit=1,**target)
                self.assertEqual(listing['next_offset'],1)
                self.assertEqual(listing['results'][0],b)
                self.assertNotIn('Revised',str(listing))
                for row,expected in [(a,'First'),(b,'Revised')]:
                    saved=await self.call(c,'get_saved_result',kind=kind,result_id=row['result_id'],
                                           project_id=ref['project_id'],project_revision=ref['project_revision'],**target)
                    self.assertEqual([s['text'] for s in saved['segments']],[expected,'Second'])
                self.assertEqual(path.read_bytes(),before)
                await self.call(c,'undo_segment_edit',True,kind=kind,result_id=a['result_id'],**ref)
                undo=await change('undo_segment_edit',kind=kind,result_id=b['result_id'])
                key='transcript' if kind=='transcript' else 'cues'
                self.assertEqual(json.loads(path.read_bytes())[key][0]['text'],'First')
                self.assertTrue(undo['can_redo'])
                redo=await change('redo_segment_edit',kind=kind,result_id=undo['result_id'])
                self.assertEqual(json.loads(path.read_bytes())[key][0]['text'],'Revised')
                self.assertTrue(redo['can_undo'])
                await change('select_saved_result',kind=kind,result_id=a['result_id'])
                self.assertEqual(json.loads(path.read_bytes())[key][0]['text'],'First')
                self.assertEqual((await self.call(c,'list_saved_results',kind=kind,**target))['total'],4)
            data=json.loads(path.read_bytes())
            draft=next(r.copy() for r in data['languageResults'] if r['kind']=='summary')
            draft.update(state='draft',id='private-draft',version=2)
            data['languageResults'].append(draft)
            path.write_text(json.dumps(data))
            listed=await self.call(c,'list_saved_results',kind='summary',**target)
            self.assertNotIn('private-draft',str(listed))
            ref['project_revision']=listed['project_revision']
            token=listed['results'][0]['result_id']
            await self.call(c,'select_saved_result',True,kind='summary',result_id=token,**ref)
            kept=await change('select_saved_result',kind='summary',result_id=token,keep_draft=True)
            self.assertTrue(kept['active'])
            self.assertEqual(kept['state'],'saved')
            self.assertEqual((await self.call(c,'list_saved_results',kind='summary',**target))['total'],2)

    async def test_analysis_cancel_and_conflict_keep_completed_work(self):
        path = self.analysis_fixture()
        async with client() as c:
            run, params = await self.start_analysis(c)
            await self.first_clip(c,run)
            result = await self.call(c,'save_generated_transcript',analysis_id=run['job_id'],
                                     segments=[dict(start_ms=0,end_ms=1000,text='[Tone]')],**params)
            saved = path.read_bytes()
            stopped = await self.call(c,'cancel_processing',job_id=run['job_id'])
            self.assertEqual(stopped['state'],'cancelled')
            self.assertEqual(stopped['analysis']['completed'],['transcript'])
            params['project_revision'] = result['project_revision']
            await self.call(c,'save_generated_summary',True,analysis_id=run['job_id'],summary='Late',**params)
            self.assertEqual(path.read_bytes(),saved)
            new = await self.call(c,'analyze_video',**params)
            self.assertNotEqual(new['job_id'],run['job_id'])
            path.write_bytes(saved+b' ')
            self.assertEqual(await self.call(c,'get_processing_status',True,job_id=new['job_id']),contract.CONFLICT)
            self.assertEqual((await self.call(c,'get_processing_status',job_id=new['job_id']))['state'],'failed')
            self.assertEqual(path.read_bytes(),saved+b' ')

    async def test_compress_local_and_youtube_attachments_only_above_limit(self):
        binary = Path(EXE).parent/'media' if EXE else None
        def media_tool(name):
            return str(binary/(name + ('.exe' if os.name == 'nt' else ''))) if binary else name
        ffmpeg, ffprobe = media_tool('ffmpeg'), media_tool('ffprobe')
        if not shutil.which(ffmpeg) or not shutil.which(ffprobe):
            self.skipTest('Missing FFmpeg')
        video = self.folder/'source/clip.mp4'
        subprocess.run([ffmpeg, '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=320x240:duration=2',
                        '-f', 'lavfi', '-i', 'anullsrc', '-shortest', '-c:v', 'libx264', '-c:a', 'aac', str(video)],
                       check=True)
        youtube = fixture(self.folder.parent/'youtube')
        self.host.library['youtube'] = youtube
        self.host.details[youtube] = {'id': 'demo', 'name': 'YouTube Example', 'source_type': 'youtube'}
        yt_manifest = youtube/'project.json'
        saved = json.loads(yt_manifest.read_text())
        saved.update(sourceType='youtube', source='https://www.youtube.com/watch?v=abc123def45',
                     youtubeURL='https://www.youtube.com/watch?v=abc123def45')
        yt_manifest.write_text(json.dumps(saved))
        self.host.send(command='editor', open='no')

        def pad(path, size):
            # A legal MP4 free atom makes a real oversized file with brief content.
            with path.open('ab') as out:
                length = size - out.tell()
                out.write(length.to_bytes(4, 'big') + b'free')
                out.truncate(size)

        tool = 'compress_video_for_attachment'
        async with client() as c, client() as other:
            projects = (await self.call(c, 'list_projects'))['projects']
            local, yt = (item['library_project_id'] for item in projects)
            self.assertEqual((await self.call(c,'get_processing_capabilities'))['attachment_limits_mb'], [24, 500])
            self.assertIsNone((await self.call(c, 'get_project_details', library_project_id=yt))['local_video_size'])
            await self.call(c, tool, True, library_project_id=yt, target_mb=500)
            await self.call(c, tool, True, library_project_id=local, target_mb=25)
            await self.call(c, tool, True, library_project_id=local, path=str(video))
            small = await self.call(c, tool, library_project_id=local, target_mb=24)
            self.assertIn('already fits', small['message'])
            self.assertNotIn('attachment', small)
            self.assertFalse(any(e.get('tool') == tool and e.get('request') for e in self.host.history))

            pad(video, 24_000_001)
            copy = youtube/'playback'/(32*'a' + '.mp4')
            copy.parent.mkdir()
            shutil.copyfile(video, copy)
            pad(copy, 500_000_001)
            saved['youtubePlaybackVideo'] = dict(path=copy.relative_to(youtube).as_posix(), duration=2.0)
            yt_manifest.write_text(json.dumps(saved))
            original = self.folder/'project.json'
            manifests = [p.read_bytes() for p in (original, yt_manifest)]
            for choice, size, limit in ((local, 24_000_001, 24), (yt, 500_000_001, 500)):
                details = await self.call(c, 'get_project_details', library_project_id=choice)
                self.assertEqual(details['local_video_size'], size)
                self.host.choice = 'deny'
                await self.call(c, tool, True, library_project_id=choice, target_mb=limit)
                self.host.choice = 'once'
                job = await self.call(c, tool, library_project_id=choice, target_mb=limit)
                await self.call(other, 'cancel_processing', True, job_id=job['job_id'])
                for _ in range(200):
                    if job['state'] not in ('queued', 'running'):
                        break
                    await asyncio.sleep(.05)
                    job = await self.call(c, 'get_processing_status', job_id=job['job_id'])
                self.assertEqual(job['state'], 'completed', job)
                self.assertEqual(job['resources'], [])
                media = job['attachment']
                attachment = Path((await asyncio.to_thread(self.host.wait, 'attachment'))['path'])
                self.assertEqual(media['size'], attachment.stat().st_size)
                self.assertLessEqual(media['size'], limit * 1_000_000)
                self.assertEqual(media['original_size'], size)
                self.assertEqual(media['filename'], attachment.name)
                self.assertNotIn(str(attachment.parent), json.dumps(job))
                self.assertAlmostEqual(media['duration_ms'], 2000, delta=100)
                codecs = subprocess.check_output([ffprobe, '-v', 'error', '-show_entries',
                                                  'stream=codec_name', '-of', 'csv=p=0', str(attachment)], text=True).splitlines()
                self.assertEqual(codecs, ['h264', 'aac'])
                await self.call(c, 'cancel_processing', job_id=job['job_id'])
                self.assertFalse(attachment.exists())
            self.assertEqual([p.read_bytes() for p in (original, yt_manifest)], manifests)
            self.assertEqual((video.stat().st_size, copy.stat().st_size), (24_000_001, 500_000_001))
            self.assertEqual(sum(e.get('permissions') == ['attachment'] for e in self.host.history), 4)

    async def test_media(self):
        video = self.folder/'source/clip.mp4'
        ffmpeg = str(Path(EXE).parent/'media'/('ffmpeg.exe' if os.name=='nt' else 'ffmpeg')) if EXE else 'ffmpeg'
        if not shutil.which(ffmpeg):
            self.skipTest('Missing FFmpeg')
        subprocess.run([ffmpeg,'-v','error','-f','lavfi','-i','color=red:s=320x240:d=2[r];color=blue:s=320x240:d=2[b];[r][b]concat',
                        '-f','lavfi','-i','sine=d=4','-c:v','libx264','-c:a','aac',str(video)],check=True)
        before = hashlib.sha256(video.read_bytes()).digest()
        async with client() as c, client() as other:
            for s in (c,other):
                await self.call(s,'get_active_project_context',permissions=['audio','video','frames'])
            async def process(name, **kwargs):
                job = await self.call(c,name,**kwargs)
                for _ in range(160):
                    if job['state'] not in ('running','queued'):
                        break
                    await asyncio.sleep(.05)
                    job = await self.call(c,'get_processing_status',job_id=job['job_id'])
                self.assertEqual(job['state'],'completed',job)
                return job
            for name, args, expected in [
                ('get_frame_at_timestamp',dict(timestamp_ms=200),'image/jpeg'),
                ('extract_video_frames',dict(sampling='interval',interval_ms=1500),'image/jpeg'),
                ('extract_audio_segment',dict(start_ms=500,end_ms=3200),'audio/wav'),
                ('get_video_segment',dict(start_ms=1000,end_ms=3000),'video/mp4'),
                ('prepare_video_for_analysis',dict(strategy='segmented',segment_ms=2000,overlap_ms=250),'video/mp4'),
                ('prepare_video_for_analysis',dict(strategy='original'),'video/mp4')]:
                job = await process(name,**args)
                item = job['resources'][0]
                rid = item['resource_id']
                result = await c.call_tool('get_video_resource',{'resource_id':rid})
                self.assertFalse(result.isError,result.content[0])
                self.assertEqual(result.structuredContent['mime_type'],expected)
                self.assertEqual(item['start_ms'],args.get('start_ms',args.get('timestamp_ms',0)))
                self.assertTrue((await c.read_resource(item['uri'])).contents[0].blob)
                await self.call(other,'get_video_resource',True,resource_id=rid)
                await self.call(other,'cancel_processing',True,job_id=job['job_id'])
                await self.call(c,'cancel_processing',job_id=job['job_id'])
                await self.call(c,'get_video_resource',True,resource_id=rid)
            scene = await process('get_scene_boundaries')
            self.assertTrue(scene['boundaries_ms'])
            self.host.send(command='prepare',project='demo',folder=str(self.folder))
            attachment=Path((await asyncio.to_thread(self.host.wait,'attachment'))['path'])
            self.assertTrue(attachment.exists())
            self.host.send(command='clear')
            await asyncio.sleep(.3)
            self.assertFalse(attachment.exists())
        self.assertEqual(before,hashlib.sha256(video.read_bytes()).digest())


@unittest.skipUnless(mcp, 'Requires the desktop build venv with MCP')
class Safety(unittest.TestCase):
    def test_cancel_marker_stops_a_running_media_worker(self):
        import vidistudio_engine as core
        with tempfile.TemporaryDirectory() as folder:
            marker = Path(folder) / 'cancel'
            started = Path(folder) / 'started'
            outcome = queue.Queue()
            command = [sys.executable, '-c',
                       'from pathlib import Path; import sys,time; Path(sys.argv[1]).touch(); time.sleep(30)',
                       str(started)]

            def run_worker():
                try:
                    core.run(command, timeout=10)
                    outcome.put(None)
                except Exception as exc:
                    outcome.put(type(exc))

            with mock.patch.dict(os.environ, {'VIDISTUDIO_CANCEL_FILE': str(marker)}):
                worker = threading.Thread(target=run_worker)
                worker.start()
                try:
                    deadline = time.monotonic() + 5
                    while not started.exists() and time.monotonic() < deadline:
                        time.sleep(.05)
                    self.assertTrue(started.exists())
                    marker.touch()
                    self.assertIs(outcome.get(timeout=5), core.ProcessingCancelled)
                finally:
                    marker.touch(exist_ok=True)
                    worker.join(timeout=6)
                self.assertFalse(worker.is_alive())

    def test_private_media_disk_limits_and_expiry(self):
        import assistant_media as media
        import assistant_project as projects
        import vidistudio_engine as core
        with tempfile.TemporaryDirectory() as d:
            folder=fixture(Path(d)/'demo')
            path=folder/'source/clip.mp4'
            path.write_bytes(b'fixture')
            project=projects.Project(core,folder,'demo','a'*32)
            job=media.Job(project,'extract_audio_segment',contract.Range(start_ms=0,end_ms=1000),
                          Path(d),lambda _:None)
            with mock.patch.object(media.shutil,'disk_usage',return_value=mock.Mock(free=1)), \
                 mock.patch.object(media.subprocess,'Popen',side_effect=AssertionError('No work when disk is full')) as spawn:
                job.run()
                self.assertEqual(job.snapshot()['state'],'failed')
                self.assertIn('disk space',job.snapshot()['message'])
                self.assertFalse(job.folder.exists())
                spawn.assert_not_called()
            job.result['state']='completed'
            # Use an exact clock origin so fractional ticks do not round the boundary down.
            job.last_used = 1000.0
            self.assertFalse(job.expired(job.last_used+299))
            self.assertTrue(job.expired(job.last_used+300))
            job.manual=True
            self.assertFalse(job.expired(job.last_used+1799))
            self.assertTrue(job.expired(job.last_used+1800))
            self.assertEqual(path.read_bytes(),b'fixture')

    def test_hardlinked_media_is_refused(self):
        import assistant_project as projects
        import vidistudio_engine as core
        with tempfile.TemporaryDirectory() as d:
            folder=fixture(Path(d)/'demo')
            target=Path(d)/'other.mp4'
            target.write_bytes(b'unrelated fixture')
            os.link(target,folder/'source/clip.mp4')
            project=projects.Project(core,folder,'demo','a'*32)
            with self.assertRaises(contract.Failure):
                project.source()
            self.assertFalse(project.context()['local_media'])

    def test_assistant_modules_allow_only_explicit_local_narration(self):
        import ast
        forbidden={'google','openai','elevenlabs','sarvamai','sarvam_tts','piper','requests','httpx','urllib','socketserver'}
        for path in ENGINE.glob('assistant_*.py'):
            code=ast.parse(path.read_text(encoding='utf8'))
            calls=set()
            for node in ast.walk(code):
                if isinstance(node,ast.Import):
                    self.assertFalse({item.name.split('.')[0] for item in node.names} & forbidden,path)
                if isinstance(node,ast.ImportFrom):
                    self.assertNotIn((node.module or '').split('.')[0],forbidden,path)
                if isinstance(node,ast.Attribute) and isinstance(node.value,ast.Name) and node.value.id=='core':
                    calls.add(node.attr)
            self.assertTrue(calls.issubset({'config_path','migrate_project_schema','project_lock'}), (path,calls))
        self.assertFalse(set(contract.TOOLS)&{'export','synthesize','create_project','delete_project','set_api_key'})

        self.assertIn('generate_narration', contract.WRITES & contract.RESULT_WRITES)
        self.assertNotIn('generate_narration', contract.APP_TOOLS | contract.MEDIA)
        self.assertEqual(contract.TOOLS['generate_narration'][2], 'results write')

    def test_youtube_playback_rounding_and_import_anyway(self):
        import vidistudio_engine as core
        from assistant_project import Project
        with tempfile.TemporaryDirectory() as td:
            folder = fixture(Path(td)/'sample')
            path = folder/'project.json'
            media = folder/'playback'/('a'*32+'.mp4')
            media.parent.mkdir()
            media.write_bytes(b'file presence check only')
            data = json.loads(path.read_bytes()) | dict(sourceType='youtube',source='')
            for duration, accepted, allowed in [(3.501,None,True),(4.499,None,True),
                (3.5,None,False),(4.5,None,False),(4.501,4,True),(3.2,4,True),(4.501,5,False)]:
                with self.subTest(duration=duration, accepted=accepted):
                    data['youtubePlaybackVideo'] = dict(path=media.relative_to(folder).as_posix(),
                        duration=duration, timingAcceptedFor=accepted, sourceName='Clip.mp4')
                    path.write_text(json.dumps(data))
                    before = path.read_bytes()
                    project = Project(core,folder,'demo','a'*32,saved_source='youtube')
                    self.assertEqual(project.playback_status()['processing_supported'],allowed)
                    if allowed:
                        selected = Project(core,folder,'demo','a'*32,processing_source='youtube')
                        self.assertEqual(selected.source(),media.resolve())
                        self.assertEqual(selected.duration,4000)
                    else:
                        with self.assertRaises(contract.Failure):
                            Project(core,folder,'demo','a'*32,processing_source='youtube')
                    self.assertEqual(path.read_bytes(),before)

    def test_attached_youtube_narration_preserves_usable_audio(self):
        import vidistudio_engine as core
        from assistant_broker import Broker, Session
        from assistant_project import Project
        with tempfile.TemporaryDirectory() as td:
            folder = fixture(Path(td)/'sample')
            path = folder/'project.json'
            media = folder/'playback'/('b'*32+'.mp4')
            media.parent.mkdir()
            media.write_bytes(b'file presence only')
            existing = folder/'audio-description'/'saved.mp3'
            existing.parent.mkdir()
            existing.write_bytes(b'presence marker')
            data = json.loads(path.read_bytes()) | dict(sourceType='youtube',source='',
                youtubePlaybackVideo=dict(path=media.relative_to(folder).as_posix(), duration=4),
                cues=[dict(id='demo',start=0,end=3,text='Saved',audioText='Saved',audio='audio-description/saved.mp3')])
            path.write_text(json.dumps(data))
            before = path.read_bytes()
            broker = Broker.__new__(Broker)
            broker.core,broker.storage,broker.multiple_projects = core, Path(td), False
            broker.activity = mock.Mock()
            broker.request = mock.Mock(return_value=((str(folder),'demo'),'once'))
            session = Session(mock.Mock())
            session.project = (str(folder),'demo')
            session.library_selected = 'a'*32
            session.library_choices[session.library_selected] = ('entry','sample','youtube')
            session.interactive = session.library_editing = True
            p = Project(core,folder,'demo',session.handle,processing_source='youtube')
            request = dict(**p.version(),library_project_id=session.library_selected,language=p.language)
            with mock.patch.object(core,'config',return_value={'ttsMode':'piper','piperVoice':'fixture'}), mock.patch.object(core,'piper_speech') as run:
                job,_ = broker.invoke(session,'generate_narration',request)
                session.jobs[job['job_id']].thread.join(4)
                result,_ = broker.invoke(session,'get_processing_status',dict(job_id=job['job_id']))
                self.assertEqual(result['state'],'completed',result)
                self.assertIn('Generated 0',result['message'])
                self.assertTrue(any(c.kwargs.get('confirm_save') for c in broker.request.call_args_list))
                run.assert_not_called()
                self.assertEqual(path.read_bytes(),before)
                self.assertEqual(existing.read_bytes(),b'presence marker')

    def test_narration_rejects_online_voice_before_generation(self):
        import vidistudio_engine as core
        p = {'duration':5,'transcript':[], 'cues':[dict(id='a',start=1,end=4,text='Example')]}
        with tempfile.TemporaryDirectory() as root, mock.patch.object(core,'config',return_value={'ttsMode':'openai'}), \
                mock.patch.object(core.openai_adapter,'preflight') as preflight:
            with self.assertRaisesRegex(ValueError,'on-device'):
                core.synthesize(Path(root), p, changed=True, assistant=mock.Mock())
            preflight.assert_not_called()
            self.assertFalse(list(Path(root).iterdir()))

    def test_credential_expiry(self):
        from assistant_broker import Session
        session = Session(mock.Mock())
        session.deadline = time.monotonic()-1
        with self.assertRaises(contract.Failure):
            session.check()

    def test_linked_lock_rejected(self):
        from assistant_project import checked_root
        with tempfile.TemporaryDirectory() as td:
            path = Path(td)
            p = fixture(path/'demo')
            (path/'private').write_bytes(b'stays private')
            os.link(path/'private',p/'.engine.lock')
            with self.assertRaises(contract.Failure):
                checked_root(p)
            self.assertEqual((path/'private').read_bytes(),b'stays private')

    def test_no_launch_on_missing_incompatible_closed_or_disabled(self):
        import assistant_presence as presence
        for detected,live,listen,expected in [(None,False,False,'not_installed'),(None,False,False,'incompatible'),
                (Path('app'),False,False,'closed'),(Path('app'),True,False,'disabled')]:
            with mock.patch.object(presence,'installed',return_value=(detected,'' if detected else expected)), \
                    mock.patch.object(presence,'running',return_value=live), \
                    mock.patch.object(presence,'listening',return_value=listen), \
                    mock.patch.object(presence.subprocess,'Popen') as launch:
                status = presence.PluginClient().status()
                self.assertEqual(status['state'],expected)
                self.assertFalse(status['available'])
                self.assertFalse(status['editor_open'])
                launch.assert_not_called()


@unittest.skipUnless(mcp, 'Requires the desktop build venv with MCP')
class LocalInstall(unittest.TestCase):
    def test_public_model_documentation(self):
        import model_catalog
        from assistant_broker import Broker
        from contextlib import contextmanager
        cards = {'models.md': '- [Unknown](https://example.invalid/prompt.md)\n- [Index](/api/docs/models/../private.md)'}
        def add(name, inputs, extra=''):
            cards['models.md'] += f'\n- [{name}](/api/docs/models/{name}.md)'
            cards['models/'+name+'.md'] = (f'Model ID: \x60{name}\x60\n## Model details\n- Input modalities: {inputs}\n'
                                           '- Output modalities: video, audio\n'+extra)
        add('media', 'audio, text', '## Supported tools\n- video_read\n')
        add('live', 'video, audio', '## Endpoints\n| Live | \x60v1/live/sessions\x60 | Supported |\n')
        add('sound', 'audio, text', '## Unsupported tools\n- video_read\n')
        add('visual', 'video')
        add('images', 'image, text', 'Audio and video support. video_read\n')
        add('mismatch', 'audio, video')
        cards['models/mismatch.md'] = cards['models/live.md']
        cards['models.md'] += '\n- [Missing](/api/docs/models/missing.md)'
        looked_up = []
        @contextmanager
        def mock_docs(origin):
            self.assertEqual(origin, 'https://developers.openai.com/api/docs/')
            def read(path):
                looked_up.append(path)
                return cards.get(path, '')
            yield read
        broker = Broker.__new__(Broker)
        broker.model_lookup = threading.Lock()
        broker.model_catalog = None
        session = mock.Mock()
        def check(**query):
            result, blob = broker.invoke(session, 'check_openai_media_models', query)
            self.assertIsNone(blob)
            return contract.MediaModelReport.model_validate(result)
        with mock.patch.object(model_catalog, 'public_cards', mock_docs):
            report = check()
            self.assertFalse(report.cached)
            self.assertEqual(report.verified_count, 5)
            self.assertEqual(report.unverified, ['mismatch', 'missing'])
            self.assertEqual([m.model_id for m in report.models], ['media','live'])
            self.assertTrue(report.models[0].video_read and not report.models[0].video_input)
            self.assertTrue(report.models[1].live_video and report.models[1].video_input)
            self.assertTrue(report.models[0].source.endswith('/models/media'))
            for key, expected in [('audio',['media','live','sound']), ('video',['media','live','visual']),
                                  ('direct_both',['live']), ('either',['media','live','sound','visual'])]:
                again = check(input_type=key)
                self.assertTrue(again.cached)
                self.assertEqual([m.model_id for m in again.models], expected)
            self.assertCountEqual(looked_up, [*cards,'models/missing.md'])
            cards.clear()
            with self.assertRaisesRegex(contract.Failure,'unknown'):
                check(refresh=True)
            broker.catalog_expires = 0
            with self.assertRaises(contract.Failure):
                check()

    def test_settings_tool_descriptions(self):
        from assistant_setup import TOOL_DESCRIPTIONS, TOOLS
        self.assertEqual(set(TOOLS), set(TOOL_DESCRIPTIONS))
        self.assertEqual(len(TOOLS), len(set(TOOL_DESCRIPTIONS.values())))
        for text in TOOL_DESCRIPTIONS.values():
            self.assertTrue(0 < len(text) <= 42 and text.endswith('.') and len(text.splitlines()) == 1)
        self.assertEqual(TOOL_DESCRIPTIONS['list_projects'], 'Share the All Projects list.')

    def setUp(self):
        import assistant_setup as setup
        self.module=setup
        temp=tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home=Path(temp.name)
        self.payload=self.home/'plugin.zip'
        import zipfile
        with zipfile.ZipFile(self.payload,'w') as archive:
            archive.writestr('plugin.json',json.dumps(dict(name=setup.NAME,version=setup.VERSION)))
            archive.writestr('mcp.json',json.dumps(dict(mcpServers=dict(vidistudio=dict(type='stdio',command='./'+setup.BINARY,args=[],cwd='$'+'{PLUGIN_ROOT}')))))
            binary=zipfile.ZipInfo(setup.BINARY)
            binary.external_attr=0o100755 << 16
            archive.writestr(binary,b'fixture')
            archive.writestr('server/NOTICE.txt',b'notice')
            for i in range(9):
                archive.writestr(f'skills/test{i}/SKILL.md','test')
        self.registry=self.home/setup.REGISTRY

    def status(self,install=False):
        return self.module.inspect(self.home,self.payload,install)

    def test_remove_owned_plugin(self):
        self.status(True)
        obj=json.loads(self.registry.read_bytes())
        other=dict(name='other')
        obj['plugins'].append(other)
        self.registry.write_text(json.dumps(obj))
        target=self.home/obj['plugins'][0]['source']['path']
        extra=target/'private.txt'
        extra.write_text('keep')
        with self.assertRaises(self.module.SetupError):
            self.module.remove_local(self.home,self.payload)
        extra.unlink()
        with mock.patch.object(self.module,'client_action',return_value=False):
            with self.assertRaises(self.module.SetupError):
                self.module.remove_local(self.home,self.payload,True)
        self.module.remove_local(self.home,self.payload)
        self.assertFalse(target.exists())
        self.assertEqual(json.loads(self.registry.read_bytes())['plugins'],[other])
        self.assertEqual(self.status()['action'],'Install Local Plugin')

    def test_offline_install_is_idempotent(self):
        self.assertEqual(self.status()['tools'],45)
        self.assertFalse(self.registry.exists())
        self.assertEqual(self.status()['action'],'Install Local Plugin')
        self.assertEqual(self.status(True)['action'],'')
        self.assertFalse(self.status()['cached'])
        original=self.registry.read_bytes()
        self.assertEqual(self.status(True)['plugin'],'Installed locally · '+self.module.VERSION)
        self.assertEqual(original,self.registry.read_bytes())
        paths=json.loads(original)
        target=self.home/paths['plugins'][0]['source']['path']
        cache=self.home/'.codex/plugins/cache'/self.module.MARKET/self.module.NAME/self.module.VERSION
        cache.mkdir(parents=True)
        shutil.copyfile(target/'plugin.json',cache/'plugin.json')
        self.assertFalse(self.status()['cached'], 'A manifest alone is not a working plugin.')
        shutil.copytree(target,cache,dirs_exist_ok=True)
        self.assertTrue(self.status()['cached'])
        cache = cache.rename(cache.with_name('local'))
        self.assertTrue(self.status()['cached'], 'ChatGPT also uses the local cache directory.')
        if os.name == 'nt':
            (cache/'server/NOTICE.txt').rename(cache/'server/NOTICE-Windows.txt')
            launch = cache/'mcp.json'
            common = launch.read_bytes().replace(b'vidistudio-mcp.exe"', b'vidistudio-mcp"')
            launch.write_bytes(common)
            self.assertTrue(self.status()['cached'])
            launch.write_bytes(common.replace(b'vidistudio-mcp"', b'vidistudio-fake"'))
            self.assertFalse(self.status()['cached'])
            launch.write_bytes(common)
        (cache/self.module.BINARY).write_bytes(b'broken')
        self.assertFalse(self.status()['cached'])
        (target/self.module.BINARY).write_bytes(b'damaged')
        self.assertEqual(self.status()['action'],'Update Local Plugin')
        self.assertEqual(self.status(True)['action'],'')
        self.assertEqual((target/self.module.BINARY).read_bytes(),b'damaged')

    def test_preserve_and_refuse_conflicts(self):
        self.registry.parent.mkdir(parents=True)
        other={'name':'other','source':{'source':'local','path':'./unrelated'}}
        self.registry.write_text(json.dumps(dict(name='my-plugins',plugins=[other],custom=7)))
        self.status(True)
        data=json.loads(self.registry.read_bytes())
        self.assertEqual(data['plugins'][0],other)
        self.assertEqual(data['custom'],7)
        self.assertEqual(data['name'],'my-plugins')
        for raw in ('broken',json.dumps(dict(name='example',plugins=[dict(other,name=self.module.NAME)]))):
            self.registry.write_text(raw)
            self.assertIn('failed',self.status(True)['plugin'].lower())
            self.assertEqual(self.registry.read_text(),raw)

    def test_invalid_payload_cannot_escape(self):
        import zipfile
        with zipfile.ZipFile(self.payload,'a') as archive:
            archive.writestr('../escape','blocked')
        self.assertIn('failed',self.status(True)['plugin'].lower())
        self.assertFalse(self.registry.exists())
