# Vidi Studio for local desktop chats

Use Vidi Studio 1.0.582 or a compatible later version on Apple Silicon macOS or Windows with a local plugin-capable ChatGPT desktop workspace. The plugin includes its own stdio runtime and nine skills. No API key or network listener is required for the local connection.

## Check OpenAI model support

Ask “Which OpenAI models support audio and video input?” The optional `check_openai_media_models` tool reads OpenAI’s public model catalog and linked model pages over HTTPS. It distinguishes direct inputs, live video and video file inspection via `video_read`. It sends no project information, files, credentials or account data. Results can be reused for five minutes. Ask for a fresh check to refresh. ChatGPT model availability depends on your client and account. This lookup never runs automatically before processing.

## Set up in ChatGPT Desktop

Install through **Vidi Studio → Settings → Connected AI Assistants → Install Local Plugin**, then select or enable **Vidi Studio** in your personal marketplace in ChatGPT Desktop.

For a manual installation, choose **Install** on the **Desktop only** Vidi Studio listing if your ChatGPT Desktop directory offers it. If you have the `Desktop-Local.zip` marketplace package, extract the full archive and open the extracted root with `.agents` and `plugins` as a local project. Reopen ChatGPT Desktop and install **Vidi Studio** from the project's **Vidi Studio Local** marketplace.

Keep Vidi Studio running, start a local Work or Codex conversation, and mention the enabled plugin. If you used the ZIP, start the conversation in that local project. Ask “Is Vidi Studio connected?” to check setup. Approve project access separately in Vidi Studio when you request project data.

[Read the full ChatGPT Desktop setup guide](https://vidistudio.varunmanojkumar.in/docs#docs-9-9-chatgpt).

## Privacy and limits

Treat prompts from unknown connections as untrusted. The local bridge identifies the Vidi Studio component, not the external AI account. The assistant provider may process approved content online. Allow Once covers one request. Allow for Session lasts up to 30 minutes. Always Allow remembers the displayed permissions for all local assistants across projects on this device, even after you restart. Vidi Studio cannot identify the assistant account. To clear these permissions and end current access, choose Reset Assistant Permissions in Settings → Connected AI Assistants. Deleting the plugin there also clears them. Switching editors ends editor access. Library reads stay with the approved project. Delete the plugin or quit the app to end access. Clearing local copies cannot recall shared data. Project files and saved versions remain on this computer.

Read saved local and YouTube project details, speech, descriptions, summaries, screen text and versions with every editor closed. YouTube details include the link, stored Data API fields and their fetch time when available. Name a project with local video for media processing or changes without opening its editor. Closed or unavailable apps advertise no tools. Plugin 1.7.0 makes all 45 tools available to a connected chat. Vidi Studio checks access on every request. If a chat shows an older tool list, or cannot update a segment, choose Update Local Plugin in Settings → Connected AI Assistants if offered. Keep Vidi Studio running, restart the chat app and start a new local chat. The read-only connection resource is vidistudio://connection/status. No public server, tunnel, sign-in token or credentials belong in this package.

If video or audio cannot be inspected, try supported frames or attach the matching local file yourself. Assistant account limits apply. Ask “Check the Local Playback Video for Big Buck Bunny and tell me the filename. Stop before analysis.” Check Local Playback Video and Get Project Details report the original filename and whether the file is available for processing. With a valid local copy you can edit or analyze the YouTube project, even when the YouTube player is selected. Only the local copy supplies media. Without it, saved results stay readable. For spoken narration, separately request Generate Narration and approve the named project. This uses an on-device voice for missing or changed descriptions. Use `check_local_playback_video` with the All Projects ID and check `processing_supported` before requesting media. Cloud projects appear in approved lists only. With several editors open, the assistant asks for the target project even if only one qualifies. Use native Vidi Studio for playback, project management, online voices and export.

### Choose a project

When the destination is unclear, choose the project by its label in chat. Confirm the project name and action before each library save. An unrelated editor does not change the destination.


## Analyze This Video

Keep Vidi Studio running. Expand Suggested prompts, copy Analyze This Video and paste it in your local ChatGPT Desktop thread.

> Analyze this local video in Vidi Studio. Ask which project to use if unclear. Save a timed transcript, then a Markdown summary, then audio descriptions. Use each saved result in the next step and update me in chat after each save.

The assistant uses each desktop prompt with permission, even when Developer prompts is hidden. Summaries omit timecodes by default. The assistant inspects approved media. The app prepares the first clip and records a stage only after its version is saved. The assistant retrieves the saved transcript for the summary, then the transcript, summary, chapters and dialogue gaps for descriptions. The skill requests chat updates. Some clients may show an end-of-turn recap instead. Ask “Which steps of my Vidi Studio analysis have been saved?” in the same thread or check the project editor. Ask the assistant to cancel, or quit Vidi Studio. Saved stages remain available. Review them in the editor. Unsupported inputs and expired access require your attention.

## Saved Results and languages

Ask “Compare my last two transcript versions without changing the editor.” Specify a version to switch to it. A segment edit, undo or redo creates an alternative. View earlier versions in Language and Saved Results.

Ask “Translate my saved transcript and descriptions. Show me the languages first.” ChatGPT offers ten choices at a time. Reply in chat with a name or number. Other assistants that support a language form can offer a picker. Ask for more choices or search by name. Auto is not a translation target. Check the source, target and project in Vidi Studio and approve once. Wording comes from the connected assistant. A copy without translation keeps the original wording. Whole versions or selected timed rows go into new versions in the chosen category. Your view stays unchanged until you select the target language.

All 45 tools are visible when connected. Use `list_projects` for local and YouTube reads. To change or analyze a local video, pass the matching `library_project_id` to `get_active_project_context`, `analyze_video` and every save. Use the newly approved context and latest revision. For an inline video attachment, compare get_project_details.local_video_size with the chosen 24 MB or 500 MB limit first. If oversized, use compress_video_for_attachment and approve the request in Vidi Studio. Attach the MP4 that Vidi Studio selects in Finder or File Explorer. YouTube projects use their imported local playback video for this step.
