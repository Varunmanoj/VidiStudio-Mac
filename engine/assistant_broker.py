"""Application-owned broker. The native parent's private pipes are the control plane."""
import concurrent.futures
import json
import os
from pathlib import Path
import secrets
import shutil
import stat
import sys
import threading
import time

import assistant_ipc as ipc
from assistant_contract import (CLOSED, CONFLICT, CHOOSE_LIBRARY, LIBRARY_READS, READ_ONLY, LOCAL_ONLY,
                                Failure, MAX_REQUEST, MEDIA, NO_PROJECT,
                                TOOLS, VERSION, Video, WRITES, RESULT_WRITES, scopes, validate)
from assistant_project import Project, checked_root, linked
from assistant_media import AttachmentJob, Job, NarrationJob, MAX_BLOB
from assistant_analysis import Analysis
import output_languages
import assistant_versions

LIFETIME = 30 * 60
MAX_SESSIONS = 8
MAX_JOBS = 8
CHOOSE = ('Several projects are open. Call list_projects with open_only=true, ask the user which project '
          'to change and wait for their answer. Pass its open_project_id to get_active_project_context and each save.')
STALE = 'This project choice is no longer valid. List open projects again and ask the user which one to use.'


STALE_LIBRARY = 'This library choice is no longer available. Call list_projects again and confirm the project.'


def event(kind, **fields):
    record = json.dumps(dict(event=kind, **fields), ensure_ascii=True)
    with output_lock:
        print(record, flush=True)


output_lock = threading.Lock()


class Session:
    def __init__(self, channel):
        self.channel = channel
        self.id = secrets.token_hex(8)
        self.project = None
        self.handle = secrets.token_hex(16)
        self.granted = set()
        # The native window identifiers never leave the app-side broker.
        self.choices = {}
        self.library_choices = {}  # Session IDs -> (native token, displayed name, source).
        self.library_selected = None
        self.editor_bound = False
        self.library_editing = False
        self.selected = None
        self.unsupported = False
        self.interactive = False
        self.jobs = {}
        self.analysis = None
        self.deadline = time.monotonic() + LIFETIME
        self.revoked = threading.Event()

    def check(self):
        if self.revoked.is_set() or time.monotonic() >= self.deadline:
            raise Failure('Session expired. Reconnect and request project context.')

    def stop_analysis(self, failed=False):
        run = self.analysis
        if run and run.active:
            run.stop(failed)
            self.discard_analysis_media()
            event('analysis', project=run.identity, folder=self.project[0] if self.project else None, status=run.message, session=self.id, state=run.state)

    def discard_analysis_media(self):
        for key, job in list(self.jobs.items()):
            if self.analysis and key in self.analysis.jobs:
                self.jobs.pop(key, None)
                job.stop()

    def clear(self):
        self.stop_analysis()
        self.analysis = None
        jobs, self.jobs = self.jobs, {}
        for job in jobs.values():
            job.stop()

    def release_project(self, unsupported=False):
        self.clear()
        self.granted.intersection_update({'projects', 'open_projects'})
        self.project = None
        self.selected = self.library_selected = None
        self.editor_bound = False
        self.library_editing = False
        self.handle = secrets.token_hex(16)
        self.unsupported = unsupported

    def revoke(self):
        if self.revoked.is_set():
            return
        self.revoked.set()
        self.clear()
        self.channel.close()


