"""One approved, in-memory Analyze This Video workflow per local client session.

The assistant inspects the supplied media. Only a committed project result advances
the workflow. Neither an elapsed timer nor the assistant can declare a stage saved.
"""
import secrets

from assistant_contract import CONFLICT, Failure, Page
from assistant_media import fingerprint

STEPS = ('transcript', 'summary', 'descriptions')
MESSAGES = (
    'Step 1 of 3. Transcribing the video.',
    'Transcript saved. Step 2 of 3. Writing the summary.',
    'Summary saved. Step 3 of 3. Writing audio descriptions.',
    'All 3 saved. Transcript, summary and audio descriptions.',
)


class Analysis:
    def __init__(self, project, media_id):
        self.id = secrets.token_hex(16)
        self.handle, self.revision = project.handle, project.rev
        self.language, self.identity = project.language, project.identity
        self.source = project.source()
        self.stamp = fingerprint(self.source)
        self.media_id = media_id
        self.jobs = {media_id}
        self.sources = {}
        self.context_offset = None
        self.state = 'running'
        self.message = MESSAGES[0]
        self.visual = self.sound = False

    @property
    def active(self):
        return self.state == 'running'

    @property
    def next_tool(self):
        if self.active and self.context_offset is not None:
            return 'get_analysis_context'
        return 'save_generated_' + STEPS[len(self.sources)] if self.active else None

    def verify(self, project):
        if (self.handle != project.handle or self.revision != project.rev or self.language != project.language
                or self.identity != project.identity or self.source != project.source()
                or fingerprint(self.source) != self.stamp):
            raise Failure(CONFLICT)

        current = project.p.get('activeResultIDs', {}).get(self.language, {})
        if any(current.get(k) != v for k, v in self.sources.items()):
            raise Failure(CONFLICT)

    def context(self, project, req):
        if not self.active or not self.sources:
            raise Failure('Read analysis context between saved stages of a running analysis.')
        # The project lock, revision, language and recorded active result IDs
        # bind every page to the exact versions produced by this run.
        self.verify(project)
        if self.context_offset is not None and req.offset > self.context_offset:
            raise Failure('Read the next context page first. Check analysis.context_offset.')
        page = Page(offset=req.offset, limit=req.limit)
        speech = project.read('get_transcript',page)
        summary = gaps = None
        if 'summary' in self.sources:
            if req.offset == 0:
                summary = project.read('get_existing_summary',page)
            gaps = project.read('get_dialogue_gaps',page)
        total = max(speech['total'],gaps['total'] if gaps else 0)
        if req.offset and req.offset >= total:
            raise Failure('Context offset is outside the saved result.')
        if self.context_offset is not None:
            end = max(self.context_offset,req.offset + req.limit)
            self.context_offset = end if end < total else None
        return dict(analysis=self.status(),duration_ms=project.duration,transcript=speech,summary=summary,dialogue_gaps=gaps)

    def delivered(self, mime):
        # Delivery is a prerequisite. The skill must still verify the model can
        # actually inspect each track, and must never infer speech from visuals.
        self.visual |= mime.startswith(('video/', 'image/'))
        self.sound |= mime.startswith(('video/', 'audio/'))

    def check_save(self, name, req, project):
        if not self.active or getattr(req,'analysis_id',None) != self.id or name != self.next_tool:
            raise Failure('Use the active analysis ID and the next save from get_processing_status, or cancel the analysis first.')
        self.verify(project)
        if req.language != self.language:
            raise Failure('Keep the project language for all three stages. Translate separately after analysis.')
        if not self.sources and project.p.get('hasAudio', True) and not self.sound:
            raise Failure('Retrieve and inspect the speech track or a clip with audio before saving the transcript.')
        if (self.sources or not project.p.get('hasAudio', True)) and not self.visual:
            raise Failure('Retrieve and inspect the video or its frames before saving visual results.')

    def committed(self, project, kind):
        self.revision = project.rev
        self.sources[kind] = project.p['activeResultIDs'][self.language][kind]
        self.media_id = None
        if len(self.sources) == len(STEPS):
            self.state = 'completed'
        else:
            self.context_offset = 0
        self.message = MESSAGES[len(self.sources)]

    def stop(self, failed=False):
        if self.active:
            self.state = 'failed' if failed else 'cancelled'
            self.message = ('Analysis stopped.' if failed else 'Analysis cancelled.') + f' {len(self.sources)} of 3 saved.'
            self.media_id = None
            self.context_offset = None

    def status(self):
        stage = STEPS[len(self.sources)] if self.active else ('complete' if self.state == 'completed' else 'stopped')
        return dict(job_id=self.id, state=self.state, project_id=self.handle, project_revision=self.revision,
                    stage=stage, completed=list(self.sources), total=len(STEPS), next_tool=self.next_tool,
                    media_job_id=self.media_id, context_offset=self.context_offset, message=self.message)

    def snapshot(self):
        return dict(job_id=self.id, state=self.state, progress=100*len(self.sources)//len(STEPS),
                    resources=[], boundaries_ms=[], message=self.message, analysis=self.status())
