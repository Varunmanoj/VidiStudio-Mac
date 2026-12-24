"""Saved Results, language selection and exact-version transfer.

Never accept a path, provider, raw project record, speaker identity, timestamp or
audio reference for a translation. Resolve those from the authorized version.
"""
import copy
import hashlib
import uuid

import language_results as results
import output_languages
import processing_history

from assistant_contract import (CONFLICT, CopyResults, ChooseResult, EditHistory, Failure,
                                TranslateResults, Version)
from assistant_project import public_row, token, revision, summary_parts, summary_text

KINDS = ('transcript', 'summary', 'descriptions')
STACKS = {'transcript': ('transcriptUndoStack', 'transcriptRedoStack'),
          'descriptions': ('undoStack', 'redoStack')}
ACTOR = 'connected-assistant'
UNAVAILABLE = 'That version is unavailable. List saved results again and confirm the language and version.'
MISSING = 'Translate every selected segment exactly once, using only its returned ID and translated text.'


def language(code):
    try:
        return results.language(code)
    except ValueError:
        raise Failure('Choose a supported language from list_target_languages.') from None


def language_options(project, req):
    source = language(req.source_language or project.language)
    names = dict(output_languages.options())
    if req.mode != 'translate':
        names = {'auto':'Auto', **names}
    if req.mode != 'view':
        names.pop(source,None)
    search = req.search.casefold()
    choices = [dict(code=k,name=v) for k,v in names.items() if search in v.casefold() or search == k.casefold()]
    action = 'ask_in_chat' if req.ask_user and choices else 'list'
    message = ('Which language would you like to translate into?' if req.mode == 'translate'
               else 'Which language would you like to copy to?' if req.mode == 'copy'
               else 'Which project language would you like to view?')
    next_offset = None
    if not choices:
        message = 'No matching target. Search again or show all choices.'
    elif req.ask_user:
        if req.offset >= len(choices):
            raise Failure('No more language choices. Start at offset 0 or search by name.')
        # Keep stable numbering across pages. An explicit form request still
        # receives the complete filtered list, with no default selection.
        page = choices[req.offset:req.offset+10]
        end = req.offset + len(page)
        if end < len(choices):
            next_offset = end
        message += '\n' + '\n'.join(f"{n}. {item['name']}" for n,item in enumerate(page,req.offset+1))
        message += '\nReply with a number or a language name, or search by name.'
        if next_offset is not None:
            message += ' Say “more” for the next choices.'
    return dict(**project.version(), source_language=source, choices=choices,
                action=action, message=message, next_offset=next_offset)


def approval(name, req):
    """Only trusted wording and catalog names enter the native confirmation."""
    if name == 'generate_narration':
        return 'Generate missing or changed narration with the on-device voice'
    if name == 'select_project_language':
        action = 'View project language'
    elif isinstance(req, ChooseResult):
        action = 'Keep review draft and select it' if req.keep_draft else 'Select saved version'
    elif isinstance(req, EditHistory):
        action = 'Undo segment edit' if name == 'undo_segment_edit' else 'Redo segment edit'
    elif isinstance(req, CopyResults):
        action = 'Translate and copy' if isinstance(req, TranslateResults) else 'Copy saved results'
    else:
        return None
    names = {'auto':'Auto', **output_languages.options()}
    labels = {'transcript':'Transcript', 'summary':'Summary', 'descriptions':'Audio descriptions'}
    fields = [action]
    if isinstance(req, CopyResults):
        source, target = language(req.language), language(req.target_language)
        if source == target or isinstance(req, TranslateResults) and target == 'auto':
            raise Failure('Choose a different target language. Translation requires a named language.')
        fields += [', '.join(labels[v.kind] for v in req.selections), names[source] + ' → ' + names[target]]
    else:
        if hasattr(req,'kind'):
            fields.append(labels[req.kind])
        fields.append(names[language(req.language)])
    return ' · '.join(fields)


def result_id(project, kind, ident):
    # Session/project-scoped references never disclose a project's internal IDs.
    return uuid.uuid5(uuid.UUID(project.handle),kind + ':' + ident).hex


def metadata(project, record):
    kind, code = record['kind'], record['language']
    data = record['payload']
    rows = data.get(results.PRIMARY[kind])
    current = project.p.get('activeResultIDs',{}).get(code,{}).get(kind)
    undo, redo = STACKS.get(kind, (None,None))
    origin = record.get('origin')
    if origin not in ('ai','ai_modified','imported','imported_modified','manual','mixed'):
        origin = 'unknown'
    return dict(result_id=result_id(project,kind,record['id']), kind=kind, language=code,
                version=record['version'], state=record['state'], active=current == record['id'] and record['state']=='saved',
                count=int(bool(rows)) if kind=='summary' else len(rows or []), origin=origin,
                assistant_generated=bool(record.get('assistantGenerated')),
                can_undo=bool(data.get(undo)), can_redo=bool(data.get(redo)),
                sources={k:result_id(project,k,v) for k,v in record.get('sourceResultIDs',{}).items()
                         if k in KINDS and isinstance(v,str)})


