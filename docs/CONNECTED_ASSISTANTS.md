# Vidi Studio and connected AI assistants

Implementation and local test guide for Vidi Studio 1.0.582, Mac build 582, Windows package 1.0.582.0 and plugin 1.5.0. Checked 24 December 2026.

## ChatGPT Desktop setup

The **Desktop only** plugin connects ChatGPT Desktop to Vidi Studio on the same Mac or Windows PC. For the tool table and editing without opening an editor, use Vidi Studio 1.0.582 or later with plugin 1.5.0 or later and a workspace that allows local plugins. The local tools are available in eligible desktop conversations. ChatGPT web and mobile cannot use those tools.

### Install through Vidi Studio Settings

1. Open **Settings → Connected AI Assistants**. You can also use **Project → AI Processing → Connected AI Assistant (MCP)**, **Command+Option+Shift+M** on Mac or **Ctrl+Alt+Shift+M** on Windows.
2. Choose **Install Local Plugin** or **Update Local Plugin** and confirm. The checkmark and status text show that Vidi Studio detected an installed copy.
3. Quit and reopen ChatGPT Desktop. Open **Plugins** (Plugins Directory), select your personal marketplace and select **Vidi Studio → Install** if prompted. A new marketplace is called **Vidi Studio Local**. An existing personal marketplace keeps its name. Make sure the plugin is enabled.

### Install manually in ChatGPT Desktop

1. Open **Plugins** and search for **Vidi Studio**. If your directory offers the **Desktop only** listing, open it and choose **Install**.
2. If you have the Vidi Studio `Desktop-Local.zip` marketplace package, extract the entire ZIP and keep its hidden `.agents` folder and executable permissions. Open the extracted root containing both `.agents` and `plugins` as a **local project** in ChatGPT Desktop. The separate `Plugin.zip` archive is for directory submission.
3. For the extracted package, quit and reopen ChatGPT Desktop. In **Plugins**, select the project's **Vidi Studio Local** marketplace and choose **Vidi Studio → Install**. Keep the extracted folder. If neither the listing nor the local marketplace package is available, install from Vidi Studio Settings.

