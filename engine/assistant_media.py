"""Bounded, cancellable FFmpeg work. Job paths are never MCP arguments."""
import base64
import json
import math
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import threading
import time

from assistant_contract import Failure, Video, Frames, Frame
from assistant_project import interval, milliseconds, linked, revision, checked_root
import parity
import process_control

MAX_BLOB = 4_000_000
CAPACITY = threading.BoundedSemaphore(2)
MIMES = {'.mp4':'video/mp4', '.webm':'video/webm', '.jpg':'image/jpeg', '.wav':'audio/wav'}
LOCAL_FORMATS = 'mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,avi,asf,flv,mpeg,mpegts,ogg,dv,mxf'


def fingerprint(path):
    st = path.stat()
    return st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns


class Job:
    def __init__(self, project, name, request, directory, notify, manual=False):
        self.project, self.name, self.request = project, name, request
        self.id = secrets.token_hex(16)
        self.folder = directory / self.id
        self.cancelled = threading.Event()
        self.manual, self.notify = manual, notify
        self.source = self.source_path()
        self.stamp = fingerprint(self.source)
        self.key = name, request.model_dump_json(), project.rev, self.stamp
        self.files = {}
        self.last_used = time.monotonic()
        self.owned = False
        self.result = dict(job_id=self.id, state='queued', progress=0, resources=[], boundaries_ms=[],
                           message='Preparing local media.')
        self.thread = threading.Thread(target=self.run, daemon=True)

    def source_path(self):
        return self.project.source()

    def check(self):
        if self.cancelled.is_set():
            raise Failure('Cancelled.')
        self.project.unchanged()
        if self.source_path() != self.source or fingerprint(self.source) != self.stamp:
            raise Failure('Source video changed. Prepare the media again.')

    def stop(self):
        self.cancelled.set()
        if not self.thread.is_alive() or self.result['state'] == 'completed':
            self.cleanup()

    def expired(self, now):
        return (not self.cancelled.is_set() and self.result['state'] == 'completed'
                and now-self.last_used >= (1800 if self.manual else 300))

    def cleanup(self):
        # Only our private per-job folder, never the source or project tree.
        if self.owned and not linked(self.folder) and not linked(self.folder.parent):
            shutil.rmtree(self.folder, ignore_errors=True)
        self.files.clear()

    def snapshot(self):
        if self.cancelled.is_set():
            return dict(job_id=self.id, state='cancelled', progress=0, message='Cancelled.', resources=[], boundaries_ms=[])
        result = self.result.copy()
        if result['state'] != 'completed':
            result.pop('attachment', None)
        return result

    def run(self):
        while not CAPACITY.acquire(timeout=.1):
            if self.cancelled.is_set():
                return
        try:
            self.check()
            self.folder.mkdir(mode=0o700)
            self.owned = True
            (self.folder / ".vidistudio-media").touch()
            self.result.update(state='running', progress=1)
            self.notify(self)
            self.prepare()
            self.check()
            if not self.manual and any(r['size'] > MAX_BLOB for r in self.result['resources']):
                raise Failure('Too large for MCP. Use a shorter clip or Prepare Video for ChatGPT.')
            self.last_used = time.monotonic()
            message = ('MP4 ready. Attach the selected file from Finder or File Explorer.'
                       if 'attachment' in self.result else 'Preparation completed.')
            self.result.update(state='completed', progress=100, message=message)
        except Exception as exc:
            self.result.pop('attachment', None)
            self.result.update(state='failed', resources=[], boundaries_ms=[],
                               message=str(exc) if isinstance(exc, Failure) else 'Cannot read this media. Check the file and try a shorter range.')
        finally:
            CAPACITY.release()
            if self.cancelled.is_set() or self.result['state'] != 'completed':
                self.cleanup()
            self.notify(self)

    def add(self, path, start, end):
        if not path.is_file() or path.stat().st_size == 0:
            raise Failure('No media found at this timestamp. Try a different range.')
        rid = secrets.token_hex(16)
        item = dict(resource_id=rid, uri='vidistudio://media/'+rid, mime_type=MIMES[path.suffix.lower()],
                    start_ms=start, end_ms=end, size=path.stat().st_size)
        self.files[rid] = (path, item)
        self.result['resources'] = [*self.result['resources'], item]

    def read(self, rid):
        self.check()
        if self.manual or self.result['state'] != 'completed' or rid not in self.files:
            raise Failure('Unknown or expired media resource.')
        path, info = self.files[rid]
        if linked(path) or linked(path.parent) or not path.is_file() or path.stat().st_size > MAX_BLOB:
            raise Failure('Prepare a smaller resource.')
        with path.open('rb') as stream:
            data = stream.read(MAX_BLOB + 1)
        self.check()
        if len(data) != info['size']:
            raise Failure('Media changed. Prepare it again.')
        self.last_used = time.monotonic()
        return info, base64.b64encode(data).decode('ascii')

    def ffmpeg(self, start, length, args, scene=False, whole=False):
        timing = [] if whole else ['-ss', str(start/1000), '-t', str(length/1000)]
        cmd = [self.project.core.tool('ffmpeg'), '-nostdin', '-v', 'error', '-threads', '2',
               '-protocol_whitelist', 'file', '-format_whitelist', LOCAL_FORMATS,
               *timing, '-i', str(self.source),
               '-map_metadata', '-1', '-map_chapters', '-1', '-threads', '2', *args]
        return self.run_tool(cmd, deadline_seconds=min(900, max(60, length/500)) if whole else max(60, length/500),
                             capture=scene)

    def run_tool(self, cmd, deadline_seconds, capture=False):
        self.check()
        child = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE if capture else subprocess.DEVNULL,
                                 stderr=subprocess.DEVNULL, env=process_control.child_environment(),
                                 start_new_session=os.name != 'nt', creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
        try:
            deadline = time.monotonic() + deadline_seconds
            while True:
                if self.cancelled.is_set() or time.monotonic() > deadline:
                    raise Failure('Preparation stopped. Try a shorter clip.')
                try:
                    output, _ = child.communicate(timeout=.15)
                    break
                except subprocess.TimeoutExpired:
                    pass
            if child.returncode:
                raise Failure('Unsupported or unreadable media. Check the source and requested track.')
            return output
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()

    def scenes(self, start, end):
        if end-start > 600000:
            raise Failure('Request up to ten minutes of scene changes at a time.')
        raw = self.ffmpeg(start, end-start, ['-an', '-vf',
            "fps=4,scale=320:-2,select='gt(scene,0.28)',metadata=mode=print:key=lavfi.scene_score:file=-",
            '-f', 'null', '-'], scene=True)
        return [start + milliseconds(t) for t in re.findall(rb'pts_time:([0-9.]+)', raw)]

    def prepare(self):
        req = self.request
        duration = self.project.duration
        start = req.timestamp_ms if isinstance(req, Frame) else req.start_ms
        end = getattr(req, 'end_ms', None)
        end = duration if end is None else end
        interval(start, end, duration)
        length = end - start
        limit = req.target_mb * 1_000_000 if isinstance(req, Video) else MAX_BLOB
        if not self.manual:
            limit = min(limit, MAX_BLOB)
        # A bounded original or a short local clip can be far smaller than the
        # requested attachment ceiling. Reserve only what the job could write.
        space = limit
        if (isinstance(req, Video) and req.strategy in ('auto','original') and
                not start and end == duration and self.source.suffix.lower() in ('.mp4','.webm')
                and self.stamp[2] <= limit):
            space = self.stamp[2] if self.manual else 0
        if shutil.disk_usage(self.folder).free < space + 32_000_000:
            raise Failure('Free disk space before preparing media.')
        if self.name == 'get_scene_boundaries':
            self.result['boundaries_ms'] = self.scenes(start, end)
        elif self.name == 'extract_audio_segment':
            if length > 120000:
                raise Failure('Request at most two minutes of audio at a time.')
            path = self.folder/'speech.wav'
            self.ffmpeg(start, length, ['-map', '0:a:0', '-vn', '-ac', '1', '-ar', '16000', '-c:a', 'pcm_s16le', str(path)])
            self.add(path, start, end)
        elif isinstance(req, (Frame, Frames)):
            self.frames(start, end)
        else:
            self.video(start, end, limit)

    def frames(self, start, end):
        req = self.request
        if isinstance(req, Frame):
            times = [req.timestamp_ms]
        elif req.timestamps_ms or req.sampling == 'timestamps':
            times = sorted(set(req.timestamps_ms))
        elif req.sampling == 'interval':
            times = list(range(start, end, req.interval_ms)[:req.count])
        elif req.sampling == 'gaps':
            gaps = parity.dialogue_free_ranges(self.project.p, self.project.p['duration'])
            times = [milliseconds((r['start']+r['end'])/2) for r in gaps]
            times = [t for t in times if start <= t < end][:req.count]
        else:
            cuts = self.scenes(start, end) if end-start <= 600000 or req.sampling == 'scene' else []
            times = [start, *cuts]
            if req.sampling == 'adaptive' and len(times) < req.count:
                times = sorted(set(times + [start+(end-start)*i//req.count for i in range(req.count)]))
            if len(times) > req.count:
                times = [times[i*len(times)//req.count] for i in range(req.count)]
        if not times or any(t < start or t >= end for t in times):
            raise Failure('Choose valid frame times or another sampling interval.')
        for i, timestamp in enumerate(times):
            path = self.folder/f'{i}.jpg'
            self.ffmpeg(timestamp, max(end-timestamp, 1000), ['-map', '0:V:0', '-an', '-frames:v', '1',
                '-vf', f"scale='min(iw,{req.width})':'min(ih,1920)':force_original_aspect_ratio=decrease",
                '-q:v', '3', str(path)])
            self.add(path, timestamp, timestamp)
            self.result['progress'] = (i+1)*98//len(times)

    def video(self, start, end, limit):
        req, source = self.request, self.source
        strategy = getattr(req, 'strategy', 'optimized')
        if (strategy in ('auto','original') and not start and end == self.project.duration and
                source.suffix.lower() in ('.webm','.mp4') and source.stat().st_size <= limit):
            # Validate the original too. A video suffix alone is insufficient.
            self.ffmpeg(0, min(3000, end), ['-map','0:V:0','-an','-frames:v','1','-f','null','-'])
            self.check()
            if self.manual:
                path = self.folder/('VidiStudio'+source.suffix.lower())
                with source.open('rb') as inp, path.open('xb') as out:
                    while part := inp.read(1024*1024):
                        self.check()
                        out.write(part)
                source = path
            self.add(source, start, end)
            return
        if strategy == 'original':
            raise Failure('The original does not fit. Use an optimized clip or a manual attachment.')
        if strategy == 'segmented' and end-start > req.segment_ms:
            if req.overlap_ms >= req.segment_ms//2:
                raise Failure('Use less than half a segment of overlap.')
            end = start + req.segment_ms
            if req.scene_aware:
                cuts = self.scenes(start, end)
                end = max([t for t in cuts if t-start > req.segment_ms*.7], default=end)
            self.result['next_start_ms'] = end - req.overlap_ms
        length = end-start
        rate = min(3_000_000, int(limit * 6400 / length))
        if rate < 150000:
            raise Failure('Video too long for this size. Prepare shorter segments.')
        path = self.folder/'VidiStudio.mp4'
        video = rate - 64000
        width = 1280 if video > 600000 else 640
        self.ffmpeg(start, length, ['-map', '0:V:0', '-map', '0:a:0?', '-vf',
            f"scale='min(iw,{width})':'min(ih,{width})':force_original_aspect_ratio=decrease:force_divisible_by=2",
            '-c:v', 'libx264', '-preset', 'veryfast', '-pix_fmt', 'yuv420p', '-crf', '24',
            '-maxrate', str(video), '-bufsize', str(min(video*2, limit)), '-c:a', 'aac',
            '-ac', '2', '-b:a', '64000', '-movflags', '+faststart', str(path)])
        if path.stat().st_size > limit:
            raise Failure('Copy exceeds the size target. Prepare shorter segments.')
        self.add(path, start, end)


class NarrationJob(Job):
    """Run the desktop changed-only voice workflow. No speech or paths cross MCP."""
    def __init__(self, project, request, directory, notify, authorize):
        super().__init__(project, 'generate_narration', request, directory, notify)
        self.authorize = authorize
        self.result['message'] = 'Preparing on-device narration.'
        self.generated = self.failures = 0

    def before_segment(self):
        try:
            self.check()
            self.authorize()
        except Exception:
            raise process_control.ProcessingCancelled('Narration stopped.') from None

    def saved(self):
        self.project.rev = revision(self.project.path)

    def report(self, message, **fields):
        if 'progress' in fields:
            self.result['progress'] = min(99, round(fields['progress'] * 100))
        if 'narrationGenerated' in fields:
            self.generated = fields['narrationGenerated']
            self.failures = len(fields.get('narrationFailures', []))

    def run(self):
        p = self.project
        try:
            with p.core.project_lock(checked_root(p.root)):
                self.before_segment()
                self.result.update(state='running', message='Generating on-device narration.')
                self.notify(self)
                p.core.synthesize(p.root, p.p, changed=True, assistant=self)
                self.result.update(state='failed' if self.failures else 'completed', progress=100,
                    message=f'Generated {self.generated} narration segments. {self.failures} need attention.')
        except Exception:
            self.result.update(state='failed', message='Narration stopped. Check the project, timing and on-device voice in Vidi Studio.')
        finally:
            self.last_used = time.monotonic()
            self.notify(self)


class AttachmentJob(Job):
    """A full local attachment with no MCP media resource or project write."""

    def __init__(self, project, request, directory, notify):
        super().__init__(project, 'compress_video_for_attachment', request, directory, notify, manual=True)
        self.output = self.folder / f'VidiStudio-{request.target_mb}MB.mp4'

    def source_path(self):
        return self.project.attachment_source()

    def probe(self, path):
        cmd = [self.project.core.tool('ffprobe'), '-v', 'error', '-protocol_whitelist', 'file',
               '-format_whitelist', LOCAL_FORMATS, '-show_entries',
               'format=duration:stream=codec_type,codec_name,pix_fmt:stream_disposition=attached_pic',
               '-of', 'json', str(path)]
        try:
            info = json.loads(self.run_tool(cmd, 30, capture=True))
            duration = float(info['format']['duration'])
            if not math.isfinite(duration) or duration <= 0:
                raise ValueError
            video = next(s for s in info['streams'] if s['codec_type'] == 'video'
                         and not s.get('disposition', {}).get('attached_pic'))
            audio = [s for s in info['streams'] if s['codec_type'] == 'audio']
            return duration, video, audio
        except (KeyError, ValueError, TypeError, StopIteration) as exc:
            raise Failure('Choose a readable local video with a video track and a known duration.') from exc

    def prepare(self):
        duration, _, audio = self.probe(self.source)
        length = milliseconds(duration)
        if length < 1:
            raise Failure('The local video is too short.')
        limit = self.request.target_mb * 1_000_000
        if shutil.disk_usage(self.folder).free < limit + 32_000_000:
            raise Failure('Free disk space before preparing the attachment.')
        maps = ['-map', '0:V:0', '-map', '0:a?']
        mux = ['-movflags', '+faststart', str(self.output)]
        self.encode(length, len(audio), limit, mux, maps)
        size = self.output.stat().st_size
        actual_duration, _, actual_audio = self.probe(self.output)
        if not 0 < size <= limit or abs(actual_duration - duration) > .25 or len(actual_audio) != len(audio):
            raise Failure('Could not verify a complete attachment within the size limit.')
        self.result['attachment'] = dict(filename=self.output.name, mime_type='video/mp4',
                                         size=size, original_size=self.stamp[2], limit_bytes=limit,
                                         duration_ms=milliseconds(actual_duration))

    def encode(self, length, audio_tracks, limit, mux, maps):
        # Reserve room for audio and MP4 overhead. Check the actual file after
        # each encode since even two-pass bitrate targeting is approximate.
        total_rate = int(limit * 7600 / length)
        audio_rate = max(32000, min(128000, total_rate // (4 * max(1, audio_tracks))))
        video_rate = min(20_000_000, total_rate - audio_tracks * audio_rate)
        passlog = str(self.folder / 'video-pass')
        for attempt in range(3):
            if video_rate < 64000:
                break
            edge = 1920 if video_rate >= 2_000_000 else 1280 if video_rate >= 600_000 else 640 if video_rate >= 200_000 else 320
            codec = ['-vf', f"scale='min(iw,{edge})':'min(ih,{edge})':force_original_aspect_ratio=decrease:force_divisible_by=2",
                     '-c:v', 'libx264', '-preset', 'veryfast', '-pix_fmt', 'yuv420p',
                     '-b:v', str(video_rate), '-passlogfile', passlog]
            self.output.unlink(missing_ok=True)
            self.ffmpeg(0, length, ['-map', '0:V:0', *codec, '-pass', '1', '-an', '-f', 'null', '-'], whole=True)
            self.result['progress'] = 22 + 24 * attempt
            self.ffmpeg(0, length, [*maps, *codec, '-pass', '2', '-c:a', 'aac',
                                    '-b:a', str(audio_rate), '-fs', str(limit + 8_000_000), *mux], whole=True)
            size = self.output.stat().st_size
            if 0 < size <= limit:
                for log in self.folder.glob('video-pass*'):
                    log.unlink()
                return
            video_rate = int(video_rate * min(.85, .9 * limit / max(size, 1)))
        raise Failure('This full video cannot fit the chosen limit. Choose 500 MB or shorten the source.')