def find(project, request, code=None, *, drafts=False):
    rows = [r for r in project.p['languageResults'] if r['kind'] == request.kind
            and (code is None or r['language']==code)
            and (r['state']=='saved' or drafts and r['state']=='draft')
            and result_id(project,r['kind'],r['id'])==request.result_id]
    if len(rows) != 1:
        raise Failure(UNAVAILABLE)
    return rows[0]


def saved_languages(project, kind=None, code=None):
    """Match catalog order across all pages. Drafts are never implicit read choices."""
    available = {}
    for record in project.p['languageResults']:
        category, task = record['language'], record['kind']
        if record['state'] != 'saved' or task not in KINDS:
            continue
        if (kind and task != kind) or (code and category != code):
            continue
        if record['payload'].get(results.PRIMARY[task]):
            available.setdefault(category, set()).add(task)
    names = {'auto':'Auto', **output_languages.options()}
    return [dict(code=key, name=names.get(key, key), kinds=[k for k in KINDS if k in available[key]])
            for key in sorted(available, key=lambda k: (k != project.language, k))]


def read(project, name, req):
    if isinstance(req,Version) and (req.project_id != project.handle or req.project_revision != project.rev):
        raise Failure(CONFLICT)
    if name=='list_target_languages':
        return language_options(project,req)
    if name=='list_saved_results':
        code = language(req.language) if req.language else None
        records = [r for r in project.p['languageResults'] if r['kind'] in KINDS and r['state'] in ('saved','draft')
                   and (not req.kind or r['kind']==req.kind) and (not code or r['language']==code)]
        records.sort(key=lambda r:(r['language']!=project.language, r['language'], KINDS.index(r['kind']), -r['version']))
        stop = req.offset + req.limit
        return dict(**project.version(), language=project.language,
                    saved_languages=saved_languages(project, req.kind, code),
                    results=[metadata(project,v) for v in records[req.offset:stop]], total=len(records),
                    next_offset=stop if stop < len(records) else None)
    record = find(project,req,drafts=True)
    data = record['payload']
    summary, chapters, rows = None, [], []
    if req.kind=='summary':
        summary, chapters = summary_parts(record)
    else:
        rows = data.get(results.PRIMARY[req.kind],[])
    stop = req.offset + req.limit
    return dict(**project.version(),result=metadata(project,record), summary=summary, chapters=chapters,
                segments=[public_row(req.kind,row) for row in rows[req.offset:stop]],
                next_offset=stop if stop < len(rows) else None)


def move_history(project, req, redo):
    p = project.p
    record = find(project, req, language(req.language))
    if project.language != req.language or not metadata(project,record)['active']:
        raise Failure('Select the saved result in the current project language before undo or redo.')
    work = copy.deepcopy(p)
    try:
        if req.kind == 'transcript':
            project.core.restore_transcript(work,redo=redo)
        else:
            source, dest = STACKS['descriptions'][::(-1 if redo else 1)]
            if not work.get(source):
                raise ValueError
            restored = project.core.validate_cues(work[source].pop(),work['duration'],work.get('transcript',[]))
            work.setdefault(dest,[]).append(work['cues'])
            work[dest] = work[dest][-50:]
            work['cues'] = restored
            project.core.import_assets.audit_timing(work)
    except ValueError:
        raise Failure('No compatible edit in that direction. Check history, dialogue and timing.') from None
    new = results.record(p,req.kind,req.language,results.payload(work,req.kind))
    new['sourceResultIDs'] = {**record.get('sourceResultIDs',{}),req.kind:record['id']}
    for field in ('aiProcessing','processingSteps','processing','previousAIProcessing','processingHistoryVersion',
                  'inferredAIProcessing','sourceProcessing','assistantGenerated'):
        if field in record:
            new[field] = copy.deepcopy(record[field])
    processing_history.restore(new)
    p['languageResults'].append(new)
    p['activeResultIDs'][req.language][req.kind]=new['id']
    results.project(p)
    return [new]

