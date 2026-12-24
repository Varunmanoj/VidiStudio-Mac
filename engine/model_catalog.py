"""Public model metadata. No credentials, settings, media or user-supplied URLs."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from functools import lru_cache
import re
import time

import httpx


@contextmanager
def public_cards(origin):
    deadline = time.monotonic() + 12
    with httpx.Client(base_url=origin, trust_env=False, headers={'Accept': 'text/markdown'},
                      follow_redirects=False, timeout=5) as public:
        def read_card(path):
            if time.monotonic() >= deadline:
                return ''
            try:
                with public.stream('GET', path) as response:
                    if response.status_code != 200:
                        return ''
                    data = bytearray()
                    for chunk in response.iter_bytes():
                        data.extend(chunk)
                        if len(data) > 256_000 or time.monotonic() >= deadline:
                            return ''
                    return data.decode('utf-8', errors='replace')
            except httpx.HTTPError:
                return ''

        yield read_card


def gemini_capability(name, card):
    # Require an exact published model and explicit input/output types.
    code = re.search(r'Model code\s*</th>\s*<th>\s*\x60([^\x60]+)\x60', card)
    types = re.search(r'\*\*Inputs\*\*\s*([^\n]+)\s*\*\*Output\*\*\s*([^\n]+)', card)
    if not code or code[1] != name or not types:
        return None
    inputs = set(re.findall('[a-z]+', types[1].lower()))
    output = types[2].strip().lower()
    if output == 'text' and inputs >= {'text', 'image', 'video', 'audio'}:
        return 'multimodal'
    if 'transcribe' in name and 'audio' in inputs and output.startswith('text'):
        return 'transcription'
    if name.endswith('-tts') and 'text' in inputs and output == 'audio':
        return 'narration'
    return None


def discover_gemini_models(available):
    """Intersect key-listed IDs with active models and their documented capabilities."""
    if not available:
        return {}
    with public_cards('https://aistudio.google.com/docs/') as read_card:
        # Only construct URLs from public IDs, never from private model listings.
        active = set()
        catalog = read_card('deprecations') or read_card('deprecations')
        for row in re.findall(r'<tr>(.*?)</tr>', catalog, re.S):
            cells = re.findall(r'<t[dh][^>]*>(.*?)</t[dh]>', row, re.S)
            if len(cells) < 3 or cells[2].strip() != 'No shutdown date announced':
                continue
            name = cells[0].strip().strip('\x60')
            if (name in available and re.fullmatch(r'gemini-[a-z0-9][a-z0-9.-]{0,85}', name)
                    and not {'preview', 'exp', 'live', 'omni', 'image', 'embedding'}.intersection(name.split('-'))):
                active.add(name)

        def inspect(name):
            return name, gemini_capability(name, read_card('models/' + name))

        with ThreadPoolExecutor(max_workers=4) as pool:
            return {name: kind for name, kind in pool.map(inspect, sorted(active)) if kind}


@lru_cache(maxsize=16)
def verified_gemini_capability(name):
    return discover_gemini_models({name}).get(name)


OPENAI_DOCS = 'https://developers.openai.com/api/docs/'


def openai_input_record(model, card):
    """Read only typed declarations on the matching public model card."""
    if not re.search(r'^Model ID: \x60' + re.escape(model) + r'\x60[ \t]*$', card, re.M):
        return None
    sections = {section.partition('\n')[0].strip(): section.partition('\n')[2]
                for section in re.split(r'^## ', card, flags=re.M)}
    match = re.search(r'^- Input modalities: ([a-z, ]+)$', sections.get('Model details', ''), re.M)
    if not match:
        return None
    inputs = {part.strip() for part in match[1].split(',')}
    if not inputs or not inputs <= {'text', 'audio', 'image', 'video'}:
        return None
    tools = sections.get('Supported tools', '').splitlines()
    endpoints = sections.get('Endpoints', '').splitlines()
    return dict(model_id=model, audio_input='audio' in inputs, video_input='video' in inputs,
                video_read='- video_read' in tools,
                live_video='video' in inputs and '| Live | \x60v1/live/sessions\x60 | Supported |' in endpoints,
                source=OPENAI_DOCS + 'models/' + model)


def openai_input_catalog():
    """No caller-provided URL, credentials, account model inventory or project data."""
    from datetime import datetime, timezone
    with public_cards(OPENAI_DOCS) as read:
        index = read('models.md')
        names = dict.fromkeys(re.findall(r'^\- \[[^\]\n]+\]\(/api/docs/models/([a-z0-9][a-z0-9.-]{0,94})\.md\)', index, re.M))
        if not names or len(names) > 160:
            return None

        def inspect(name):
            return openai_input_record(name, read('models/' + name + '.md'))

        with ThreadPoolExecutor(max_workers=5) as pool:
            cards = dict(zip(names, pool.map(inspect, names)))
    verified = [card for card in cards.values() if card]
    if not verified:
        return None
    return dict(source=OPENAI_DOCS + 'models', checked_at=datetime.now(timezone.utc).isoformat(timespec='seconds'),
                verified_count=len(verified), unverified=[name for name, card in cards.items() if not card],
                models=verified)
