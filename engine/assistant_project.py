"""App-side access to an approved saved project or editor. No MCP caller ever supplies a folder or command."""
import copy
import hashlib
import json
import math
import re
import uuid
from fractions import Fraction
from pathlib import Path

import language_results as results
import parity
import provider_policy
import processing_history
import youtube_metadata
import youtube_playback
from assistant_contract import (CONFLICT, LOCAL_ONLY, Failure, Select, Version, WRITES, Summary,
                                Ocr, Speech, Descriptions, TOOLS, YouTubeMetadata, YouTubePlaylist)

KINDS = {'transcript': 'transcript', 'descriptions': 'cues', 'ocr': 'screenText', 'summary': 'summary'}


def milliseconds(seconds):
    return round(float(seconds) * 1000)


def bounds(row):
    return dict(start_ms=milliseconds(row['start']), end_ms=milliseconds(row['end']))


def revision(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def linked(path):
    return path.is_symlink() or (hasattr(path, 'is_junction') and path.is_junction())


def checked_root(folder):
    """Validate before project_lock can create or touch the lock file."""
    folder = Path(folder)
    if linked(folder) or not folder.is_dir():
        raise Failure('Reopen the original project folder in Vidi Studio.')
    root = folder.resolve()
    for name in ('project.json', '.engine.lock'):
        path = root / name
        if linked(path) or path.exists() and (not path.is_file() or path.stat().st_nlink != 1):
            raise Failure('Linked project files cannot be shared.')
    if not (root / 'project.json').is_file():
        raise Failure('Reopen the project in Vidi Studio.')
    return root


def token(kind, row):
    return uuid.uuid5(uuid.NAMESPACE_URL, kind + ':' + row['id']).hex


def public_row(kind,row):
    item = dict(id=token(kind, row), text=row['text'], **bounds(row))
    for key in ('speaker','words') if kind == 'transcript' else ('box','frame_ms') if kind == 'ocr' else ():
        value = row.get(key)
        # Desktop projects can store an unknown speaker as an empty label.
        if key == 'speaker' and isinstance(value, str) and not value.strip():
            continue
        if value is not None:
            item[key] = value
    return item


def legacy_chapter_suffix(chapters):
    return ''.join(f"\n\n## {parity.clock(c['start_ms']/1000)} – {c['title']}\n\n{c['summary']}" for c in chapters)


def chapter_suffix(chapters):
    # Timing belongs to structured chapter metadata, not the reader's Markdown.
    return ''.join(f"\n\n## {c['title']}\n\n{c['summary']}" for c in chapters)


def summary_text(overview,chapters):
    text = overview + chapter_suffix(chapters)
    if len(text) > 120000:
        raise Failure('Shorten the summary including chapters to 120,000 characters.')
    return text


def summary_parts(record):
    text = record['payload'].get('summary','')
    if record.get('assistantTextHash') == hashlib.sha256(text.encode()).hexdigest():
        chapters=record.get('assistantChapters',[])
        for suffix in (chapter_suffix(chapters), legacy_chapter_suffix(chapters)):
            if suffix and text.endswith(suffix):
                return text[:-len(suffix)],chapters
    return text,[]


def interval(start, end, duration):
    if start < 0 or end <= start or end > duration:
        raise Failure('Use increasing millisecond timestamps within the video duration.')


def validate_sequence(rows, duration, overlap=False):
    previous = 0
    seen = set()
    for row in rows:
        interval(row.start_ms, row.end_ms, duration)
        if row.start_ms < previous:
            raise Failure('Order segments by time and remove overlaps.')
        previous = row.start_ms if overlap else row.end_ms
        key = row.start_ms, row.end_ms, getattr(row, 'text', ''), tuple(getattr(row, 'box', None) or [])
        if key in seen:
            raise Failure('Remove duplicate segments.')
        seen.add(key)


def timing(rows, transcript, duration):
    warnings, conflicts = [], []
    for i, row in enumerate(rows, 1):
        start, end = row['start'], row['end']
        if not 0 <= start < end <= duration + .0005:
            conflicts.append(f'Row {i} is outside the video.')
        if i > 1 and start < rows[i-2]['end']:
            conflicts.append(f'Row {i} overlaps another description.')
        if any(start < speech['end'] and end > speech['start'] for speech in transcript):
            conflicts.append(f'Row {i} overlaps dialogue.')
        if len(row['text'].split()) > max(1, (end-start)*2.5):
            warnings.append(f'Row {i} may be too long at 150 words per minute.')
    if not transcript:
        warnings.append('No transcript. Check for dialogue against the original audio.')
    return dict(valid=not conflicts, warnings=warnings[:100], conflicts=conflicts[:100])


def clean_guidance(pair):
    # Metadata alone never shares a custom prompt.
    value = ' '.join(pair.get(key, '') for key in ('system_instruction', 'user_prompt'))
    return value[:4096]


class Project:
    def __init__(self, core, root, identity, handle, *, saved_source=None, processing_source=None):
        self.core, self.root, self.identity, self.handle = core, checked_root(root), identity, handle
        self.path = self.root / 'project.json'
        self.rev = revision(self.path)
        self.p = json.loads(self.path.read_text(encoding='utf-8-sig'))
        if self.p.get('id') != identity or self.rev != revision(self.path):
            raise Failure(CONFLICT)
        # A YouTube snapshot is allowed only when BOTH the native library and
        # the manifest agree. Processing additionally requires a managed playback asset.
        self.source_type = saved_source or processing_source or 'local'
        self.read_only = saved_source is not None
        if self.source_type == 'youtube':
            if (self.p.get('cloudVideo') is not None or self.p.get('_exportView') or
                    not (self.p.get('sourceType') == 'youtube' or self.p.get('youtubeURL')
                         or self.p.get('youtubeVideoID'))):
                raise Failure(CONFLICT)
        elif (self.source_type != 'local' or not provider_policy.local_video(self.p)
              or '://' in str(self.p.get('source', ''))):
            raise Failure(LOCAL_ONLY)
        # No assistant media path accepts a URL or a client-provided file.
        if self.source_type == 'youtube' and not self.read_only:
            self.source()
        core.migrate_project_schema(self.root, self.p)
        self.language = self.p['selectedLanguage']
        self.duration = milliseconds(self.p['duration'])
        self.languages = {k: results.effective_language(self.p, k) for k in ('summary', 'transcript', 'descriptions')}

    def source(self):
        if self.source_type == 'youtube':
            path = self.attachment_source()
            if youtube_playback.local_asset(self.root, self.p, self.core) is None:
                raise Failure('Check the Local Playback Video timing in Vidi Studio before processing.')
            return path
        relative = Path(self.p.get('source') or '')
        if len(relative.parts) != 2 or relative.parts[0] != 'source' or relative.is_absolute():
            raise Failure('Open a local video project with an original source.')
        path = self.root / relative
        if (linked(path.parent) or linked(path) or not path.is_file() or path.stat().st_nlink != 1
                or self.core.local(self.root, relative) != path):
            raise Failure('A linked or missing video cannot be shared.')
        return path

    def attachment_source(self):
        if self.source_type == 'local':
            return self.source()
        asset = self.p.get('youtubePlaybackVideo')
        if (not isinstance(asset, dict) or not isinstance(asset.get('path'), str)
                or asset['path'] not in youtube_playback.managed_paths(asset)
                or '-thumbnail' in asset['path'] or asset['path'].endswith(('.jpg','.png'))):
            raise Failure('Attach a Local Playback Video to this YouTube project first.')
        path = self.root / asset['path']
        if (linked(path.parent) or linked(path) or not path.is_file() or path.stat().st_nlink != 1
                or not path.stat().st_size or self.core.local(self.root, asset['path']) != path):
            raise Failure('The local playback video is missing or linked. Attach it again.')
        return path

    @property
    def has_audio(self):
        if self.source_type == 'youtube' and isinstance(self.p.get('youtubePlaybackVideo'), dict):
            return self.p['youtubePlaybackVideo'].get('hasAudio') is not False
        return bool(self.p.get('hasAudio', True))

    def playback_status(self):
        """Only expose a display basename, never a project path or URL."""
        youtube = self.source_type == 'youtube'
        asset = self.p.get('youtubePlaybackVideo') if youtube else None
        attached = isinstance(asset, dict) if youtube else bool(self.p.get('source'))
        name = asset.get('sourceName') if youtube and attached else None
        size = None
        status = 'not_attached' if not attached else 'unavailable'
        try:
            path = self.attachment_source()
            size = path.stat().st_size
            if not name:
                name = path.name
            status = 'timing_mismatch'
            self.source()
            status = 'available'
        except (Failure, OSError, ValueError, TypeError):
            pass
        if isinstance(name, str) and '://' not in name:
            name = ''.join(c for c in name.replace(chr(92), '/').split('/')[-1] if c.isprintable())[:512]
        else:
            name = None
        return dict(source_type=self.source_type, local_video_attached=attached,
                    local_video_available=size is not None, local_video_name=name or None,
                    local_video_size=size, playback_status=status, processing_supported=status == 'available')

    def version(self):
        return dict(project_id=self.handle, project_revision=self.rev)

    def unchanged(self):
        if self.path.is_symlink() or revision(self.path) != self.rev:
            raise Failure(CONFLICT)

    def saved_youtube_details(self):
        """Project data only. Never refresh the API, read credentials or open a link."""
        if not self.read_only or self.source_type != 'youtube':
            raise Failure(LOCAL_ONLY)
        details = self.p.get('youtubeMetadata')
        result = {'youtube_metadata_status':'not_saved'}
        try:
            url = parity.youtube_url(self.p.get('youtubeURL') or '')
        except (ValueError, TypeError, AttributeError):
            url = None
        ident = url.rsplit('=', 1)[1] if url else self.p.get('youtubeVideoID')
        if isinstance(ident, str) and re.fullmatch(r'[A-Za-z0-9_-]{11}', ident):
            result.update(youtube_video_id=ident, youtube_url='https://www.youtube.com/watch?v=' + ident)
        if not details:
            return result
        result['youtube_metadata_status'] = 'unavailable'
        if not isinstance(details, dict):
            return result
        if details.get('videoID') and ident and details['videoID'] != ident:
            return result
        # Restrict nested playlist fields as well as the top-level API fields.
        # Never pass arbitrary project keys, thumbnail query strings or file URLs.
        def playlist(item):
            if not isinstance(item, dict):
                raise ValueError
            return {key:item[key] for key in YouTubePlaylist.model_fields if key in item}

        try:
            if youtube_metadata.metadata_expired(details):
                result['youtube_metadata_status'] = 'expired'
                return result
            saved = {k:details[k] for k in youtube_metadata.FIELDS if k in details}
            if saved.get('playlists') is not None:
                saved['playlists'] = [playlist(item) for item in saved['playlists']]
            if saved.get('openedFromPlaylist') is not None:
                saved['openedFromPlaylist'] = playlist(saved['openedFromPlaylist'])
            thumbnail = str(saved.pop('thumbnailURL', '')).split('?', 1)[0]
            if re.fullmatch(r'https://[a-zA-Z0-9.-]+\.ytimg\.com/[a-zA-Z0-9_./-]+', thumbnail):
                saved['thumbnailURL'] = thumbnail
            metadata = YouTubeMetadata.model_validate(saved).model_dump(exclude_none=True)
        except (TypeError, ValueError, OverflowError):
            return result
        video_id = metadata.get('videoID')
        if 'youtube_url' not in result and video_id and re.fullmatch(r'[A-Za-z0-9_-]{11}',video_id):
            result.update(youtube_video_id=video_id, youtube_url='https://www.youtube.com/watch?v=' + video_id)
        result.update(youtube_metadata=metadata, youtube_metadata_status='saved')
        return result

    def local_fps(self):
        if self.source_type != 'local':
            return None
        fps = None
        try:
            probe = self.core.local(self.root, 'metadata/probe.json')
            if linked(probe) or not probe.is_file() or probe.stat().st_size > 4_000_000:
                raise ValueError
            info = json.loads(probe.read_text(encoding='utf-8-sig'))
            video = next(s for s in info['streams'] if s['codec_type']=='video')
            value = float(Fraction(video['avg_frame_rate']))
            fps = value if math.isfinite(value) and value > 0 else None
        except (OSError, KeyError, StopIteration, ValueError, ZeroDivisionError, TypeError):
            pass
        return fps

    def context(self):
        p = self.p
        fps = self.local_fps()
        try:
            self.source()
            local_media = True
        except (Failure, ValueError, OSError, TypeError):
            local_media = False
        return dict(**self.version(), duration_ms=self.duration, fps=fps, width=int(p.get('width') or 0),
                    height=int(p.get('height') or 0), source_type=self.source_type,
                    language=self.language, transcript_segments=len(p.get('transcript', [])),
                    descriptions=len(p.get('cues', [])), summary_available=bool(p.get('summary')),
                    ocr_segments=len(self.ocr()), has_audio=self.has_audio,
                    local_media=local_media, section_languages=self.languages)

    def ocr(self, language=None):
        history = self.p.get('assistantScreenText', {}).get(language or self.language, [])
        return history[-1]['segments'] if history else []

    def read(self, name, req):
        if name == 'get_active_project_context':
            return self.context()
        if name == 'get_processing_preferences':
            prompts = json.loads(Path(__file__).with_name('ai-defaults.json').read_text())['prompts']
            keys = ('transcript', 'audio_descriptions', 'summary', 'screen_text', 'multilingual_media')
            # Reuse preset resolution. Only enumerated values cross the boundary.
            cfg = self.core.config()
            mode = cfg.get('videoProcessing')
            detail = cfg.get('openAIDetail')
            private = [key for key in keys if cfg.get('prompts',{}).get(key) != prompts[key]]
            stage = getattr(req, 'stage', None)
            pair = None
            if stage:
                # Use exactly the same prompt composition as local video generation.
                # Context placeholders are populated by the skill from separately
                # approved saved results. Never include project text in metadata.
                settings = dict(cfg, outputLanguages={stage: self.language})
                resolved = parity.media_prompt_pair(settings, stage)
                pair = {field: resolved[field] for field in ('system_instruction', 'user_prompt')}
                if sum(map(len, pair.values())) > 120000:
                    raise Failure('Shorten this developer prompt in Vidi Studio before sharing.')
            return dict(stage_prompt=pair, languages={**self.languages, 'screen_text':self.language},
                        video_processing='static' if mode in ('static','standard') else 'agentic',
                        output_detail=detail if detail in ('low','medium','high') else 'low',
                        writing_guidance={k:clean_guidance(prompts[k]) for k in keys},
                        private_overrides=private,
                        timing='Use original milliseconds and fit natural narration into dialogue gaps.')
        if name == 'get_existing_summary':
            active = results.active(self.p, 'summary') or {}
            text = self.p.get('summary', '')
            chapters = active.get('assistantChapters', []) if active.get('assistantTextHash') == hashlib.sha256(text.encode()).hexdigest() else []
            return dict(**self.version(), language=self.language, summary=text, chapters=chapters)
        if name == 'get_dialogue_gaps':
            rows = [bounds(r) for r in parity.dialogue_free_ranges(self.p, self.p['duration'])]
        else:
            kind = 'ocr' if 'ocr' in name else 'transcript' if 'transcript' in name else 'descriptions'
            stored = self.ocr() if kind == 'ocr' else self.p.get(KINDS[kind], [])
            rows = [public_row(kind,row) for row in stored]
        if isinstance(req, Select):
            rows = [row for row in rows if row['id'] == req.id]
            if len(rows) != 1:
                raise Failure('Unknown segment for the active result. Read the current rows again.')
            start, stop = 0, 1
        else:
            # Older YouTube projects may have saved rows but no known duration.
            duration = self.duration or max((r['end_ms'] for r in rows), default=0)
            end = duration if req.end_ms is None else req.end_ms
            if duration or req.start_ms is not None or req.end_ms is not None:
                interval(req.start_ms or 0, end, duration)
            rows = [r for r in rows if r['end_ms'] > (req.start_ms or 0) and r['start_ms'] < end]
            start, stop = req.offset, req.offset + req.limit
        version = self.version()
        if name != 'get_dialogue_gaps' and kind != 'ocr' and (active := results.active(self.p,kind)):
            from assistant_versions import result_id
            version['result_id'] = result_id(self,kind,active['id'])
        return dict(**version, language=self.language, total=len(rows),
                    next_offset=stop if stop < len(rows) else None, segments=rows[start:stop])

    def assemble(self, kind, supplied, update, checking=False):
        previous = self.ocr() if kind == 'ocr' else self.p.get(KINDS[kind], [])
        lookup = {token(kind, row):row for row in previous}
        changes = {}
        if not checking:
            validate_sequence(supplied, self.duration, overlap=kind == 'ocr')
        for item in supplied:
            if update != (item.id is not None) or update and (item.id not in lookup or item.id in changes):
                raise Failure('Updates need unique current IDs. Omit IDs for a new version.')
            row = copy.deepcopy(lookup[item.id]) if update else {'id':str(uuid.uuid4())}
            if isinstance(item, Speech):
                if item.words:
                    validate_sequence(item.words, item.end_ms)
                    if item.words[0].start_ms < item.start_ms:
                        raise Failure('Word timestamps must be inside the speech segment.')
                    row['words'] = [w.model_dump() for w in item.words]
                elif (row.get('text'), row.get('start'), row.get('end')) != (item.text, item.start_ms/1000, item.end_ms/1000):
                    row.pop('words', None)
                if item.speaker:
                    row['speaker'] = item.speaker
            if isinstance(item, Ocr):
                if item.box:
                    x, y, w, h = item.box
                    if not w or not h or x+w > 1 or y+h > 1:
                        raise Failure('The screen text rectangle must be inside the frame.')
                    row['box'] = item.box
                if item.frame_ms is not None:
                    row['frame_ms'] = item.frame_ms
                if 'frame_ms' in row and not item.start_ms <= row['frame_ms'] < item.end_ms:
                    raise Failure('Use a frame timestamp inside this OCR segment.')
            row.update(text=item.text, start=item.start_ms/1000, end=item.end_ms/1000, origin='ai')
            row.pop('processing', None)
            changes[item.id or row['id']] = row
        if not update:
            return list(changes.values())
        return sorted([changes.get(token(kind, r), copy.deepcopy(r)) for r in previous], key=lambda r:r['start'])

    def check_timing(self, req):
        if req.project_id != self.handle or req.project_revision != self.rev:
            raise Failure(CONFLICT)
        if req.language != self.language:
            raise Failure('Use the current project language for timing checks.')
        rows = self.assemble('descriptions', req.segments, bool(req.segments[0].id), True)
        return timing(rows, self.p.get('transcript', []), self.p['duration'])

    def apply(self, name, req, authorize, analysis_sources=None):
        if self.read_only:
            raise Failure(LOCAL_ONLY)
        if isinstance(req, Version) and (req.project_id != self.handle or req.project_revision != self.rev):
            raise Failure(CONFLICT)
        if name == 'validate_description_timing':
            return self.check_timing(req)
        if name in ('save_generated_transcript','save_generated_descriptions'):
            confirmed = getattr(req, 'confirmed_no_speech', False) or getattr(req, 'confirmed_no_gap', False)
            if (not req.segments) != confirmed or (confirmed and analysis_sources is None):
                raise Failure('Supply timed segments. Only a verified analysis with no speech or no usable gap can save an empty result.')
        if name not in WRITES:
            return self.read(name, req)
        kind = next(k for k in KINDS if k.rstrip('s') in name)
        update = name.startswith('update_')
        try:
            code = results.language(req.language)
        except ValueError:
            raise Failure('Use a supported Vidi Studio language code.')
        if code != self.language:
            raise Failure('Use the current project language for edits. Use copy_results or translate_results for other languages.')
        if getattr(req,'base_result_id',None):
            from assistant_versions import result_id
            active = results.active(self.p,kind)
            if not active or req.base_result_id != result_id(self,kind,active['id']):
                raise Failure('Select the intended version and reread the current segment before editing.')
        p = self.p
        warnings = []
        working = copy.deepcopy(p)
        if kind == 'summary':
            validate_sequence(req.chapters, self.duration)
            # Preserve plain-text drafts from earlier clients. For generated
            # Markdown use the same title and preamble handling as the desktop.
            overview = req.summary
            if any(line.startswith('# ') for line in overview.splitlines()):
                try:
                    overview = parity.final_summary(overview)
                except ValueError as exc:
                    raise Failure(str(exc)) from None
            text = summary_text(overview,[c.model_dump() for c in req.chapters])
            self.core.import_assets.save_summary(working, text, origin='ai')
            count = 1
        else:
            rows = self.assemble(kind, req.segments, update, False)
            count = len(req.segments)
            if kind == 'descriptions':
                report = timing(rows, p.get('transcript', []), p['duration'])
                if not report['valid']:
                    raise Failure(report['conflicts'][0])
                warnings = report['warnings']
            if kind != 'ocr':
                try:
                    self.core.save_segments(working, rows if kind == 'transcript' else working['transcript'],
                                            rows if kind == 'descriptions' else working['cues'])
                except ValueError:
                    raise Failure('Check for overlapping segments and invalid timing.')
                if not update:
                    for field in results.FIELDS[kind]:
                        if field not in (KINDS[kind], kind+'Generated', 'descriptionTimingAudit'):
                            working.pop(field, None)
                ids = {s.id for s in req.segments}
                for row in rows:
                    if not update or token(kind, row) in ids:
                        row['origin'] = 'ai'
                        row.pop('processing', None)
        if kind == 'ocr':
            p.setdefault('assistantScreenText', {}).setdefault(code, []).append(dict(
                id=str(uuid.uuid4()), segments=rows))
        else:
            record = results.record(p, kind, code, results.payload(working, kind))
            record['assistantGenerated'] = True
            if analysis_sources is not None:
                record['sourceResultIDs'].update(analysis_sources)
                if kind != 'summary' and not req.segments:
                    record['origin'] = 'ai'
                    record['payload'][kind+'Generated'] = True
            if kind == 'summary':
                record.update(assistantChapters=[c.model_dump() for c in req.chapters],
                              assistantTextHash=hashlib.sha256(text.encode()).hexdigest())
            old = results.active(p,kind) if update else None
            if old:
                record['sourceResultIDs'].update(old.get('sourceResultIDs', {}) | {kind:old['id']})
            from assistant_versions import ACTOR
            command = {'transcript': 'reanalyze-transcript-segment' if update else 'transcribe',
                       'descriptions': 'reanalyze-segment' if update else 'generate-ad-cues',
                       'summary': 'generate-summary'}[kind]
            record['sourceProcessing'] = processing_history.input_facts(p,record['sourceResultIDs'])
            processing_history.apply(record,old,command,processing_history.evidence(ACTOR))
            p['languageResults'].append(record)
            p['activeResultIDs'].setdefault(code, {})[kind] = record['id']
            results.project(p)
            p['hasProcessed'] = True
        authorize()
        self.unchanged()
        self.core.save(self.root, p)
        self.rev = revision(self.path)
        from assistant_versions import metadata
        return dict(**self.version(), kind=kind, count=count, language=code, warnings=warnings,
                    results=[metadata(self,record)] if kind!='ocr' else [],
                    message='Saved a new version. Earlier versions were retained.')