def transfer(project, req):
    translating = isinstance(req,TranslateResults)
    p=project.p
    language(req.language)
    language(req.target_language)
    selected = {item.kind:item for item in req.selections}
    if len(selected)!=len(req.selections):
        raise Failure('Choose one saved version per content type.')
    records = {k:find(project,v,req.language) for k,v in selected.items()}
    segment_ids = {}
    for kind, item in selected.items():
        if item.segment_ids is None:
            continue
        if kind=='summary':
            raise Failure('Copy the complete summary. It has no selectable segments.')
        ids = item.segment_ids
        rows = records[kind]['payload'].get(results.PRIMARY[kind],[])
        lookup = {token(kind,row):row['id'] for row in rows}
        if len(set(ids))!=len(ids) or len(lookup)!=len(rows) or not set(ids)<=set(lookup):
            raise Failure('Choose unique segment IDs from the specified saved version.')
        segment_ids[kind] = [lookup[key] for key in ids]
    chapters = []
    def translate(sources,source,target):
        for kind,record,data in sources:
            item=selected[kind]
            if kind=='summary':
                _,original=summary_parts(record)
                if not item.summary or item.translations is not None or len(item.chapters)!=len(original):
                    raise Failure('Supply the complete translated overview and every chapter title and text in order.')
                chapters.extend({**old, **new.model_dump()} for old,new in zip(original,item.chapters))
                data['summary']=summary_text(item.summary,chapters)
            else:
                rows=data[results.PRIMARY[kind]]
                texts={t.id:t.text for t in item.translations or []}
                if (item.summary or item.chapters or len(texts)!=len(item.translations or [])
                        or len(rows)!=len(texts) or set(texts)!={token(kind,r) for r in rows}):
                    raise Failure(MISSING)
                for row in rows:
                    row['text']=texts[token(kind,row)]
                    # Original word-level times and narration cannot be applied to new words.
                    for field in list(row):
                        if field.startswith('audio') or field in ('words','wordTimestamps','processing'):
                            row.pop(field,None)
                    row.update(origin='ai',aiOriginalText=row['text'])
        results.finish_translation(sources)

    try:
        made = results.copy_results(p, dict(sourceLanguage=req.language, targetLanguage=req.target_language,
            kinds=list(selected), resultIDs={k:r['id'] for k,r in records.items()}, segmentIDs=segment_ids),
            translator=translate if translating else None,
            translation_actor=processing_history.evidence(ACTOR) if translating else None)
    except ValueError:
        raise Failure('Choose nonempty saved versions and a different supported target language.') from None
    created=[results.find(p,i,saved_only=True) for i in made]
    for new in created:
        old=records[new['kind']]
        if translating or old.get('assistantGenerated'):
            new['assistantGenerated']=True
        if new['kind']=='summary':
            parts=chapters if translating else summary_parts(old)[1]
            if parts:
                new['assistantChapters']=copy.deepcopy(parts)
                new['assistantTextHash']=hashlib.sha256(new['payload']['summary'].encode()).hexdigest()
    return created


def apply(project, name, req, authorize):
    if name in ('list_saved_results','get_saved_result','list_target_languages'):
        return read(project,name,req)
    if project.read_only:
        raise Failure('Select a project with local video using get_active_project_context and its library_project_id before changing a saved result.')
    if req.project_id != project.handle or req.project_revision != project.rev:
        raise Failure(CONFLICT)
    code=language(req.language)
    p=project.p
    if name=='select_project_language':
        p['selectedLanguage']=code
        results.project(p)
        records=[r for k in KINDS if (r:=results.active(p,k))]
        message='Project language selected. Existing versions retained.'
    elif isinstance(req,ChooseResult):
        record=find(project,req,code,drafts=True)
        if (record['state']=='draft') != req.keep_draft:
            raise Failure('Keeping a review draft needs explicit approval. Check the selected version.')
        record['state']='saved'
        p['selectedLanguage']=code
        p['activeResultIDs'].setdefault(code,{})[req.kind]=record['id']
        results.project(p)
        records=[record]
        message='Version selected. Other versions retained.'
    elif isinstance(req,EditHistory):
        records=move_history(project,req,redo=name=='redo_segment_edit')
        message='Edit restored in a new version. Earlier versions retained.'
    elif isinstance(req,CopyResults):
        records=transfer(project,req)
        code=req.target_language
        message=('Translated and copied' if isinstance(req,TranslateResults) else 'Copied') + ' to new versions. The current view is unchanged.'
    else:
        raise Failure('Unsupported saved result operation.')
    # Return exactly what will be committed, in a single project transaction.
    output=[metadata(project,r) for r in records]
    authorize()
    project.unchanged()
    project.core.save(project.root,p)
    project.rev=revision(project.path)
    return dict(**project.version(),kind=getattr(req,'kind','results'),language=code,results=output,
                count=len(records),message=message,warnings=[])
