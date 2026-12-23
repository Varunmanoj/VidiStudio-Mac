"""Exercise the optional practice ZIP against the real local MCP server on a scratch copy."""
import argparse
import asyncio
import base64
from contextlib import nullcontext
import os
import json
from pathlib import Path
import sys
import tempfile
import time
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tests.test_connected_assistant import Host, Integration, client
from script.test_assistant_host import desktop_presence, unpack


async def inspect_media(c, call, project, output):
    async def retrieve(tool, mime, **params):
        job = await call(c, tool, **params)
        for _ in range(150):
            if job['state'] not in ('queued', 'running'):
                break
            await asyncio.sleep(.1)
            job = await call(c, 'get_processing_status', job_id=job['job_id'])
        assert job['state'] == 'completed', job
        item, = job['resources']
        result = await c.call_tool('get_video_resource', {'resource_id':item['resource_id']})
        assert not result.isError and result.structuredContent['mime_type'] == mime
        block = result.content[1]
        if mime.startswith('video/'):
            assert block.type == 'resource' and block.resource.mimeType == mime
            binary = block.resource.blob
        else:
            assert block.type == mime.split('/')[0] and block.mimeType == mime
            binary = block.data
        data = base64.b64decode(binary, validate=True)
        assert len(data) == item['size']
        assert data == base64.b64decode((await c.read_resource(item['uri'])).contents[0].blob)
        return data

    video = await retrieve('prepare_video_for_analysis','video/mp4',strategy='original')
    assert video == (project/json.loads((project/'project.json').read_bytes())['source']).read_bytes()
    frames = {}
    for t in (250, 1250, 2600, 3375):
        data = await retrieve('get_frame_at_timestamp','image/jpeg',timestamp_ms=t,width=640)
        assert data[:2] == bytes([255,216])
        frames[t] = data
    assert len(set(frames.values())) == len(frames)
    wav = await retrieve('extract_audio_segment','audio/wav',start_ms=0,end_ms=4000)
    assert wav[:4] == b'RIFF' and wav[8:12] == b'WAVE' and len(wav) > 10000
    if output:
        output.mkdir(exist_ok=False)
        for t, data in frames.items():
            (output/f'{t}.jpg').write_bytes(data)
        (output/'greeting.wav').write_bytes(wav)
    print('PASS: original MP4',len(video),'bytes, four distinct JPEG frames and',len(wav),
          'WAV bytes. Both MCP resource reads and tool results agree.')


async def check_saved_reads(host, client_session, call, red):
    """Use a disposable YouTube manifest with saved captions and no media or API connection."""
    assert not (await call(client_session, 'get_connection_status'))['editor_open']
    with tempfile.TemporaryDirectory(dir=red.parent) as tmp:
        youtube = Path(tmp)
        video_id = 'AbCdEf012_3'
        url = 'https://www.youtube.com/watch?v=' + video_id
        metadata = dict(videoID=video_id, title='Original title', channelTitle='Practice channel',
                        viewCount='1234', fetchedAt=time.time())
        snapshot = json.loads((red/'project.json').read_bytes())
        snapshot.update(id='youtube-practice', name='Renamed video', sourceType='youtube',
                        source='', youtubeURL=url, youtubeMetadata=metadata)
        saved = json.dumps(snapshot).encode()
        (youtube/'project.json').write_bytes(saved)
        host.library = {'local-sample': red, 'youtube-sample': youtube}
        host.details[youtube] = dict(id=snapshot['id'], name=snapshot['name'], source_type='youtube')
        projects = (await call(client_session, 'list_projects'))['projects']
        assert len(projects) == 2 and all(p['read_supported'] for p in projects)
        assert url not in str(projects) and metadata['title'] not in str(projects)
        for project in projects:
            key = dict(library_project_id=project['library_project_id'])
            details = await call(client_session, 'get_project_details', permissions=['transcript'], **key)
            assert details['read_only'] and details['name'] == project['name']
            if project['source_type'] == 'youtube':
                assert not project['processing_supported'] and not details['local_media']
                assert details['youtube_url'] == url and details['youtube_metadata'] == metadata
            else:
                assert project['source_type'] == 'local' and not details.get('youtube_url')
            rows = (await call(client_session, 'get_transcript', **key))['segments']
            assert [s['text'] for s in rows] == ['Hello']
        assert not (await call(client_session, 'get_connection_status'))['editor_open']
        assert list(youtube.iterdir()) == [youtube/'project.json'] and (youtube/'project.json').read_bytes() == saved
        host.library.pop('youtube-sample')
        host.details.pop(youtube)
    print('PASS: closed-editor local and YouTube reads, saved URL, original video title, channel, views, fetch time and captions.')