See [OpenAI’s local marketplace guide](https://developers.openai.com/plugins/build/plugins) for marketplace setup.

### Connect and check access

1. Keep Vidi Studio running and start a **local Work or Codex** conversation in ChatGPT Desktop. If you used the ZIP, start the conversation in the extracted local project. Mention the enabled **Vidi Studio** plugin. There is no API key or server URL to enter.
2. Ask “Is Vidi Studio connected? Don’t read project names or content.” Next, try “List my Vidi Studio projects by name and source” and approve the request in Vidi Studio. All editors can stay closed. Reading saved results requires a separate approval for the selected project.
3. If the plugin is missing, check the marketplace, workspace and plugin permissions. If it is installed but its tools are unavailable, check that Vidi Studio is running, refresh or re-enable the plugin and start a new local chat.

In Vidi Studio Settings, expand **MCP tools** to see each tool next to its short description. Select a row or use **Copy Tool Name** to copy the exact identifier without running the tool. Expand **Suggested prompts** to copy an example. Choose **Delete Plugin** and confirm to remove the Settings-installed copy. Quitting Vidi Studio ends active tool access. Saved projects remain on your computer.

## Availability and project selection

**Check OpenAI Media Models** (`check_openai_media_models`). Ask “Which OpenAI models support video and audio input?” to check OpenAI’s public API documentation. The results separate direct audio, live video and video file inspection with video_read. Follow the model links to check details. A model may be unavailable in your ChatGPT account. This optional lookup contacts developers.openai.com without sharing your projects, files or API keys. Results can be reused for five minutes. Ask for a fresh check to refresh them. Use `input_type` to select `both` (the default), `direct_both`, `either`, `video` or `audio`. Set `refresh=true` for a new lookup. Partial results list unverified models. Offline failures leave support unknown. No automatic processing check is performed.

Plugin 1.7.0 makes all 45 tools available to a connected chat. Vidi Studio checks access on every request. If a chat shows an older tool list, or cannot update a segment, choose Update Local Plugin in Settings → Connected AI Assistants if offered. Keep Vidi Studio running, restart the chat app and start a new local chat.

Always Allow remembers the displayed permissions for all local assistants across projects on this device, even after you restart. Vidi Studio cannot identify the assistant account. To clear these permissions and end current access, choose Reset Assistant Permissions in Settings → Connected AI Assistants. Deleting the plugin there also clears them.

| Device and app state | Discoverable tools | What the assistant can do |
| --- | ---: | --- |
| Missing, incompatible, closed, unreachable, or starting | 0 | A compatible host can read the connection status resource. The plugin does not launch the app. |
| Running, with or without editors | 45 | Read saved local and YouTube results, and edit or process a named local video. Cloud projects are list-only. |
| Read-only project selected | 45 | To change a local video, request fresh context for the named destination. YouTube edits require a valid local playback copy. |

The connection resource is `vidistudio://connection/status`. It distinguishes a missing or incompatible installation, closed app, starting bridge, unavailable connection, library, editor and authorized session. If the host cannot read resources, do not guess which unavailable state applies. A host may keep its stdio adapter alive to detect reopening. Closing the app ends the service, session grants and access, even for a client displaying stale tools. Always Allow preferences remain on the device for the next session.

### Read a saved project

Ask “Read the saved transcript, summary and audio descriptions for Red Practice without generating anything.” Leave every editor closed or keep an unrelated project open. Approve the All Projects list, then check the project label in **Allow read-only access** and approve the requested scopes. If names repeat, choose a numbered label. Reads use the last saved state. An empty result stays empty and changes awaiting Save stay private. No video or audio is sent for a saved read.

For a multi-language read, check `list_saved_results` before fetching text. The `saved_languages` field in the list and project details puts the selected category first when it contains saved content. Other categories follow in language-code order. Auto is a distinct category. With no language specified, use the first category with requested content without asking. Name it in the response and mention other available categories. Respect explicit choices and report missing items without silently mixing languages.

Use `get_saved_result` for each active saved version with its kind, result ID, library ID, project ID and revision. Read all pages. Only include a draft when explicitly requested. Show the project and language, each version and relevant counts. Render summaries as Markdown and timed entries as wrapping bullets. Read-only selection leaves the app's viewed language unchanged. A translation still requires a target.

Use `list_projects(open_only=false)` and follow `next_offset`. Local and YouTube rows with `read_supported=true` provide a session-scoped `library_project_id`. Pass it to `get_project_details` and each read, including every page of `get_transcript`, `get_audio_descriptions`, `get_existing_summary` and `get_existing_ocr`. Versions, segments, gaps, timing validation, preferences and language choices also support this ID. When more than one project is requested, finish each project’s reads before selecting another. Changing the target expires its grants and version handles.

### Read a saved YouTube project

Ask “Show the saved YouTube link, title, channel, view count and fetch time for this project.” The named approval for `get_project_details` includes **Saved YouTube URL and video details**. The result can include `youtube_url`, `youtube_video_id` and `youtube_metadata`. The metadata uses the stored Data API field names, including title, description, channel, publication date, duration, caption availability, statistics, tags, thumbnail link, languages, visibility, processing and embedding status, and saved playlist information. The project can have a different name from the video title.

`fetchedAt` is the time of the saved snapshot in Unix seconds. Statistics reflect that time. The plugin makes no request to YouTube and never opens the link. The link and saved results remain readable when the metadata is absent, expired or invalid. The `youtube_metadata_status` field distinguishes those states. Use the desktop app’s YouTube controls for a refresh. With Vidi Studio 1.0.584 and plugin 1.7.0, use `check_local_playback_video` with the All Projects ID. It returns the attached basename, availability, file size and processing eligibility without opening an editor, fetching media or starting a job. The same fields appear in `get_project_details`. Check `processing_supported` on the file check before requesting processing. Missing, linked or mismatched copies keep saved content readable. Attach or correct the Local Playback Video in Vidi Studio before retrying.

The check uses the desktop playback timing rule. A difference of less than 500 ms is accepted automatically. A difference of 500 ms or more requires the saved **Import Anyway** approval for the current project duration. The project timeline stays unchanged.

A valid playback copy supports the same analysis, editing, version and language tools as a local project. Even when the YouTube player is selected, only the project’s imported file supplies media to MCP. Sharing approved clips with an assistant may send them to its online service. After saving descriptions, explicitly request `generate_narration` to voice missing or changed segments with an on-device voice. This needs separate named approval and does not run automatically. Use the returned job ID to check progress or cancel.

### Change a project or process media

Keep Vidi Studio running. Ask “Correct the first transcript line in Red Practice and show me the change before saving.” All editors may stay closed. Approve the list and choose the label if the destination is ambiguous. Check the project and action before allowing each save. If the matching editor is busy or has unsaved changes, finish those first.

Use `list_projects(open_only=false)` and select a project with local video and `processing_supported=true`. Pass its `library_project_id` to `get_active_project_context` even if `analysis_available` is initially false. This starts a separate editable context. Fetch fresh IDs, language and revision before making changes. Repeat the library ID on `analyze_video` and every write. An open editor is optional. Never combine library and editor IDs or infer the target from focus.

## Analyze This Video

Name a project with local video in chat. In **Settings → Connected AI Assistants → Suggested prompts** choose **Copy** beside **Analyze This Video**, then paste this in the local conversation.

> Analyze this local video in Vidi Studio. If several projects are open, ask which one first. Use my saved developer prompts and project language at each step. Save a verbatim timed transcript, then use it with the video for a Markdown summary without timestamps. Use both saved results to describe visuals in gaps between speech and lyrics. Update me after each save.

The skill guides the assistant through several MCP calls from a single prompt. Vidi Studio prepares media locally and saves results. The connected assistant needs a model that can actually inspect the supplied tracks and generate the wording. While several projects are open, confirm the requested project in chat, then review the project name and choose **Allow Once** in Vidi Studio for each save. For each generation, call `get_processing_preferences` with stage `transcript`, `summary` or `audio_descriptions`. With permission the assistant receives the active writing prompt and language guidance even when Developer prompts is hidden. Metadata alone never includes a custom prompt. Bind placeholders only to approved project content.

1. **Transcribe** the full recording. Inspect the speech across the full recording and save the timed rows. For a video without speech the assistant can confirm that explicitly.
2. **Summarize** the video. Retrieve all pages of the exact saved transcript. Use its timestamps, speaker names, words and the visual sequence to write a finished Markdown title and story without timecodes. Supply separate chapter metadata only on explicit request.
3. **Write audio descriptions** using the saved context. Retrieve the transcript, saved summary, optional chapter boundaries and available dialogue gaps. Check the action and important sounds at those times, validate the descriptions and save them. If there is no suitable gap, report it and explicitly confirm an empty result. The final output is timed description text. Generate narration separately in the app.

The service checks the session, project, source media, revision, language, active version IDs and requested order. It blocks the next save until the preceding context has been read through its last page. Each resulting version records its source versions. The server can enforce retrieval and consistency. The model's interpretation still needs human review.

The skill asks for a chat update at the start and after each saved output. A host with limited streaming may show a single recap. In the same session ask **“Which steps of my Vidi Studio analysis have been saved?”** The local job returns an ordered list and next action. Check the project editor for the same stage. For cancellation, ask the assistant to stop, or quit Vidi Studio. Saved stages remain. A changed source or stale revision stops the run.

The server sends [MCP progress notifications](https://modelcontextprotocol.io/specification/2025-11-25/basic/utilities/progress) on requests that include progress tokens. It also returns a structured status on every stage. These are request-scoped and the skill supplies the conversational updates. There are no unsolicited background chat messages or remote provider jobs.

## Saved Results, copying and translation

- **To compare or restore a version**, ask “Show my transcript versions in Vidi Studio. Compare the two most recent ones without switching.” Each result has a language, number, content type, active status and history. To change the viewed version specify it. Keeping a review draft requires an explicit request and retains existing versions.
- **To edit one segment**, ask “In transcript version 2, fix the spelling in the row beginning at 01:12. Keep the timing. Show me the change before saving.” Use an actual time and version from your project. After approval the saved alternative identifies the source version. The native edit history is available for undo and redo of active transcript and description edits. Each assistant undo or redo saves the restored content as an alternative. For a summary, select an earlier saved version.
- **To copy without translation**, ask “Copy just the first two transcript segments into another language category without changing their words. Offer the languages first.” An exact copy uses the chosen saved data.
- **To translate**, ask “Translate my saved transcript, chapter summary and audio descriptions. Show me the language list and wait.” ChatGPT offers up to ten choices at a time. Answer with a displayed number or a language name. Say “more” to get the next ten, or “search for Hindi” to filter. A single search result still needs your confirmation. Vidi Studio supplies its 110 named languages. The source category is excluded. Auto is allowed as a source and for an untranslated copy. If the user already named a target the assistant checks it against the list. Another client that supports [MCP form elicitation](https://modelcontextprotocol.io/specification/2025-11-25/client/elicitation) can request a selector with no preselection. Cancelling stops the transfer.
- **Before saving**, check the named project, action, content and source and target languages in the local dialog. **Allow Once** commits the selected versions together. **Deny** leaves them unchanged. The editor keeps its current view until you change **View Project Language**. The program preserves row IDs, speaker labels, segment and chapter times, and earlier versions. Translated wording needs its own word timing and narration. Check for phrasing that may be too long to speak. The assistant supplies the translation in the conversation. Vidi Studio never sends it to an additional paid provider.

### Practice without personal footage

Use the separate **VidiStudio-Practice-Projects.zip**. Unzip it to a writable directory. These are disposable four-second local projects with a spoken greeting and a colored rectangle. Open each with **File → Open Project Folder** and choose the folder containing `project.json`. Test only with media you are comfortable sharing.

For a full run, first try Analyze This Video on a fresh Blue Practice copy. Check for a greeting, the blue card moving to the right, the word END and a chime. Try the language and undo prompts. Extract a fresh copy in a different folder before these individual tests.

1. With only Blue Practice open, ask “Correct Helo to Hello in the first caption. Preserve its timing. Show me the proposed change before saving.” Check the row at 0–1 second. Then request the save and verify the new version and the original in Saved Results.
2. Open Red Practice in a second editor. Ask “Using the existing transcript, save a one-chapter summary.” Approve the project list, wait for a question, and answer “Red Practice”. Reject a wrong destination. Approve the named save once. Check the chapter in Red and confirm Blue has no new summary.
3. Ask “Check whether a description at 0.5 to 2 seconds overlaps speech. Do not save.” Choose a project when asked. The first second contains speech. Check for a conflict.
4. With a single project open ask “Translate only the first transcript segment. Ask me which language.” Ask for more, then search for Hindi. Choose Hindi and deny the save in Vidi Studio. Check that no result was added. Repeat and approve once. Switch to Hindi and check the translated text is a separate alternative with the original times. Switch back to the original language.
5. Close the editors. Verify that listing and reading Red Practice still work. Confirm its saved versions are unchanged. A full listing can include private names. Deny it if you wish. Quit Vidi Studio and verify project access stops. Reopen and verify that one-time and session approvals cannot be reused.

## Tools and workflows

All identifiers, project revisions, selection tokens and job handles must come from the current server. Use zero-based milliseconds on the original timeline. Fresh reads after an edit supply the next revision and current segment IDs. Follow pagination and session expiry. Before changing a project, finish pending edits and wait for the editor to be ready.

| Purpose | MCP tools | Behavior |
| --- | --- | --- |
| App and library | `get_connection_status`, `get_processing_capabilities`, `list_projects` | Available without an editor. Full listing and open-only listing use separate consent. Request `open_only=true` for numbered open choices. Follow `next_offset`. |
| Local playback | `check_local_playback_video`, `compress_video_for_attachment` | Check local availability. Only compress oversized files for a requested 24 MB or 500 MB attachment. |
| Narration | `generate_narration` | Generate missing or changed audio on device after approval. |
| Library details | `get_project_details` | Read saved local or YouTube project metadata, links and counts. Optional `transcript` and `results` scopes support a combined read-only request. |
| Local project and preferences | `get_active_project_context`, `get_processing_preferences` | Request minimal permissions and get context, language, dimensions, duration, saved-result availability and relevant writing preferences. |
| Full analysis | `analyze_video`, `get_analysis_context` | Return a workflow ID and first media job. Require each save to use the correct workflow ID and current revision. Read the latest inputs before proceeding. |
| Saved versions | `list_saved_results`, `get_saved_result`, `select_saved_result`, `select_project_language` | Read metadata, compare a version, keep a chosen draft or change the current editor selection. The version list covers transcript, summary and description text. |
| Segment history | `undo_segment_edit`, `redo_segment_edit` | Restore one history step for an active transcript or description. The restored state is a new result. |
| Copy and Translate | `list_target_languages`, `copy_results`, `translate_results` | Use the desktop list with a chat question or an explicit form. Copy or translate exact versions, with optional row subsets. Keep target versions separate. |
| Transcript | `get_transcript`, `get_transcript_segment`, `save_generated_transcript`, `update_transcript_segments` | Timed speech, optional speakers and word times. Update selected rows by returned ID. Text or timing changes discard stale word alignment unless replacement words are supplied. |
| Description | `get_audio_descriptions`, `get_description_segment`, `get_dialogue_gaps`, `validate_description_timing`, `save_generated_descriptions`, `update_description_segments` | Inspect the relevant scene, propose descriptions in speech gaps, check timing and replace only requested rows. Narration fit is an estimate. Dialogue and segment conflicts block a save. |
| Summary | `get_existing_summary`, `save_generated_summary` | Write a summary and optional timed chapters. The editor displays the headings with the text. Structured chapters remain valid only while the associated text matches. |
| Screen text | `get_existing_ocr`, `save_generated_ocr`, `update_ocr_segments` | Timed OCR versions with optional source-frame times and normalized rectangles, read through the plugin. The desktop has no new dedicated OCR inspector. |
| Video | `prepare_video_for_analysis`, `get_video_segment`, `get_video_resource` | Request a bounded original, optimized copy or timed clip, then read the authorized resource. The retrieval tool also serves approved images and audio. |
| Frames and audio | `extract_video_frames`, `get_frame_at_timestamp`, `extract_audio_segment`, `get_scene_boundaries` | Sample visuals, inspect a particular frame, isolate speech, or estimate scene changes. |
| Local work | `get_processing_status`, `cancel_processing` | Check verified analysis stages or preparation progress, resource references and a continuation offset if present, or cancel the local job. They cannot monitor or cancel a remote model. |

**To correct one segment**, select the project, request its context and approved existing text, then read the requested row. Use its ID and original time range. For a visual correction inspect the pertinent frame or clip, validate the proposed description against speech, update that ID and read back the result. If authorization or the revision changed, start with fresh context. Never automatically apply edits to a substituted project.

**For a long recording**, inspect capabilities and permitted source tracks. Prepare clips in sequence, use each original start and end time, carry forward `next_start_ms`, account for deliberate overlap, and reconcile repeated speech at boundaries. Verify coverage before requesting a complete version. Progress and resume offsets are local to the active workflow. Across sessions, obtain fresh authorization and request a new interval. No persistent remote queue or automatic cross-session resume exists.

**To translate or summarize**, use approved saved content when that is the requested source. Keep ordinary edits in the current project language. Transfer existing results with the dedicated copy and translation tools. Disclose missing sources, uninspected sections and uncertain wording. Editing and video processing require an open local video project. A YouTube or cloud project can appear in the approved listing. The engine blocks its contents, saved text, media preparation, analysis and edits, even with an imported soundtrack or cached file.

### Choosing a language

Call `list_target_languages` with the source code, `mode="translate"` and `ask_user=true` when the request lacks a target. For an unchanged copy use `mode="copy"`. A language switch alone uses `mode="view"`. ChatGPT and Codex use the default `presentation="chat"`. When the action is `ask_in_chat`, show the question and numbered names in `message` and wait. Use `offset=next_offset` on a request for more, or pass a new `search` at offset 0. Check the chosen number on the displayed page against the returned catalog. Never guess a target from the user’s location, system language or earlier work.

Only clients that display MCP forms should explicitly request `presentation="form"` and `ask_user=true`. A form answer of `selected` supplies the chosen name and code. Stop on `cancelled`. A host without form support gets the chat question. The picker has no default. A named target in the original request is checked in the list before use. A separate one-time Vidi Studio confirmation identifies the destination before the change is committed.

## Local architecture, privacy and integrity

- Each desktop owns the broker's lifetime. It starts the bundled engine with private control pipes. Closing the app, losing the parent or revoking a session terminates access. The client starts a separately bundled MCP stdio adapter and reads the connection resource. That adapter only starts an installed engine relay for a running, listening application. There is no web listener, cloud broker, automatic project opening, launch agent or system service.
- The plugin discovers the standard Apple Silicon app and checks its bundle identity. Windows resolves the current user's registered development or Microsoft Store package and publisher, without a versioned WindowsApps path. An active desktop lock on Mac or running event on Windows distinguishes a closed installation from a starting or unavailable service.
- macOS uses a current-user Unix socket inside a private directory, a single listener lock and peer-process checks. Windows uses a named pipe scoped to the user SID, a restricted access list, remote rejection and peer-process checks. Both sides verify the installed engine executable. Local same-user IPC does not authenticate the external chat account. Approve only activity you initiated.
- The broker uses bounded messages and short-lived random credentials in memory. Each accepted request rotates the ticket. Replay, stale sessions, invalid schemas, wrong-process peers and unapproved reads are rejected. No bearer ticket is sent to the model. The opaque project and content handles are routing references, never permission. Session grants expire after 30 minutes. An idle transport handshake grants no project data. A content or list scope without a current or remembered grant prompts in Vidi Studio, with **Deny** initially focused.
- List permissions cover names, source types and eligibility. File names need metadata permission. Metadata, saved YouTube details, transcript, other saved results, video, audio, frames and writes are distinct. When several windows are open, `list_projects(open_only=true)` returns session-scoped `open_project_id` values only for local video editors. Pass the chosen one to context, analysis and all writes. A choice change resets content handles, grants and pending media. Changes in the open editors invalidate editor access. Library sessions stay bound to their own project and require a one-time confirmation for each save. No standing multi-editor write grant is issued. Selecting a language or version, restoring an edit and transferring results require named one-time confirmation even with one editor.
- On a library read the native app checks token membership against the full listed library and rechecks after approval. The engine verifies project identity, source type and manifest revision. It reads saved data without creating a project lock or triggering a save. For writes, the engine checks the library or editor selection and project identity, rejects linked or out-of-root sources, takes the project lock, validates IDs, supported languages, bounds and revisions, rechecks access just before committing and uses the existing project save path. Versioned transcript, summary and description records retain earlier material. Screen text uses the additive `assistantScreenText` field. The library and any matching available editor reload after a successful save. New assistant content uses Connected AI assistant as processing attribution because the chat identity and underlying model are unavailable to the local broker. Validation failure or denial leaves the project unchanged.
- The plugin cannot run paid providers, change playback, export, delete, move, rename or open a project. Ordinary native controls remain separate. No extended audio description workflow was added. The assistant provider may process permitted data online and impose plan or usage limits. Revocation cannot recall information already shared.
- Diagnostic output is sanitized and limited to operational state. Developer mode reveals diagnostic actions. The installer stages a digest-checked package under the current user's `.codex/plugins/vidi-studio-local`, preserves unrelated marketplace entries and atomically updates `.agents/plugins/marketplace.json`. It rejects conflicting entries, invalid manifests and linked paths. It never edits a workspace's access policy. The client cache can verify files only.

## Sharing a local recording

The bridge uses the project's own local video. A direct resource is limited to 4,000,000 bytes. Use shorter clips, frames and audio when a whole recording exceeds that limit. The selected model and conversation must be able to inspect the supplied media. Receiving a valid MP4 proves delivery only. It does not establish that the model heard the speech or saw every frame. Ask for specific visual changes, timestamps and sounds before accepting the result. If only saved text is available, say so and limit the request to that text.

1. If a direct resource is unusable, ask for frames at known times and a short audio excerpt. Check the returned descriptions against playback. Silent, speech-only and visual-only clips require separate treatment.
2. For a manual attachment, share the matching local clip yourself if appropriate. Never use an attachment to bypass project restrictions.
3. Check current media limits in your chat client.
4. Temporary media expires automatically after five minutes without use. Quitting ends access. Shared content remains subject to your provider’s retention settings.

## Packages and local builds

Both apps include a native **VidiStudio-Plugin.zip** and an offline setup guide. Use the in-app installation for most testing. Keep the desktop and plugin versions together. The Mac release contains the arm64 stdio adapter. Windows includes the frozen Windows adapter. Both use a protocol-compatible relay bundled in the installed app. A source checkout by itself lacks the executable payload.

The separate packages under `dist/connected-assistants` are built from the same `plugins/vidi-studio` source. The **Desktop** pair contains both native runtimes. The **macOS** and **Windows** pairs contain one runtime each. All contain the nine skills, adaptive logos and composer icons and an embedded transparent 64-pixel MCP server icon, dark and light brand colours, the manifest, a stdio configuration and runtime notices. The **Local** files add the local marketplace layout. The **Plugin** files have the plugin at the root. Check `SHA256SUMS.txt` for the current six archives. The practice ZIP under `dist/assistant-test-kit` is separate from the software.

For developers working from the combined workspace use the locked engine environments on each platform. Build the Mac app with `script/build_and_run.sh --verify` and the Windows packages with `script/build-windows.ps1 -Platform ARM64 -Configuration Release -Package` or the matching x64 command. Each platform prepares its own executable. To combine builds copy the Windows executable, its matching `.source` stamp and `.notices.txt` file from the Windows `build/plugin-runtime` output to the Mac staging directory with the same relative name. Run `.venv/bin/python script/package_assistant_plugin.py --platform both` from the Mac root. The packager validates the source stamps and the file layouts.

### Directory submission is separate

The owner requested **Varun Manoj Kumar** as publisher, availability in all supported countries and no purchases through this plugin. The manifest uses the Creativity category, light `#4F46E5` and dark `#A5B4FC` brand colours, website, support, privacy and terms URLs, three suggested prompts, five positive review cases and three negative cases. The manifest names the requested publisher. The portal uses the selected verified identity for the actual listing.

1. Confirm the submitting organization, project, publishing identity and permissions. [OpenAI's desktop-only submission instructions](https://developers.openai.com/plugins/deploy/desktop-only) currently restrict local MCP submissions to approved partners. Ask the OpenAI representative to enable the submitting organization ID. A local installation does not confirm eligibility.
2. Before public release, provide current signed desktop installers that include this version of the integration. Verify Windows distribution signing and macOS distribution signing, notarization and Gatekeeper on clean machines, including the standalone plugin binaries. Verify a clean installation on each supported architecture. Publish the matching Help, privacy and terms changes and test the public links. Keep the local-only data boundary clear.
3. Rehearse the cases in `plugins/vidi-studio/plugin.json` with the practice projects in an actual eligible ChatGPT Desktop conversation. Record a real, accessible walkthrough with captions or a transcript, a working reviewer link and setup notes. Include the gallery with every editor closed, a saved YouTube link and its last-fetched statistics, media interpretation, the three stages, an edit, a denied request, an explicit project choice, language selection, review of earlier versions and a blocked YouTube edit. Use only disposable data. Vidi Studio itself does not require a reviewer account or keys.
4. When allowed, choose **Create plugin → Skills only → Upload ZIP** under the verified identity, using `VidiStudio-1.5.0-Desktop-Plugin.zip`. Include the local `mcp.json` on the first upload. The package already declares its stdio server. The `requires_local_executor` flag is for skills-only packages without one. Provide the real recording URL where requested, verify every [submission requirement](https://developers.openai.com/plugins/deploy/submission), resolve portal findings and request review only when authorized. Publication is a later action.

No release, marketplace submission or website deployment is part of this local build. A valid schema and successful local test cannot predict the portal review decision.

## Validation and implementation record

See PROGRESS.md for the current installation and validation evidence. The following historical record describes 1.0.564 and plugin 1.2.1, including legacy Settings controls.

### Shared implementation

- Local work is on `codex/mc-server` in each repository. The desktop bases are Mac `001c79f` and Windows `db76027`. The guide is based on web `bda91af`. The Mac branch was fast-forwarded. The Windows and web branches were made from the corresponding current default branches to avoid combining older unrelated work with this change. The public 1.0.558 release remains separate.
- Both desktops use the same Python tool schemas, native project writer and language-specific saved versions. The native SwiftUI and WinUI controllers handle editor choice, approvals, status, startup, shutdown and refresh. Native editors receive updates only for the authorized project. The settings screens use the same section order, shortcuts and prompt order. The Mac application icon includes Aqua, dark and tinted variants. Windows has light and dark window icons and shell assets. The OS controls final appearance and refresh for pinned and cached icons.
- The plugin's nine skills cover projects and connection status, Analyze This Video, transcription, summaries, audio descriptions, screen text, Saved Results, Copy Results and Translate Results. The host decides whether to show an installation, enabled skill or individual progress event. No hosted API endpoint, API-key import or developer-mode requirement was added.
- The six packages passed the local JSON Schema checks for the 1.0.0 Agent Plugins manifest and MCP configuration, ZIP integrity verification, nine skill validators and checksums. The packager now checks the documented [OpenAI directory limits](https://developers.openai.com/plugins/deploy/submission-errors), including entry counts, file types, path depth and normalized collisions. The combined review archive measured 49,888,398 bytes compressed and 83,343,917 bytes extracted across 154 files. The two brand contrast ratios measured 6.29 against white and 8.08 against #212121. A second build from the same native runtimes produced identical SHA-256 checksums. These checks ran locally without a portal upload or OpenAI review.
- Installed payload comparison found no changed members against the matching platform package on either desktop. The combined package includes a second launcher and notice. Its extensionless command resolves to the Windows executable on Windows. The platform-specific Windows package uses an explicit .exe path.

### Mac

- Xcode MCP built the open project in 269.109 seconds without errors. After verifying and removing the separate Xcode Debug product, `script/build_and_run.sh --verify` built, replaced and launched `/Applications/VidiStudio.app` 1.0.564 (564). The app and Safari Web Extension, Share and Finder extensions have matching versions and Apple Development team LLVWNNUV26. The install and `script/verify_extensions.py /Applications/VidiStudio.app --registered` checked signatures, entitlements, continuity, registration and current locations. Strict deep code verification passed. Spotlight and LaunchServices each found one installed app. The browser manifest stayed at 1.0.349. Browser handoff code was unchanged. No new Safari sharing import was tested.
- Installed app accessibility inspection verified the editor's AI Processing menu, keyboard shortcut, AI and Connected AI Assistants adjacency, disabled state, tool count, recheck, installation offer, collapsed disclosure, all eleven named prompt buttons and closing the disclosure by menu. Developer-only diagnostics were absent from the ordinary page. The actual plugin preferences were left unchanged.
- The native test harness used production controls and the installed engine with a disposable library. It exercised the three analysis stages and readback, denial and approval, a Hindi transfer, language changes, duplicate editor choice, unsaved edit protection, reload, revocation, shutdown and the remembered restart choice. The separate production Settings harness verified eight light and dark layouts across 520 and 740 points with Developer mode on and off. These checks cover rendered layout and accessible controls. They do not constitute a complete human VoiceOver session.
- With `VIDISTUDIO_TEST_ENGINE` pointing at the installed binary, the full Mac suite ran 775 tests in 310.462 seconds. 766 passed and 9 were skipped. The skips were one raw Python peer test incompatible with packaged peer checks, four opt-in interactive menu cases, two live provider catalog checks, one Windows-only key-check policy and one live release smoke test. The complete source MCP suite passed all 36 cases, including ticket replay. The corresponding packaged MCP suite passed 35 with the raw peer test excluded. The source MCP, language and processing-history group passed all 95 tests. The three standalone packaging tests also passed after the final ZIP filename checks.
- The Mac desktop client's bundled CLI reported 0.180.0-alpha.5. Standalone Codex CLI 0.179.0 also detected the isolated installation. The app-server tests used temporary home directories, the bundled relay and simulated editor states. Host discovery returned 0 while unavailable, 3 with only the library, 40 with a local editor, 3 with only an unsupported editor, 40 after returning to local, 3 after closing the editor and 0 after stopping the service. Each skill was recognized. The client version on Mac was 26.1218.42203. No personal plugin was installed or account authorized by the test.

### Windows

- Built packages in a separate Windows 11 ARM64 VM (OS build 26300) from the synchronized Windows checkout. The installed 1.0.564.0 ARM64 Debug package passed `-AssistantsOnly`, `-DialogsOnly` and `-GallerySettingsOnly` as separate `script/test-windows-ui.ps1` runs with package identity required and the frozen engine. The Debug-only harness used disposable test settings, editors, media and a temporary plugin profile. Release binaries omit this harness.
- The native UI coverage included dark and light appearances, ordinary and compact widths (2,080 and 760 captured pixels), keyboard commands, status and prompt controls, collapsed/expanded states, installation and cancellation, denial and approval, timed saves, editor refresh, named one-time project choices, switching languages, the YouTube guard, revocation and the three stage labels. The translation confirmation named the project, content kind and Hindi. Deny had initial focus. Separate tests covered native dialog sizing and results, context menus and gallery Settings navigation. The checks do not replace a human Narrator session.
- Built Release packages for ARM64 and x64. Each passed `script/verify-windows-package.py --release` including identity, architecture, speech host, native assets, light/dark icons, all nine skills, guide and plugin. The frozen Windows Python engine uses x64, including on ARM64 under Windows emulation. Existing build warnings include PRI249 for a CP314-WIN_AMD64 directory qualifier and NETSDK1198 for a missing named publish profile. Both local MSIX artifacts are unsigned test packages. They are not public installers.
- Replaced the development registration with the unpacked ARM64 Release using the same package identity and preserved application data. Windows reported one development registration with status Ok and one Start entry for Vidi Studio. The installation path is `C:\Users\personal\source\vidistudio-openai\installed-ARM64`. The x64 package was inspected, without a separate x64 Windows runtime. No Microsoft Store or Partner Center action took place.
- The Windows source MCP tests passed all 36 cases and the installed Release engine passed 35 with the same expected source-only peer check skipped. The practice ZIP passed through the SDK and the installed Windows ChatGPT runtime, including edit, undo, redo, all three stages, readbacks, a partial unchanged copy and the combined Hindi transfer. Windows identified its ChatGPT Start entry as OpenAI.Codex 26.1215.5372.0 with bundled CLI 0.179.0-alpha.5.1. The isolated host loaded the Windows app payload and the combined local marketplace. Its simulated lifecycle also returned 0 → 3 → 40 → 3 → 40 → 3 → 0.
- The extra Windows test run covered the packaging guard, language results, output languages, copy-language validation and processing history. The first run exposed filename normalization by Windows ZIP handling. After checking the original spelling and constructing the malformed fixture consistently, 73 of 75 passed. Only the two Mac-specific cases were skipped. The package content checks used decoded MSIX member names. The ARM64 main executable, application DLL, speech host and frozen engine matched the installed Release. The plugin, offline guide and embedded browser resources matched across both packages. The browser manifest remains 1.0.349.

### Practice results and limits

The copyable **Analyze This Video** prompt is the first of eleven. The same practice request was exercised through the SDK and with the actual [desktop app-server interface](https://developers.openai.com/codex/app-server) using isolated profiles and ephemeral threads. The tests invoked the plugin's public tools and resource reads. The project library, editor notifications and chat responses were controlled test inputs. The native Windows and Mac UI tests separately exercised the production consent surfaces.

- The four-second Blue Practice MP4 returned 23,045 bytes matching its source, four distinct JPEGs at 250, 1,250, 2,600 and 3,375 ms, and 128,078 WAV bytes. Both resource reads and the matching content blocks returned identical data. Independent inspection of the returned Mac frames showed an empty light background, the blue rectangle labelled BLUE moving from left to right, then END on dark blue. The audio had a spoken “Hello” followed by a short beep near the end.
- The scripted caption correction from “Helo” to “Hello”, undo and redo preserved the 0–1 second timing and left four transcript versions. A separate analysis proceeded from 0 to 3 saved stages. The SDK progress callbacks and structured results agreed. The tests checked the exact transcript before summarizing and the transcript, chapter summary and speech gaps before writing descriptions. They also checked timed OCR, timing conflicts, a separate project summary and refusal of a stale target.
- The first experimental client form in 1.0.563 was auto-declined in the host test. The final build uses chat questions by default. The runtime returned 110 choices for the Auto source, the next page beginning at number eleven and a Hindi-only search with no selection. The isolated SDK client also verified a requested form, no default selection, acceptance and cancellation without a write.
- The tests copied one selected transcript row unchanged to Marathi, then saved a Hindi transcript subset, summary with chapters and timed descriptions together. The Hindi wording was supplied by the test script. The times, source versions and original view remained intact. The approved practice writes were scoped to one project at a time. The two projects never received one another's changes.
- A model turn was not sent. The tests establish local delivery and storage. They cannot establish an account's multimodal support, model accuracy, quality of a new translation, consent from a live user, or whether a particular ChatGPT build shows each update as an individual message. Ask for a no-save media check on the sample before doing real work. No Gemini, OpenAI or narration API was invoked for assistant processing.

### Help and website

The [desktop guide](https://vidistudio.varunmanojkumar.in/docs#docs-9-9-assistants), [privacy notice](https://vidistudio.varunmanojkumar.in/privacy) and [terms](https://vidistudio.varunmanojkumar.in/terms) were updated in the website checkout only. Local type-checking, production build and both 17-chapter desktop guide outputs passed. Local Chromium checks at 1366 × 820 in light mode and 390 × 844 in dark mode covered search for MCP, keyboard navigation, the new chapter, the stable exports anchor, horizontal overflow, policy pages and support location. Existing Vite bundle-size and Tailwind CDN warnings remain.

The live homepage, guide, privacy and terms URLs returned HTTP 200. The privacy page includes the [support contact](https://vidistudio.varunmanojkumar.in/privacy#contact). The new policy text has not been published. Help reads the live guide, so the integrated offline setup page provides the current instructions until the website is deployed. Neither the Help reader nor public installer links changed.

### Installed versions and storage cleanup

The cleanup targeted superseded Vidi Studio builds, installation backups, old plugin archives and disposable test extractions. It preserved project data, preferences, development identities, current installations, current testing packages and the public 1.0.558 release. The numbers below are file sizes from the removal inventories. APFS sharing and the dynamically allocated VM mean that they cannot be added together to estimate physical disk space gained.

- **Mac** — 524 obsolete items totaling 96,969,268,183 bytes (90.31 GiB). A separate existence check found none of the targeted paths. Final registration checks found one VidiStudio.app and the current three extensions. A fresh plugin connection to the installed, running app with MCP off returned disabled and zero tools. The six current plugin checksums passed.
- **Windows** — 793 old items, 2,768 additional generated files and 55 superseded backups and packages, totaling 115,943,751,269 bytes (107.98 GiB). Follow-up checks found none of the targeted files. The VM retained one healthy 1.0.564.0 ARM64 Release registration, one Start entry and both current MSIX files. With the app closed, the Windows adapter returned closed and zero tools. The current combined local ZIP and practice ZIP matched the Mac copies. The original VM pause-when-idle setting was restored.

For the Windows test machine, the practice archive is in `C:\Users\personal\source\vidistudio-openai` and the optional local marketplace is in `Vidi-Studio-Windows\dist\connected-assistants` beneath it. The in-app installation needs neither archive.

## Repeating the local tests

- In each desktop checkout, run `python3 script/check_menu_icons.py`, `python3 script/check_menu_parity.py`, `python3 script/check_desktop_ui_parity.py` and `python3 -m unittest tests.test_menu_parity tests.test_desktop_ui_parity` with both repositories available. These passed on both sides, including 133 tests per checkout. The paired source comparison covered the eleven MCP engine modules, plugin sources, skills, validation scripts, native layout contracts and tests. The two built-in setup HTML files match.
- In the build environment run `python -m unittest tests.test_connected_assistant tests.test_assistant_packages tests.test_language_results tests.test_processing_history`. Run the MCP suite on source and repeat with `VIDISTUDIO_TEST_ENGINE` pointing to the matching installed engine. Use an environment without an active Vidi Studio MCP listener for isolated test sessions. Keep personal libraries and real providers out of the test setup.
- Run `python script/test_assistant_samples.py <practice-zip> --local-zip <Desktop-Local-zip>` using the installed engine variable. Optionally add `--inspect <new-directory>` to write only the returned synthetic frames and audio. On Mac, `python3 script/make_assistant_samples.py` recreates the two practice projects using the installed app, bundled tools and a system voice.
- For local desktop runtime checks, run `python script/test_assistant_host.py --codex <bundled-cli> --engine <installed-engine>` for the built-in installation. Then run the host script with `--codex <bundled-cli> --local-zip <Desktop-Local-zip> --lifecycle-engine <installed-engine>` for discovery. Add `--practice <practice-zip>` in a separate run to exercise tools in an ephemeral thread. This harness exercises the integration without starting a model turn. Substitute paths to trusted builds for the placeholders.
- With Vidi Studio running, run `python script/test_assistant_host.py --codex <bundled-cli> --engine <installed-engine> --chat-catalog`. This checks all 45 tool names inside an isolated chat using a local scripted response. It calls no online model and opens no project. A host can advertise more tools than a chat sees. Keep common server instructions brief because the chat repeats them for each tool. Put detailed workflows in the skills and the relevant tool descriptions.
- Run `python3 script/test_assistant_native.py` and `python3 script/test_assistant_settings.py` on Mac. Use the three Windows packaged Debug checks above individually before replacing the test installation with the Release package. Verify the final installed plugin, status and registration separately.

## Files changed

Paths below are relative to the indicated checkout. The workspace design guide is `../DESIGN.md`. Generated products, test fixtures, local staging scripts, build logs and certificates are excluded.

### Added in Both desktop repositories

- `docs/` — `CONNECTED_ASSISTANTS.md`
- `engine/` — `assistant_analysis.py`, `assistant_broker.py`, `assistant_contract.py`, `assistant_ipc.py`, `assistant_media.py`, `assistant_presence.py`, `assistant_project.py`, `assistant_setup.py`, `assistant_stdio.py`, `assistant_transport.py`, `assistant_versions.py`
- `plugins/vidi-studio/` — `README.md`, `mcp.json`, `plugin.json`
- `plugins/vidi-studio/assets/` — `vidi-Light.png`, `vidi-Dark.png`, `server-Transparent.png` and the source `vidi-Transparent.png`. The legacy `server-Dark.png` is excluded from packages.
- `plugins/vidi-studio/skills/vidi-analyze-video/` — `SKILL.md`
- `plugins/vidi-studio/skills/vidi-copy-results/` — `SKILL.md`
- `plugins/vidi-studio/skills/vidi-descriptions/` — `SKILL.md`
- `plugins/vidi-studio/skills/vidi-projects/` — `SKILL.md`
- `plugins/vidi-studio/skills/vidi-saved-results/` — `SKILL.md`
- `plugins/vidi-studio/skills/vidi-screen-text/` — `SKILL.md`
- `plugins/vidi-studio/skills/vidi-summary/` — `SKILL.md`
- `plugins/vidi-studio/skills/vidi-transcription/` — `SKILL.md`
- `plugins/vidi-studio/skills/vidi-translate-results/` — `SKILL.md`
- `script/` — `freeze_assistant_plugin.py`, `package_assistant_plugin.py`, `test_assistant_host.py`, `test_assistant_plugin.py`, `test_assistant_samples.py`
- `tests/` — `test_assistant_packages.py`, `test_connected_assistant.py`

### Added in VidiStudio Mac

- `VidiStudio/` — `ConnectedAssistants.html`, `ConnectedAssistants.swift`
- `script/` — `export_desktop_icons.py`, `make_assistant_samples.py`, `test_assistant_native.py`, `test_assistant_settings.py`
- `tests/` — `assistant_native.swift`, `assistant_settings.swift`

### Added in Vidi-Studio-Windows

- `Vidi Studio Windows/Assets/AppIconDark.ico`
- `Vidi Studio Windows/Assets/ConnectedAssistants.html`
- `Vidi Studio Windows/Assets/Square150x150Logo.scale-200_altform-colorful_theme-light.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.scale-200_altform-colorful_theme-light.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-16_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-20.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-20_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-20_altform-unplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-24_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-256_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-30.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-30_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-30_altform-unplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-32_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-36.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-36_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-36_altform-unplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-40.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-40_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-40_altform-unplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-44.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-44_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-44_altform-unplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-48_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-60.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-60_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-60_altform-unplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-64.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-64_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-64_altform-unplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-72.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-72_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-72_altform-unplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-80.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-80_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-80_altform-unplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-96.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-96_altform-lightunplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-96_altform-unplated.png`
- `Vidi Studio Windows/Assets/StoreLogo.scale-100_altform-colorful_theme-light.png`
- `Vidi Studio Windows/` — `MainWindow.AssistantsSmoke.cs`
- `Vidi Studio Windows/Services/` — `ConnectedAssistants.cs`
- `Vidi Studio Windows/Views/` — `SettingsDialog.Assistants.cs`

### Modified in Both desktop repositories

- Repository root — `PROGRESS.md`
- `docs/` — `DESKTOP_MENU_PARITY.md`, `DESKTOP_UI_PARITY.md`
- `engine/` — `language_results.py`, `parity.py`, `requirements-build.lock`, `requirements.txt`, `vidistudio_engine.py`
- `script/` — `check_desktop_ui_parity.py`, `contextual_menu_contract.py`
- `tests/` — `test_desktop_ui_parity.py`, `test_menu_parity.py`

### Modified in VidiStudio Mac

- `VidiStudio.xcodeproj/` — `project.pbxproj`
- `VidiStudio/` — `ContentView.swift`, `KeyboardShortcuts.swift`, `NativeMenuIcons.swift`, `ProcessingHistory.swift`, `SettingsView.swift`, `VidiStudioApp.swift`
- `script/` — `xcode_bundle_engine.sh`
- `tests/` — `test_installed_menu_icons.py`

### Modified in Vidi-Studio-Windows

- `Vidi Studio Windows/` — `App.xaml.cs`, `MainWindow.Menus.cs`, `MainWindow.SmokeTest.cs`, `MainWindow.xaml`, `MainWindow.xaml.cs`, `Package.appxmanifest`, `Vidi Studio Windows.csproj`
- `Vidi Studio Windows/Assets/AppIcon.ico`
- `Vidi Studio Windows/Assets/Square150x150Logo.scale-200.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.scale-200.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-16.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-16_altform-unplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-24.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-24_altform-unplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-256.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-256_altform-unplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-32.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-32_altform-unplated.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-48.png`
- `Vidi Studio Windows/Assets/Square44x44Logo.targetsize-48_altform-unplated.png`
- `Vidi Studio Windows/Assets/StoreLogo.png`
- `Vidi Studio Windows/Models/` — `LanguageResult.cs`
- `Vidi Studio Windows/ViewModels/` — `StudioViewModel.cs`
- `Vidi Studio Windows/Views/` — `SettingsDialog.Compact.cs`, `SettingsDialog.Gemini.cs`, `SettingsDialog.Information.cs`, `SettingsDialog.Layout.cs`, `SettingsDialog.cs`, `WindowAppearance.cs`
- `script/` — `build-windows.ps1`, `test-windows-ui.ps1`, `verify-windows-package.py`
- `tests/` — `test_narration_playback_options.py`

### Modified in VidiStudio Online

- Repository root — `PROGRESS.md`, `privacy.html`, `terms.html`
- `src/pages/` — `DocsPage.tsx`