class Broker:
    def __init__(self, core, version):
        self.core, self.version = core, version
        self.listener = ipc.Listener()
        self.model_lookup = threading.Lock()
        self.model_catalog = None
        self.sessions = {}
        self.pending = {}
        self.stopped = threading.Event()
        self.manual = None
        self.editor_open = False
        self.local_editor_open = False
        self.active_project_supported = False
        self.multiple_projects = False
        self.storage = core.config_path().parent / 'AssistantMedia'
        self.storage.mkdir(parents=True, mode=0o700, exist_ok=True)
        if linked(self.storage):
            raise PermissionError
        if os.name != 'nt':
            info = self.storage.stat()
            if info.st_uid != os.getuid() or info.st_mode & 0o077:
                raise PermissionError
        # A lock on the endpoint guarantees only this broker owns its cache.
        for path in self.storage.iterdir():
            if (len(path.name) == 32 and all(c in '0123456789abcdef' for c in path.name)
                    and not linked(path) and (path / '.vidistudio-media').is_file()):
                shutil.rmtree(path, ignore_errors=True)

    def publish(self):
        event('sessions', sessions=[dict(id=s.id, pid=s.channel.pid, permissions=sorted(s.granted),
                                         authorized=bool(s.project)) for s in list(self.sessions.values())
                                     if s.interactive and not s.revoked.is_set()])

    def request(self, session, action, *, library_choice=None, **params):
        session.check()
        key = secrets.token_hex(12)
        reply = self.pending[key] = concurrent.futures.Future()
        try:
            if library_choice is not None:
                params['library_target'] = session.library_choices[library_choice][0]
            elif session.library_selected and action != 'library':
                params['library_target'] = session.library_choices[session.library_selected][0]
            elif session.selected and action != 'library':
                params['target'] = session.choices[session.selected]
            event(action, request=key, session=session.id, pid=session.channel.pid, **params)
            answer = reply.result(timeout=90 if action in ('approve','library','library_approve') else 10)
            session.check()
            if answer.get('choice') == 'unsupported':
                raise Failure(LOCAL_ONLY)
            if answer.get('choice') == 'stale':
                raise Failure(STALE_LIBRARY)
            if answer.get('choice') not in ('once', 'session', 'allow'):
                if action.startswith('library'):
                    raise Failure('Permission denied or another approval is in progress.')
                raise Failure('Permission denied or the editor is busy. Finish editing and retry.')
            if action == "library":
                return answer
            if not answer.get('folder') or not answer.get('project'):
                raise Failure(STALE_LIBRARY if action.startswith('library_') else NO_PROJECT)
            current = (answer['folder'], answer['project'])
            if library_choice is None and session.project and current != session.project:
                session.revoke()
                raise Failure(CONFLICT)
            return current, answer['choice']
        except concurrent.futures.TimeoutError:
            raise Failure('Approval timed out. Return to Vidi Studio and retry.') from None
        finally:
            self.pending.pop(key, None)

    def activity(self, job):
        state = job.snapshot()['state']
        if isinstance(job, NarrationJob) and state in ('completed', 'failed', 'cancelled'):
            event('saved', project=job.project.identity, folder=str(job.project.root), result_kind='narration',
                  tool=job.name, state=state, status=job.snapshot()['message'])
        if self.stopped.is_set() or job.cancelled.is_set():
            return
        if state == 'completed':
            if isinstance(job, AttachmentJob):
                event('attachment', path=str(job.output))
            elif job.manual and self.manual is job:
                event('attachment', path=str(next(iter(job.files.values()))[0]))
        event('activity', status=job.result['message'], tool=job.name, state=state)

    def prepare_attachment(self, session, req):
        token = req.library_project_id
        choice = session.library_choices.get(token)
        if choice is None or choice[2] not in ('local', 'youtube'):
            raise Failure(STALE_LIBRARY)
        current, _ = self.request(session, 'library_check', library_choice=token)
        project = Project(self.core, *current, session.handle, saved_source=choice[2])
        job = AttachmentJob(project, req, self.storage, self.activity)
        if job.stamp[2] <= req.target_mb * 1_000_000:
            return dict(job_id=job.id, state='completed', progress=100, resources=[], boundaries_ms=[],
                        message=f'The original video already fits the {req.target_mb} MB limit. Use the original file.')
        previous = self.existing_job(session, job)
        if previous:
            return previous.snapshot()
        approved, _ = self.request(session, 'library_approve', library_choice=token, permissions=['attachment'],
                                   tool=job.name, operation=f'Prepare {req.target_mb} MB video attachment')
        if approved != current:
            raise Failure(CONFLICT)
        job.check()
        return self.start_job(session, job).snapshot()

    def manual_copy(self, data):
        try:
            project = Project(self.core, data['folder'], data['project'], '')
            if self.manual:
                self.manual.stop()
            self.manual = Job(project, 'prepare_video_for_analysis', Video(target_mb=data.get('target_mb',450)),
                              self.storage, self.activity, manual=True)
            self.manual.thread.start()
        except Exception:
            event('activity', status='Open a project with local video.', state='failed', tool='prepare_video_for_analysis')

    def listing(self, session, req):
        permission = 'open_projects' if req.open_only else 'projects'
        result = self.request(session, 'library', ask=permission not in session.granted, open_only=req.open_only,
                              permissions=[permission], offset=req.offset, limit=req.limit)
        if result['choice'] == 'session':
            session.granted.add(permission)
            self.publish()
        items = []
        for item in result['projects'][:req.limit]:
            supported = bool(item.get('target')) and (item['source_type'] == 'local' or
                (not req.open_only and item['source_type'] == 'youtube' and item.get('local_playback') is True))
            readable = item['source_type'] in ('local','youtube') and bool(item.get('target'))
            entry = dict(name=str(item['name'])[:512], source_type=item['source_type'], processing_supported=supported)
            if item.get('label'):
                entry['label'] = str(item['label'])[:640]
            if not req.open_only:
                entry['read_supported'] = readable
            if supported or (readable and not req.open_only):
                # Editor handles and library handles never share a namespace.
                choices = session.choices if req.open_only else session.library_choices
                target = item['target'] if req.open_only else (item['target'], entry['name'], entry['source_type'])
                token = next((key for key, value in choices.items() if value == target), None)
                if not token:
                    token = secrets.token_hex(16)
                    choices[token] = target
                entry['open_project_id' if req.open_only else 'library_project_id'] = token
            items.append(entry)
        total = int(result['total'])
        end = req.offset + len(items)
        return dict(projects=items, total=total, next_offset=end if end < total else None)

    def read_library(self, session, name, req):
        """Read only the saved manifest. No editor selection, project lock, media job or save path."""
        token = req.library_project_id
        if token not in session.library_choices:
            raise Failure(STALE_LIBRARY)
        if name not in LIBRARY_READS or getattr(req, 'open_project_id', None):
            raise Failure(READ_ONLY)
        if session.analysis and session.analysis.active and token != session.library_selected:
            raise Failure('Finish or cancel the active analysis before switching to a library project.')
        if session.library_selected != token:
            session.release_project()
            session.library_selected = token
            self.publish()
        _, title, source = session.library_choices[token]
        current, _ = self.request(session, 'library_check')
        if source == 'youtube' and name == 'get_processing_preferences' and req.stage:
            self.require_playback(current, session.handle)
        required = scopes(name, req)
        if source == 'youtube' and name == 'get_project_details':
            required.add('youtube_details')
        needed = required - session.granted
        if needed:
            approved, choice = self.request(session, 'library_approve', permissions=sorted(needed), tool=name)
            if current != approved:
                raise Failure(CONFLICT)
        folder, identity = current
        project = Project(self.core, folder, identity, session.handle, saved_source=source)
        if name == 'get_project_details':
            result = dict(**project.context(), name=title, read_only=True,
                          saved_languages=assistant_versions.saved_languages(project))
            if source == 'youtube':
                result.update(project.saved_youtube_details())
            result.update(project.playback_status())
        elif name == 'check_local_playback_video':
            result = dict(name=title, **project.playback_status())
        elif name in ('list_saved_results', 'get_saved_result', 'list_target_languages'):
            result = assistant_versions.read(project, name, req)
        elif name == 'validate_description_timing':
            result = project.check_timing(req)
        else:
            result = project.read(name, req)
        # The manifest can be replaced by a writer while we are reading it.
        # Never take project_lock here: on Windows that would write a lock file.
        project.unchanged()
        session.check()
        session.project = current
        if needed and choice == 'session':
            session.granted.update(needed)
        self.publish()
        return result, None

    def require_playback(self, current, handle):
        try:
            Project(self.core, *current, handle, processing_source='youtube')
        except (Failure, OSError, ValueError, TypeError):
            raise Failure(LOCAL_ONLY) from None

    def bind_library_edit(self, session, token, req):
        # An ID from a saved read identifies the destination, never the grant.
        if req.open_project_id or token not in session.library_choices:
            raise Failure(STALE_LIBRARY)
        if session.library_choices[token][2] == 'youtube':
            current, _ = self.request(session, 'library_check', library_choice=token)
            self.require_playback(current, session.handle)
        if not session.library_editing or token != session.library_selected:
            if session.analysis and session.analysis.active:
                raise Failure('Finish or cancel the active analysis before changing projects.')
            session.release_project()
            session.library_selected = token
            self.publish()

    def bind_choice(self, session, name, req):
        choice = getattr(req, 'open_project_id', None)
        if choice is not None and choice not in session.choices:
            raise Failure(STALE)
        if name == 'get_active_project_context':
            if not choice and self.multiple_projects:
                raise Failure(CHOOSE)
            if not choice and session.library_selected:
                raise Failure(READ_ONLY)
            if session.library_selected or session.selected != choice:
                # A choice is not permission. Rotate all project data and grants.
                session.release_project()
                session.selected = choice
                self.publish()
            session.editor_bound = True
        elif self.multiple_projects and (not session.selected or
                ((name in WRITES or name == 'analyze_video') and choice != session.selected)):
            raise Failure(CHOOSE)
        elif choice and choice != session.selected:
            raise Failure(STALE)

    def media_models(self, req):
        from model_catalog import openai_input_catalog
        with self.model_lookup:
            cached = bool(self.model_catalog and not req.refresh and time.monotonic() < self.catalog_expires)
            if not cached:
                report = openai_input_catalog()
                if not report:
                    raise Failure('Could not verify OpenAI model documentation. Check the connection and retry. Model support is unknown.')
                self.model_catalog = report
                self.catalog_expires = time.monotonic() + (30 if report['unverified'] else 300)
            report = self.model_catalog

        def matches(row):
            audio = row['audio_input']
            video = row['video_input'] or row['video_read']
            return {'audio': audio, 'video': video, 'either': audio or video,
                    'direct_both': audio and row['video_input'], 'both': audio and video}[req.input_type]

        message = ('OpenAI API documentation only. ChatGPT availability and account access are unknown. '
                   'Distinguish live video input from video_read for files. Cite the model pages.')
        if report['unverified']:
            message += ' Partial check. Missing cards do not establish lack of support.'
        return dict(report, cached=cached, models=[row for row in report['models'] if matches(row)], message=message)

    def invoke(self, session, name, args):
        session.check()
        req = validate(name, args)
        if name == 'check_openai_media_models':
            report = self.media_models(req)
            session.check()
            return report, None
        if name == 'get_connection_status':
            reading = session.library_selected is not None and not session.library_editing
            if session.library_editing:
                state, message = 'authorized', 'Project selected for local processing. Repeat its library_project_id on analysis and saves.'
            elif reading:
                state, message = 'library_read', 'Reading saved content only. Pass the same library_project_id on each read. ' + READ_ONLY
            elif not self.editor_open:
                state, message = 'library', CHOOSE_LIBRARY
            elif not self.active_project_supported:
                state = 'editor' if self.local_editor_open else 'library'
                message = LOCAL_ONLY + ' Saved local and YouTube projects are readable from All Projects.'
                if self.local_editor_open:
                    message += ' ' + CHOOSE
            else:
                state = 'authorized' if session.project else 'editor'
                message = CHOOSE if self.multiple_projects else 'Request active local video project context for access.'
            return dict(available=True, editor_open=self.editor_open, local_editor_open=self.local_editor_open,
                        active_project_supported=self.active_project_supported, multiple_projects=self.multiple_projects,
                        app_version=self.version, version=VERSION, authorized=sorted(session.granted),
                        analysis_available=session.library_editing or (self.active_project_supported and not reading),
                        library_read_only=reading, library_editing=session.library_editing,
                        state=state, message=message), None
        if not session.interactive:
            session.interactive = True
            self.publish()
        if name == 'get_processing_capabilities':
            return dict(transport='stdio', media=['video/mp4','video/webm','image/jpeg','audio/wav'],
                        max_resource_bytes=MAX_BLOB, assistant_multimedia='Unknown. Check client support or attach manually.',
                        local_video_projects_only=False, youtube_requires_local_playback=True, saved_project_sources=['local','youtube'], attachment_limits_mb=[24,500],
                        local_jobs_only=True, paid_api_fallback=False, languages=['auto',*output_languages.options()]), None
        if name == 'list_projects':
            return self.listing(session, req), None
        if name == 'compress_video_for_attachment':
            return self.prepare_attachment(session, req), None
        if name in ('cancel_processing', 'get_processing_status'):
            job = session.jobs.get(req.job_id)
            if isinstance(job, NarrationJob):
                if name == 'cancel_processing' and job.thread.is_alive():
                    job.stop()
                return job.snapshot(), None
            if isinstance(job, AttachmentJob):
                if name == 'cancel_processing':
                    job.stop()
                elif job.snapshot()['state'] == 'completed':
                    try:
                        job.check()
                    except (Failure, OSError):
                        job.stop()
                        raise Failure(CONFLICT) from None
                return job.snapshot(), None
        if name in LIBRARY_READS and getattr(req, 'library_project_id', None):
            return self.read_library(session, name, req)
        token = getattr(req, 'library_project_id', None)
        if name == 'get_active_project_context' and token:
            self.bind_library_edit(session, token, req)
        elif session.library_editing and name != 'get_active_project_context':
            if name in WRITES or name == 'analyze_video':
                if token != session.library_selected or req.open_project_id:
                    raise Failure(STALE_LIBRARY)
        else:
            if token:
                raise Failure(READ_ONLY if session.library_selected else STALE_LIBRARY)
            if session.library_selected and name != 'get_active_project_context':
                raise Failure(CHOOSE_LIBRARY if name in LIBRARY_READS else READ_ONLY)
            if not self.editor_open:
                raise Failure(CHOOSE_LIBRARY if name in LIBRARY_READS else NO_PROJECT)
            if not self.local_editor_open:
                raise Failure(LOCAL_ONLY)
            if (not self.active_project_supported and self.multiple_projects and name == 'get_active_project_context'
                    and not req.open_project_id):
                raise Failure(LOCAL_ONLY + ' ' + CHOOSE)
            self.bind_choice(session, name, req)
        if (name in WRITES or name == 'analyze_video') and req.project_id != session.handle:
            raise Failure(CONFLICT)
        current, _ = self.request(session, 'check', writing=name in WRITES)
        if not session.project and name != 'get_active_project_context':
            if session.unsupported:
                raise Failure(LOCAL_ONLY)
            raise Failure('Request active project context and approve access in Vidi Studio first.')
        run = session.analysis
        if name in WRITES:
            active = run and run.active
            analysis_id = getattr(req, 'analysis_id', None)
            if active and run.context_offset is not None:
                raise Failure('Read get_analysis_context through the last page before saving the next step.')
            if active and (analysis_id != run.id or name != run.next_tool):
                raise Failure('Analysis in progress. Use get_processing_status and pass analysis_id on the next save, or cancel first.')
            if analysis_id and not active:
                raise Failure('Unknown or finished analysis. Check the saved results before starting again.')
        needed = scopes(name, req) - session.granted
        # Changing a version, restoring an edit or transferring text needs a
        # fresh, destination-specific confirmation even in a single editor.
        confirm_save = name in RESULT_WRITES or (self.multiple_projects or bool(session.library_selected)) and name in WRITES
        if self.multiple_projects or session.library_selected:
            needed.discard('write')
        if confirm_save:
            needed.add('write')
        if needed:
            approved, choice = self.request(session, 'approve', permissions=sorted(needed), tool=name,
                                            operation=assistant_versions.approval(name,req),confirm_save=confirm_save)
            if current != approved:
                raise Failure(CONFLICT)
        session.check()
        folder, identity = current
        def authorize():
            if self.request(session, 'check', writing=True)[0] != current:
                raise Failure(CONFLICT)
            session.check()
            if project.source_type == 'youtube':
                project.source()
            if run and getattr(req, 'analysis_id', None):
                if session.analysis is not run or not run.active:
                    raise Failure('Analysis cancelled.')
                run.verify(project)

        source = session.library_choices[session.library_selected][2] if session.library_selected else 'local'
        if name == 'generate_narration':
            project = Project(self.core, folder, identity, session.handle, processing_source=source)
            if req.project_revision != project.rev or req.language != project.language:
                raise Failure(CONFLICT)
            if not project.p.get('cues'):
                raise Failure('Save audio descriptions before requesting narration.')
            try:
                settings = self.core.provider_policy.speech_settings(self.core.config(), project.p)
                if self.core.narration_engine(settings) not in ('system','windows-core','piper'):
                    raise ValueError
            except ValueError:
                raise Failure('Choose an on-device narration voice in Vidi Studio first.') from None
            job = NarrationJob(project, req, self.storage, self.activity, authorize)
            return self.start_job(session, job).snapshot(), None

        with self.core.project_lock(checked_root(folder)):
            # A cached job must pass the same original-source check as a new
            # request, even if the native window still shows old metadata.
            project = Project(self.core, folder, identity, session.handle, processing_source=source)
            if needed:
                if choice == 'session' and not confirm_save:
                    session.granted.update(needed)
                session.project = current
                if name == 'get_active_project_context' and token:
                    session.library_editing = True
                session.unsupported = False
                self.publish()
            if name == 'analyze_video':
                if req.project_revision != project.rev or req.language != project.language:
                    raise Failure(CONFLICT)
                if run and run.active:
                    self.verify_analysis(session, run, project)
                    return run.snapshot(), None
                video = Video(strategy='segmented', segment_ms=30000, overlap_ms=1000) if project.duration > 30000 else Video()
                media = self.prepare_job(session, project, 'prepare_video_for_analysis', video)
                session.analysis = run = Analysis(project,media.id)
                event('analysis', project=identity, folder=folder, status=run.message, session=session.id, state=run.state)
                return run.snapshot(), None
            if name == 'get_analysis_context':
                if not run or req.job_id != run.id:
                    raise Failure('Unknown analysis for this session.')
                self.verify_analysis(session, run, project)
                return run.context(project, req), None
            if name in ('cancel_processing','get_processing_status'):
                if run and req.job_id == run.id:
                    if name == 'cancel_processing':
                        session.stop_analysis()
                    elif run.active:
                        self.verify_analysis(session, run, project)
                    return run.snapshot(), None
                job = session.jobs.get(req.job_id)
                if job is None:
                    raise Failure('Unknown local job for this session.')
                if name == 'cancel_processing':
                    job.stop()
                elif project.rev != job.project.rev:
                    job.stop()
                    raise Failure(CONFLICT)
                return job.snapshot(), None
            if name == 'get_video_resource':
                for job in list(session.jobs.values()):
                    if req.resource_id in job.files:
                        if project.rev != job.project.rev:
                            job.stop()
                            raise Failure(CONFLICT)
                        item, blob = job.read(req.resource_id)
                        if run and run.active:
                            self.verify_analysis(session, run, project)
                            run.delivered(item['mime_type'])
                        return item, blob
                raise Failure('Unknown or expired media resource.')
            if name in MEDIA:
                job = self.prepare_job(session, project, name, req)
                if run and run.active:
                    run.jobs.add(job.id)
                return job.snapshot(), None
            ordered = run and run.active and name in WRITES
            if ordered:
                self.verify_analysis(session, run, project)
                run.check_save(name, req, project)
            if name in RESULT_WRITES or name in ('list_saved_results','get_saved_result','list_target_languages'):
                result = assistant_versions.apply(project, name, req, authorize)
            else:
                result = project.apply(name, req, authorize, run.sources if ordered else None)
            if name in WRITES:
                if ordered:
                    run.committed(project, result['kind'])
                    session.discard_analysis_media()
                    result['analysis'] = run.status()
                event('saved', project=identity, folder=folder, result_kind=result['kind'], session=session.id, tool=name,
                      status=run.message if ordered else None, state=run.state if ordered else None)
            return result, None

    @staticmethod
    def verify_analysis(session, run, project):
        try:
            if session.analysis is not run:
                raise Failure('Analysis cancelled.')
            run.verify(project)
        except (Failure,OSError):
            session.stop_analysis(failed=True)
            raise Failure(CONFLICT) from None

    def prepare_job(self, session, project, name, req):
        job = Job(project, name, req, self.storage, self.activity)
        return self.existing_job(session, job) or self.start_job(session, job)

    @staticmethod
    def existing_job(session, job):
        return next((prior for prior in list(session.jobs.values())
                     if prior.key == job.key and prior.snapshot()['state'] in ('queued', 'running', 'completed')), None)

    @staticmethod
    def start_job(session, job):
        while len(session.jobs) >= MAX_JOBS:
            old = next((j for j in session.jobs.values() if not j.thread.is_alive()), None)
            if not old:
                raise Failure('Wait for a local job to finish or cancel it.')
            session.jobs.pop(old.id).stop()
        session.jobs[job.id] = job
        session.check()
        job.thread.start()
        return job

    def serve(self, session):
        channel = session.channel
        try:
            ticket = secrets.token_hex(32)
            channel.send(dict(ticket=ticket))
            event('audit', status='Verified local bridge')
            while not self.stopped.is_set():
                packet = channel.receive(MAX_REQUEST)
                if not secrets.compare_digest(packet.get('ticket',''), ticket):
                    event('audit', status='Authentication failed')
                    return
                ticket = secrets.token_hex(32)
                started = time.monotonic()
                name = packet['tool']
                if not isinstance(name, str) or name not in TOOLS:
                    return
                try:
                    result, blob = self.invoke(session, name, packet.get('args'))
                    session.check()
                    channel.send(dict(ticket=ticket, result=result, blob=blob))
                    status = 'Completed'
                except Exception as exc:
                    message = str(exc) if isinstance(exc, Failure) else 'Local request failed. Check the project or retry after processing finishes.'
                    # A denied YouTube operation must never drop a read-only
                    # selection and accidentally re-expose a different editor.
                    if message == LOCAL_ONLY and not session.library_selected:
                        session.release_project(unsupported=True)
                        self.publish()
                    channel.send(dict(ticket=ticket, error=message))
                    status = 'Request rejected'
                if name != 'get_connection_status':
                    event('audit', tool=name, status=status, elapsed=round((time.monotonic()-started)*1000))
        except Exception:
            pass  # EOF, invalid framing or revoked connection. Never log the packet.
        finally:
            self.sessions.pop(session.id, None)
            session.revoke()
            if session.interactive and not self.stopped.is_set():
                event('audit', status='Bridge disconnected')
                self.publish()

    def listen(self):
        while not self.stopped.is_set():
            try:
                channel = self.listener.accept()
                if len(self.sessions) >= MAX_SESSIONS:
                    channel.close()
                    continue
                session = Session(channel)
                self.sessions[session.id] = session
                threading.Thread(target=self.serve, args=(session,), daemon=True).start()
            except Exception:
                if not self.stopped.is_set():
                    event('audit', status='Connection refused')
                    self.stopped.wait(.25)

    def reap(self):
        while not self.stopped.wait(1):
            now = time.monotonic()
            for s in list(self.sessions.values()):
                if now >= s.deadline:
                    self.revoke(s.id)
                    continue
                for job in list(s.jobs.values()):
                    if job.expired(now):
                        job.stop()
                        event('audit', status='Expired temporary media cleared')
            manual = self.manual
            if manual and manual.expired(now):
                manual.stop()
                event('activity', status='Temporary attachment expired', state='cancelled', tool=manual.name)

    def revoke(self, sid=None, clear=False, keep=None, editors_only=False):
        for session in list(self.sessions.values()):
            if editors_only and not session.editor_bound:
                continue
            if session.id == keep or (sid and session.id != sid):
                continue
            if clear:
                session.clear()
            else:
                self.sessions.pop(session.id, None)
                session.revoke()
        if not sid and self.manual:
            self.manual.stop()
            self.manual = None
        event('audit', status='Temporary files cleared' if clear else 'Access revoked')
        self.publish()

    def run(self):
        threading.Thread(target=self.listen, daemon=True).start()
        threading.Thread(target=self.reap, daemon=True).start()
        event('ready')
        try:
            for line in sys.stdin.buffer:
                data = json.loads(line)
                command = data.get('command')
                if command == 'stop':
                    break
                if command == 'editor':
                    self.editor_open = data.get('open') == 'yes'
                    self.multiple_projects = self.editor_open and data.get('multiple', False) is True
                    # Fail closed if a GUI does not attest a local video source.
                    self.local_editor_open = self.editor_open and data.get('has_local') is True
                    self.active_project_supported = self.local_editor_open and data.get('active_local') is True
                    if not self.local_editor_open:
                        for current in list(self.sessions.values()):
                            if current.editor_bound:
                                self.revoke(current.id)
                        if self.manual:
                            self.manual.stop()
                            self.manual = None
                if command == 'prepare':
                    self.manual_copy(data)
                if command in ('revoke', 'revoke_editors', 'clear'):
                    self.revoke(data.get('session'), command == 'clear', data.get('keep'),
                                editors_only=command == 'revoke_editors')
                if (reply := self.pending.get(data.get('reply'))) and not reply.done():
                    reply.set_result(data)
        finally:
            self.stopped.set()
            jobs = [job for s in list(self.sessions.values()) for job in s.jobs.values()]
            if self.manual:
                jobs.append(self.manual)
            self.revoke()
            self.listener.close()
            for job in jobs:
                if job.thread.is_alive():
                    job.thread.join(timeout=2)
            event('stopped')


def main(core, version):
    try:
        Broker(core, version).run()
    except Exception:
        event('failed')
        return 1
    return 0