async def exercise(folder, program=None, output=None, connect=None, engine=None):
    blue, red = (folder/(color+' Practice') for color in ('Blue', 'Red'))
    document = 'project.json'
    host = Host(blue,engine=engine)
    host.details = {p: json.loads((p/document).read_bytes()) for p in (blue, red)}
    host.editors = {'first': blue, 'second': red}
    call = Integration().call
    before = (red/document).read_bytes()
    host.project = None
    host.start()
    try:
        async with connect() if connect else client(program=program, home=folder if program else None) as c:
            await check_saved_reads(host, c, call, red)
            assert (red/document).read_bytes() == before
            host.send(command='editor', open='yes', multiple=True)
            for _ in range(50):
                if (await call(c, 'get_connection_status'))['multiple_projects']:
                    break
                await asyncio.sleep(.1)
            assert 'ask the user' in await call(c, 'get_active_project_context', True)
            listing = (await call(c, 'list_projects', open_only=True))['projects']
            choices = {p['name']: p['open_project_id'] for p in listing}
            assert set(choices) == {blue.name, red.name}
            async def select(project):
                token = choices[project.name]
                context = await call(c, 'get_active_project_context', open_project_id=token,
                                     permissions=['transcript', 'results', 'write'] + (['audio','frames','video'] if project == blue else []))
                return dict(open_project_id=token, **{k:context[k] for k in ('language','project_id','project_revision')})

            target = await select(blue)
            await inspect_media(c,call,blue,output)
            row, = (await call(c, 'get_transcript'))['segments']
            assert (row['text'], row['start_ms'], row['end_ms']) == ('Helo', 0, 1000)
            original, = (await call(c,'list_saved_results',kind='transcript'))['results']
            assert original['active']
            row['text'] = 'Hello'
            result = await call(c, 'update_transcript_segments', segments=[row],
                                base_result_id=original['result_id'], **target)
            target['project_revision'] = result['project_revision']
            current, = result['results']
            assert current['sources']['transcript']==original['result_id'] and current['can_undo']
            for command, expected in [('undo_segment_edit','Helo'),('redo_segment_edit','Hello')]:
                restored = await call(c,command,kind='transcript',result_id=current['result_id'],**target)
                target['project_revision']=restored['project_revision']
                previous,current=current,restored['results'][0]
                assert current['sources']['transcript']==previous['result_id']
                entry, = (await call(c,'get_transcript'))['segments']
                assert (entry['text'],entry['start_ms'],entry['end_ms'])==(expected,0,1000)
            history = (await call(c,'list_saved_results',kind='transcript'))['results']
            assert len(history)==4 and history[0]['result_id']==current['result_id']
            assert history[-1]['result_id']==original['result_id'] and not history[-1]['active']
            assert (red/document).read_bytes() == before
            print('PASS: edit, undo and redo kept four saved transcript versions, timing and the other project intact.')
            # Fixed review answers for this practice clip only. Inspect the returned
            # frames and audio independently before using these expectations.
            cues = [dict(start_ms=1000,end_ms=2950,text='A blue rectangle slides right.'),
                    dict(start_ms=3450,end_ms=4000,text='End.')]
            assert (await call(c,'validate_description_timing',segments=cues,**target))['valid']
            saved = await call(c,'save_generated_descriptions',segments=cues,**target)
            target['project_revision'] = saved['project_revision']
            words = [dict(start_ms=1000,end_ms=3000,text='BLUE',frame_ms=1250),
                     dict(start_ms=3000,end_ms=4000,text='END',frame_ms=3375)]
            await call(c,'save_generated_ocr',segments=words,**target)
            for tool, expected in [('get_audio_descriptions',cues), ('get_existing_ocr',words)]:
                rows = (await call(c,tool))['segments']
                assert len(rows) == len(expected)
                assert all(all(row[k] == v for k,v in item.items()) for row,item in zip(rows,expected))
            assert (red/document).read_bytes() == before
            corrected = (blue/document).read_bytes()
            data = json.loads(corrected)
            assert data['transcript'][0]['text'] == 'Hello'
            assert any('Helo' in json.dumps(result['payload']) for result in data['languageResults'])
            # Run the same three-step flow on only the chosen copy. Verify
            # client progress callbacks, mandatory context and per-write consent.
            target = await select(blue)
            notices = []
            async def notify(progress,total,message):
                notices.append((progress,total,message))
            async def stage(tool,**args):
                result = await c.call_tool(tool,args,progress_callback=notify)
                assert not result.isError, result.content[0]
                data = result.structuredContent
                current = (len(data['analysis']['completed']),3,data['analysis']['message'])
                if not connect:  # The SDK advertises a callback. A desktop host may expose only structured progress.
                    assert notices[-1] == current
                print('Progress',int(current[0]),'of 3.',current[2])
                return data
            await call(c,'analyze_video',True,**{k:v for k,v in target.items() if k!='open_project_id'})
            run = await stage('analyze_video',**target)
            run_id = run['job_id']
            for _ in range(160):
                clip = await call(c,'get_processing_status',job_id=run['analysis']['media_job_id'])
                if clip['state'] not in ('running','queued'):
                    break
                await asyncio.sleep(.08)
            assert clip['state'] == 'completed'
            video = await c.call_tool('get_video_resource',{'resource_id':clip['resources'][0]['resource_id']})
            assert not video.isError and video.content[1].resource.mimeType == 'video/mp4'
            assert base64.b64decode(video.content[1].resource.blob) == (blue/data['source']).read_bytes()
            stage_params = target | dict(analysis_id=run_id)
            speech = [dict(start_ms=0,end_ms=1000,text='Hello.'),
                      dict(start_ms=3000,end_ms=3400,text='[Beep]')]
            s1 = await stage('save_generated_transcript',segments=speech,**stage_params)
            stage_params['project_revision']=s1['project_revision']
            handoff = await call(c,'get_analysis_context',job_id=run_id,limit=1)
            assert handoff['analysis']['context_offset'] == 1 and handoff['summary'] is None
            assert handoff['transcript']['segments'][0]['text']=='Hello.'
            await call(c,'save_generated_summary',True,summary='Incomplete',**stage_params)
            handoff = await call(c,'get_analysis_context',job_id=run_id,offset=1,limit=1)
            assert handoff['analysis']['context_offset'] is None
            assert handoff['transcript']['segments'][0]['text']=='[Beep]'
            overview='After a greeting, a blue rectangle moves right. A short beep accompanies the word END.'
            chapters=[dict(start_ms=0,end_ms=4000,title='A moving title',summary=overview)]
            s2 = await stage('save_generated_summary',summary=overview,chapters=chapters,**stage_params)
            stage_params['project_revision']=s2['project_revision']
            handoff = await call(c,'get_analysis_context',job_id=run_id)
            assert handoff['summary']['chapters'] == chapters
            assert handoff['summary']['summary'].startswith(overview)
            assert [r['text'] for r in handoff['transcript']['segments']]==['Hello.','[Beep]']
            assert handoff['dialogue_gaps']['segments'] and handoff['analysis']['next_tool']=='save_generated_descriptions'
            validation={k:v for k,v in stage_params.items() if k!='analysis_id'}
            assert (await call(c,'validate_description_timing',segments=cues,**validation))['valid']
            s3 = await stage('save_generated_descriptions',segments=cues,**stage_params)
            finished=await call(c,'get_processing_status',job_id=run_id)
            assert finished['state']=='completed' and finished['progress']==100
            if not connect:
                assert [n[0] for n in notices]==[0,1,2,3]
            assert s3['analysis']['completed']==['transcript','summary','descriptions']
            assert (red/document).read_bytes()==before
            # Offer the language catalog and copy one row from the exact version
            # created by this run. Use fixed Hindi for the fixture only.
            catalog = await call(c,'list_target_languages',mode='translate',ask_user=True)
            option = dict(name='Hindi',code='hi')
            assert option in catalog['choices']
            assert catalog['action']=='ask_in_chat' and catalog['next_offset']==10
            assert not catalog.get('selected') and catalog['message'].startswith('Which language would you like to translate into?')
            assert '1. '+catalog['choices'][0]['name']+'\n' in catalog['message']
            more = await call(c,'list_target_languages',mode='translate',ask_user=True,offset=catalog['next_offset'])
            assert '11. '+catalog['choices'][10]['name']+'\n' in more['message']
            filtered = await call(c,'list_target_languages',mode='translate',ask_user=True,search='Hindi')
            assert filtered['choices']==[option] and not filtered.get('selected') and filtered['next_offset'] is None
            assert '1. Hindi\n' in filtered['message']
            print('Language choices:',len(catalog['choices']),catalog['action'],'more, search, no default. Test reply: 1. Hindi.',flush=True)
            listing = await call(c,'list_saved_results',kind='transcript')
            selected = listing['results'][0]
            assert selected['result_id']==s1['results'][0]['result_id'] and selected['active']
            view = dict(project_id=target['project_id'],project_revision=s3['project_revision'])
            item = dict(kind='transcript',result_id=selected['result_id'])
            rows = (await call(c,'get_saved_result',**view,**item))['segments']
            item['segment_ids']=[rows[0]['id']]
            copy_ref = dict(**view,language=target['language'],open_project_id=target['open_project_id'])
            copy = await call(c,'copy_results',target_language='mr',selections=[item],**copy_ref)
            copy_ref['project_revision']=copy['project_revision']
            copy_row = copy['results'][0]
            assert copy_row['count']==1 and copy_row['language']=='mr'
            # Translate a selected transcript row, the chapter summary and all
            # descriptions as one transaction. Verify the originals via MCP.
            view['project_revision']=copy['project_revision']
            summary_key = dict(kind='summary',result_id=s2['results'][0]['result_id'])
            description_key = dict(kind='descriptions',result_id=s3['results'][0]['result_id'])
            old_descriptions=(await call(c,'get_saved_result',**view,**description_key))['segments']
            old_summary=await call(c,'get_saved_result',**view,**summary_key)
            assert old_summary['chapters']==chapters and len(old_descriptions)==2
            hindi = ['नीला आयत दाईं ओर खिसकता है।','समाप्त।']
            overview_hi = 'अभिवादन के बाद एक नीला आयत दाईं ओर खिसकता है। अंत में बीप सुनाई देती है।'
            chapter_hi = dict(title='चलता हुआ शीर्षक',summary=overview_hi)
            translated = await call(c,'translate_results',target_language=filtered['choices'][0]['code'],
                selections=[item|dict(translations=[dict(id=rows[0]['id'],text='नमस्ते।')]),
                            summary_key|dict(summary=overview_hi,chapters=[chapter_hi]),
                            description_key|dict(translations=[dict(id=r['id'],text=t) for r,t in zip(old_descriptions,hindi)])],
                **copy_ref)
            outputs = {o['kind']:o for o in translated['results']}
            assert set(outputs)=={'transcript','summary','descriptions'}
            assert all(o['language']=='hi' for o in outputs.values())
            version = outputs['transcript']
            assert version['sources']['transcript']==item['result_id']
            view['project_revision']=translated['project_revision']
            for new,word in [(copy_row,rows[0]['text']),(version,'नमस्ते।')]:
                page = await call(c,'get_saved_result',**view,kind='transcript',result_id=new['result_id'])
                row, = page['segments']
                assert row['text']==word
                assert all(row[k]==rows[0][k] for k in ('start_ms','end_ms'))
            assert (await call(c,'get_transcript'))['segments']==rows
            async def result_page(kind):
                return await call(c,'get_saved_result',**view,kind=kind,result_id=outputs[kind]['result_id'])
            new_descriptions = (await result_page('descriptions'))['segments']
            assert [r['text'] for r in new_descriptions]==hindi
            assert [(r['start_ms'],r['end_ms']) for r in new_descriptions]==[(r['start_ms'],r['end_ms']) for r in old_descriptions]
            page = await result_page('summary')
            assert page['chapters']==[chapters[0]|chapter_hi] and page['summary'].startswith(overview_hi)
            assert (await call(c,'get_saved_result',**view,**description_key))['segments']==old_descriptions
            assert (await call(c,'get_saved_result',**view,**summary_key))['chapters']==chapters
            print('PASS: one-row copy and three-part Hindi translation, chapter and cue timings, unchanged source versions.')
            corrected=(blue/document).read_bytes()
            assert all(w in json.loads(corrected)['summary'] for w in ['greeting','END'])
            red_target = await select(red)
            await call(c, 'save_generated_summary', True, summary='Wrong target', **target)
            assert (red/document).read_bytes() == before
            result = await call(c, 'validate_description_timing', segments=[
                dict(start_ms=500, end_ms=2000, text='A rectangle appears.')], **red_target)
            assert not result['valid']
            await call(c, 'save_generated_summary', summary='A greeting.', chapters=[
                dict(start_ms=0, end_ms=4000, title='Greeting', summary='Hello.')], **red_target)
            assert (blue/document).read_bytes() == corrected
            summary = await call(c, 'get_existing_summary')
            assert summary['summary'] == json.loads((red/document).read_bytes())['summary']
            assert summary['summary'].startswith('A greeting.\n\n## ') and summary['summary'].endswith('Greeting\n\nHello.')
            assert summary['chapters'] == [dict(start_ms=0, end_ms=4000, title='Greeting', summary='Hello.')]
            assert len([e for e in host.history if e.get('confirm_save')]) == 11
    finally:
        host.stop()
    print('PASS: explicit choice, caption correction and original version, timed descriptions, screen text, target isolation, conflict and chapter summary.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('--local-zip', type=Path, help='Use a trusted local marketplace build and the installed relay.')
    parser.add_argument('--inspect', type=Path, help='Write returned rehearsal frames and WAV into a new folder.')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp, zipfile.ZipFile(args.archive) as z:
        if sum(i.file_size for i in z.infolist()) > 4_000_000:
            raise ValueError('Use the Vidi Studio practice projects ZIP.')
        home = Path(tmp)
        unpack(args.archive,home)
        program = None
        if args.local_zip:
            if not os.environ.get('VIDISTUDIO_TEST_ENGINE'):
                parser.error('Set VIDISTUDIO_TEST_ENGINE to the installed engine for a packaged plugin test.')
            unpack(args.local_zip,home/'local')
            program = home/'local/plugins/vidi-studio/server'/('vidistudio-mcp.exe' if os.name == 'nt' else 'vidistudio-mcp')
            assert program.is_file()
        with desktop_presence(home) if program else nullcontext():
            asyncio.run(exercise(home,program,args.inspect))
