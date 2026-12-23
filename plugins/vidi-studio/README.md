# Vidi Studio for local desktop chats

Use Vidi Studio 1.0.575 or a compatible later version on Apple Silicon macOS or Windows with a local plugin-capable ChatGPT desktop workspace. The plugin includes its own stdio runtime and nine skills. No API key or network listener is required for the local connection.

## Set up in ChatGPT Desktop

Install through **Vidi Studio → Settings → Connected AI Assistants → Install Local Plugin**, then select or enable **Vidi Studio** in your personal marketplace in ChatGPT Desktop.

For a manual installation, choose **Install** on the **Desktop only** Vidi Studio listing if your ChatGPT Desktop directory offers it. If you have the `Desktop-Local.zip` marketplace package, extract the full archive and open the extracted root with `.agents` and `plugins` as a local project. Reopen ChatGPT Desktop and install **Vidi Studio** from the project's **Vidi Studio Local** marketplace.

Keep Vidi Studio running, start a local Work or Codex conversation, and mention the enabled plugin. If you used the ZIP, start the conversation in that local project. Ask “Is Vidi Studio connected?” to check setup. Approve project access separately in Vidi Studio when you request project data.

[Read the full ChatGPT Desktop setup guide](https://vidistudio.varunmanojkumar.in/docs#docs-9-9-chatgpt).

## Privacy and limits

Treat prompts from unknown connections as untrusted. The local bridge identifies the Vidi Studio component, not the external AI account. The assistant provider may process approved content online. Approvals apply to one request or up to 30 minutes. Switching editors ends editor access. Library reads stay with the approved project. Delete the plugin or quit the app to end access. Clearing local copies cannot recall shared data. Project files and saved versions remain on this computer.

Read saved local and YouTube project details, speech, descriptions, summaries, screen text and versions with every editor closed. YouTube details include the link, stored Data API fields and their fetch time when available. Open the matching local video editor for media processing or changes. Closed or unavailable apps advertise no tools. Some clients cache older tools until reconnection. The read-only connection resource is vidistudio://connection/status. No public server, tunnel, sign-in token or credentials belong in this package.

If video or audio cannot be inspected, try supported frames or attach the matching local file yourself. Assistant account limits apply. **Editing and video processing require an open local video project.** YouTube projects are read-only, even with an attached video. Cloud projects appear in approved lists only. With several editors open, the assistant asks for a local project even if only one qualifies. Use native Vidi Studio for playback, project management, voice generation and export.

### Multiple editors

The assistant checks for multiple editors, lists the open choices with permission and asks which one to update. Confirm the chosen label in Vidi Studio. Every save with several editors open needs Allow Once. A session approval cannot bypass this step. To test, open two disposable projects with identical names, choose the second numbered entry and verify that only its Saved Results changed.


## Analyze This Video

Open a local video in its editor. Expand Suggested prompts, copy Analyze This Video and paste it in your local ChatGPT Desktop thread.

> Analyze this local video in Vidi Studio. If several projects are open, ask which one first. Save a timed transcript, then a Markdown summary, then audio descriptions. Use each saved result in the next step and update me in chat after each save.

The assistant uses each desktop prompt with permission, even when Developer prompts is hidden. Summaries omit timecodes by default. The assistant inspects approved media. The app prepares the first clip and records a stage only after its version is saved. The assistant retrieves the saved transcript for the summary, then the transcript, summary, chapters and dialogue gaps for descriptions. The skill requests chat updates. Some clients may show an end-of-turn recap instead. Ask “Which steps of my Vidi Studio analysis have been saved?” in the same thread or check the project editor. Ask the assistant to cancel, or quit Vidi Studio. Saved stages remain available. Review them in the editor. Unsupported inputs and expired access require your attention.

## Saved Results and languages

Ask “Compare my last two transcript versions without changing the editor.” Specify a version to switch to it. A segment edit, undo or redo creates an alternative. View earlier versions in Language and Saved Results.

Ask “Translate my saved transcript and descriptions. Show me the languages first.” ChatGPT offers ten choices at a time. Reply in chat with a name or number. Other assistants that support a language form can offer a picker. Ask for more choices or search by name. Auto is not a translation target. Check the source, target and project in Vidi Studio and approve once. Wording comes from the connected assistant. A copy without translation keeps the original wording. Whole versions or selected timed rows go into new versions in the chosen category. Your view stays unchanged until you select the target language.

With all editors closed, 16 read-only tools are available. `list_projects` returns temporary library IDs for local and YouTube rows with `read_supported=true`. Pass the matching `library_project_id` to `get_project_details` and each read. A local editor provides 25 additional tools. To change a project after a library read, use `list_projects(open_only=true)` and `get_active_project_context` with the matching `open_project_id` for separate approval.
