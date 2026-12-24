import AppKit
import Foundation

/// End-to-end test of the native controller, native permission dialogs, installed
/// relay and broker. All AppKit objects and data belong to this test process.
@main struct AssistantNativeTest {
    typealias Message = [String: Any]
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    static func log(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        DispatchQueue.global().asyncAfter(deadline: .now() + 65) {
            log("Timed out in the test application.")
            exit(1)
        }
        Task { @MainActor in
            do { try await exercise(); exit(0) }
            catch { log("Native connection test failed. \(error)"); exit(1) }
        }
        app.run()
    }

    @MainActor static func wait(_ description: String, until predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure("Timed out waiting for \(description).")
    }

    // Restrict each response to our own child PID, fixture, permission and dialog.
    @MainActor static func decide(_ choice: String, for process: Process, scope: String, title: String?) -> Timer {
        let timer = Timer(timeInterval: 0.1, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard let window = NSApp.modalWindow, let content = window.contentView else { return }
                func descendants(_ view: NSView) -> [NSView] {
                    [view] + view.subviews.flatMap(descendants)
                }
                let views = descendants(content)
                let text = views.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ")
                let buttons = views.compactMap { $0 as? NSButton }
                let prompt = title ?? (scope == "All project names and source types" ? "Share All Projects list?" : "Allow access to MCP Sample?")
                let singleSave = ["Save summary in ", "Translate and copy in ", "View project language in "].contains { prompt.hasPrefix($0) }
                guard process.isRunning, text.contains(prompt), text.contains("(PID \(process.processIdentifier))"),
                      text.contains(scope), text.contains("30 minutes"),
                      Set(buttons.map(\.title)).isSuperset(of: ["Deny", "Allow Once"]),
                      buttons.contains(where: { $0.title == "Allow for Session" }) != singleSave,
                      buttons.contains(where: { $0.title == "Always Allow" }) != singleSave,
                      singleSave || text.contains("all local assistants across projects"),
                      let button = buttons.first(where: { $0.title == choice }),
                      button.menu?.items.first?.image != nil else {
                    timer.invalidate()
                    log("Unrecognized native consent. Refusing.")
                    NSApp.abortModal()
                    return
                }
                timer.invalidate()
                log("Verified fixture dialog and chose \(choice).")
                button.performClick(nil)
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        return timer
    }

    @MainActor static func exercise() async throws {
        let fs = FileManager.default
        let exe = URL(fileURLWithPath: CommandLine.arguments[1])
        let home = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
        let root = Bundle.main.resourceURL!.resolvingSymlinksInPath()
        guard home.lastPathComponent.hasPrefix("test-assistant-home-"),
              fs.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == home.path,
              root.path == URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().resolvingSymlinksInPath().path,
              StudioSettings.url.path.hasPrefix(home.path + "/"), !fs.fileExists(atPath: StudioSettings.url.path),
              UserDefaults.standard.stringArray(forKey: "recentProjectFolders")?.isEmpty != false else {
            throw Failure("Expected a private test home.")
        }
        try fs.createSymbolicLink(at: root.appendingPathComponent("Engine"), withDestinationURL: exe.deletingLastPathComponent())
        let studio = StudioModel(persistSelection: false)
        guard studio.projects.count == 1, let project = studio.projects.first,
              project.name == "MCP Sample", project.folder?.path.hasPrefix(home.path + "/") == true else {
            throw Failure("The temporary library must contain exactly one synthetic video.")
        }
        guard !studio.showsProcessingCancel else { throw Failure("Idle processing controls were visible.") }
        studio.execute("doctor")
        guard studio.showsProcessingCancel, studio.canCancelCurrentOperation else {
            throw Failure("Processing controls did not become available.")
        }
        studio.cancelCurrentOperation()
        guard studio.cancellationRequested, !studio.canCancelCurrentOperation else {
            throw Failure("Cancel Processing did not disable repeat requests.")
        }
        try await wait("the engine to exit after cancellation") { !studio.busy }
        guard !studio.showsProcessingCancel, studio.message == "Operation cancelled." else {
            throw Failure("Processing controls did not return to idle.")
        }
        log("Verified native processing start, cancellation and idle state.")
        let service = ConnectedAssistants()
        // macOS can reuse the test executable's preferences across temporary homes.
        service.resetPermissions()
        defer { service.resetPermissions() }
        service.registerLibrary(studio)
        service.launched()
        defer { service.stop() }
        try await wait("broker startup") { service.ready }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = exe
        process.arguments = ["assistant-link"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { try? input.fileHandleForWriting.close(); if process.isRunning { process.terminate() } }
        func request(_ tool: String, _ args: Message = [:], decision: String? = nil,
                     scope: String = "", title: String? = nil, denied: Bool = false) async throws -> Message {
            let timer = decision.map { decide($0, for: process, scope: scope, title: title) }
            defer { timer?.invalidate() }
            var bytes = try JSONSerialization.data(withJSONObject: ["tool":tool, "args":args])
            bytes.append(10)
            try input.fileHandleForWriting.write(contentsOf: bytes)
            log("Requested \(tool).")
            let line = try await Task.detached {
                var data = Data()
                while data.last != 10 {
                    let chunk = output.fileHandleForReading.availableData
                    if chunk.isEmpty || data.count > 8 * 1024 * 1024 { throw Failure("Unexpected relay output.") }
                    data.append(chunk)
                }
                return data
            }.value
            guard let reply = try JSONSerialization.jsonObject(with: line) as? Message else {
                throw Failure("Missing reply to \(tool).")
            }
            if denied && reply["error"] != nil { return reply }
            guard !denied, let value = reply["result"] as? Message else {
                throw Failure("Unexpected \(tool) result. \(reply["error"] as? String ?? "No error returned.")")
            }
            return value
        }
        _ = try await request("list_projects", decision: "Always Allow", scope: "All project names and source types")
        guard ConnectedAssistants().remembered == ["projects"] else { throw Failure("Wrong persisted permission.") }
        service.revokeAll()
        try await Task.sleep(for: .milliseconds(200))
        _ = try await request("get_connection_status")
        let listing = try await request("list_projects")
        guard let listed = listing["projects"] as? [Message], listed.count == 1,
              Set(listed[0].keys) == ["name", "label", "source_type", "processing_supported", "read_supported", "library_project_id"],
              let readID = listed[0]["library_project_id"] as? String, readID.count == 32, readID != project.id,
              listed[0]["name"] as? String == "MCP Sample", listed[0]["source_type"] as? String == "local",
              listed[0]["processing_supported"] as? Bool == true else {
            throw Failure("Expected one selectable local project without private identifiers.")
        }
        _ = try await request("get_active_project_context", denied: true)
        let readTitle = "Allow read-only access to MCP Sample, Local video?"
        let key: Message = ["library_project_id":readID]
        let manifest = project.folder!.appendingPathComponent("project.json")
        let beforeRead = try Data(contentsOf: manifest)
        _ = try await request("get_project_details", key, decision: "Deny", scope: "Project details", title: readTitle, denied: true)
        let savedDetails = try await request("get_project_details", ["library_project_id":readID,"permissions":["transcript","results"]],
                                             decision: "Allow for Session", scope: "Project details", title: readTitle)
        guard savedDetails["read_only"] as? Bool == true, savedDetails["duration_ms"] as? Int == 4000 else {
            throw Failure("Missing read-only library details.")
        }
        for name in ["get_transcript", "get_existing_summary", "get_audio_descriptions", "list_saved_results"] {
            _ = try await request(name, key)
        }
        guard service.project == nil, try Data(contentsOf: manifest) == beforeRead else {
            throw Failure("A gallery read opened or modified the fixture.")
        }
        service.revokeAll()
        try await Task.sleep(for: .milliseconds(200))
        _ = try await request("get_connection_status")
        service.resetPermissions()
        guard ConnectedAssistants().remembered.isEmpty else { throw Failure("Reset did not clear permissions.") }
        let owner = UUID(), actions = EditorShortcutActions()
        actions.available = true
        studio.selectedID = project.id
        let eligible = studio.projects
        studio.projects[0].sourceType = "youtube"
        service.select(studio, studio, actions, owner)
        try await Task.sleep(for: .milliseconds(300))
        let unsupported = "Choose a local video or a YouTube project with a valid Local Playback Video in All Projects."
        let unavailable = try await request("get_connection_status")
        let denied = try await request("get_active_project_context", denied: true)
        guard (unavailable["message"] as? String)?.contains("YouTube projects are readable") == true,
              unavailable["local_editor_open"] as? Bool == false,
              unavailable["analysis_available"] as? Bool == false,
              denied["error"] as? String == unsupported, !service.canPrepare, service.mediaStatus == unsupported else {
            throw Failure("YouTube editor exposed local video tools.")
        }
        let url = "https://www.youtube.com/watch?v=AbCdEf012_3"
        var snapshot = try JSONSerialization.jsonObject(with: beforeRead) as! Message
        snapshot["sourceType"] = "youtube"
        snapshot["youtubeURL"] = url
        snapshot["youtubeMetadata"] = ["title":"Saved video title", "fetchedAt":Date().timeIntervalSince1970] as Message
        let savedLink = try JSONSerialization.data(withJSONObject: snapshot)
        try savedLink.write(to: manifest, options: .atomic)
        let youtubeListing = try await request("list_projects", decision: "Allow Once", scope: "All project names and source types")
        guard let row = (youtubeListing["projects"] as? [Message])?.first, let youtubeID = row["library_project_id"] as? String,
              row["read_supported"] as? Bool == true, row["processing_supported"] as? Bool == false else {
            throw Failure("Missing YouTube library selection.")
        }
        let yt = try await request("get_project_details", ["library_project_id":youtubeID],
                                   decision:"Allow Once", scope:"Saved YouTube URL and video details",
                                   title:"Allow read-only access to MCP Sample, YouTube video?")
        guard yt["youtube_url"] as? String == url, (yt["youtube_metadata"] as? Message)?["title"] as? String == "Saved video title",
              yt["local_media"] as? Bool == false, try Data(contentsOf: manifest) == savedLink else {
            throw Failure("Failed to read saved YouTube details.")
        }
        let relative = "playback/" + String(repeating: "a", count: 32) + ".mp4"
        let file = project.folder!.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: project.folder!.appendingPathComponent(project.source), to: file)
        let playbackCopy = YouTubePlaybackVideo(path: relative, thumbnail: "", sourceName: "Local sample.mp4",
                                        duration: project.duration, useYouTubePlayer: true, hasAudio: true)
        studio.projects[0].youtubePlaybackVideo = playbackCopy
        snapshot["youtubePlaybackVideo"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(playbackCopy))
        let attached = try JSONSerialization.data(withJSONObject: snapshot)
        try attached.write(to: manifest, options: .atomic)
        let check = try await request("check_local_playback_video", ["library_project_id":youtubeID],
                                      decision:"Allow Once", scope:"Project details", title:"Allow read-only access to MCP Sample, YouTube video?")
        let access = try await request("get_active_project_context", ["library_project_id":youtubeID],
                                       decision:"Allow Once", scope:"Project details", title:"Allow access to MCP Sample, YouTube video?")
        guard check["local_video_name"] as? String == playbackCopy.sourceName,
              check["processing_supported"] as? Bool == true, access["source_type"] as? String == "youtube",
              access["local_media"] as? Bool == true, try Data(contentsOf: manifest) == attached else {
            throw Failure("Local playback check or context changed the YouTube fixture.")
        }
        log("Verified YouTube playback check and authorized context with embedded player selected.")
        try beforeRead.write(to: manifest, options: .atomic)
        service.revokeAll()
        studio.projects = eligible
        service.select(studio, studio, actions, owner)
        try await Task.sleep(for: .milliseconds(300))
        _ = try await request("get_connection_status")
        _ = try await request("get_active_project_context", decision: "Deny", scope: "Project details", denied: true)
        let context = try await request("get_active_project_context", decision: "Allow Once", scope: "Project details")
        guard let handle = context["project_id"], let version = context["project_revision"], let language = context["language"] else {
            throw Failure("Missing project revision or language.")
        }
        let save: Message = ["project_id":handle, "project_revision":version, "language":language, "summary":"MCP test summary."]
        actions.hasUnsavedSummaryEdits = true
        _ = try await request("save_generated_summary", save, denied: true)
        actions.hasUnsavedSummaryEdits = false
        _ = try await request("save_generated_summary", save, decision: "Allow Once", scope: "Save new versions")
        try await wait("editor refresh") { studio.selected?.summary == "MCP test summary." && service.activity == "New version saved" }
        let approved = try await request("get_active_project_context",
            ["permissions":["transcript","results","audio","video","write"]],
            decision:"Always Allow", scope:"Save new versions")
        var runInput: Message = ["project_id":handle, "language":language, "project_revision":approved["project_revision"]!]
        let start = try await request("analyze_video", runInput)
        guard let runID = start["job_id"] as? String, let run = start["analysis"] as? Message,
              let mediaID = run["media_job_id"] as? String else { throw Failure("Missing analysis jobs.") }
        func checkProgress(_ text: String) async throws {
            try await wait(text) {
                service.analysisStatus(for: studio)?.contains(text) == true && service.activity.contains(text)
            }
        }
        try await checkProgress("Step 1 of 3")
        var media: Message = [:]
        for _ in 0..<100 {
            media = try await request("get_processing_status", ["job_id":mediaID])
            if media["state"] as? String == "completed" { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let resource = (media["resources"] as? [Message])?.first?["resource_id"] else {
            throw Failure("Missing prepared video.")
        }
        _ = try await request("get_video_resource", ["resource_id":resource])
        runInput["analysis_id"] = runID
        runInput["segments"] = [["start_ms":0, "end_ms":1000, "text":"[Tone]"] as Message]
        let speech = try await request("save_generated_transcript", runInput)
        try await checkProgress("Step 2 of 3")
        let handoff = try await request("get_analysis_context", ["job_id":runID])
        guard let speechPage = handoff["transcript"] as? Message,
              (speechPage["segments"] as? [Message])?.first?["text"] as? String == "[Tone]",
              handoff["summary"] is NSNull else { throw Failure("Wrong transcript context.") }
        runInput["segments"] = nil
        runInput["project_revision"] = speech["project_revision"]
        runInput["summary"] = "A tone accompanies a blue screen."
        let overview = try await request("save_generated_summary", runInput)
        try await checkProgress("Step 3 of 3")
        let inputs = try await request("get_analysis_context", ["job_id":runID])
        guard (inputs["summary"] as? Message)?["summary"] as? String == "A tone accompanies a blue screen.",
              ((inputs["dialogue_gaps"] as? Message)?["segments"] as? [Message])?.isEmpty == false else {
            throw Failure("Missing context for descriptions.")
        }
        runInput["summary"] = nil
        runInput["project_revision"] = overview["project_revision"]
        runInput["segments"] = [["start_ms":1500, "end_ms":3500, "text":"Blue fills the screen."] as Message]
        _ = try await request("save_generated_descriptions", runInput)
        try await checkProgress("All 3 saved")
        let done = try await request("get_processing_status", ["job_id":runID])
        guard done["progress"] as? Int == 100, studio.selected?.summary == "A tone accompanies a blue screen." else {
            throw Failure("Editor did not refresh the saved results.")
        }
        let catalog = try await request("list_target_languages", ["mode":"translate", "search":"Hindi"])
        let versions = try await request("list_saved_results", ["kind":"summary"])
        guard (catalog["choices"] as? [Message])?.first?["code"] as? String == "hi",
              let saved = (versions["results"] as? [Message])?.first, let summaryID = saved["result_id"],
              let copyRevision = versions["project_revision"] else { throw Failure("Missing summary or language choices.") }
        let translation = "नीली स्क्रीन पर एक ध्वनि सुनाई देती है।"
        let transfer: Message = ["project_id":handle, "language":language, "target_language":"hi",
            "project_revision":copyRevision, "selections":[["kind":"summary","result_id":summaryID,"summary":translation] as Message]]
        let targetTitle = "Translate and copy in MCP Sample?"
        _ = try await request("translate_results",transfer,decision:"Deny",scope:"→ Hindi",title:targetTitle,denied:true)
        let translated = try await request("translate_results",transfer,decision:"Allow Once",scope:"→ Hindi",title:targetTitle)
        try await wait("translation") { service.activity == "Results translated and copied" }
        guard studio.selected?.summary == "A tone accompanies a blue screen." else { throw Failure("Translation changed the source view.") }
        let switchTitle = "View project language in MCP Sample?"
        let viewed = try await request("select_project_language",
            ["project_id":handle,"project_revision":translated["project_revision"]!,"language":"hi"],
            decision:"Allow Once",scope:"Hindi",title:switchTitle)
        try await wait("Hindi view") { studio.selected?.summary == translation && service.activity == "Project language selected" }
        _ = try await request("select_project_language",
            ["project_id":handle,"project_revision":viewed["project_revision"]!,"language":language],
            decision:"Allow Once",scope:"Save new versions",title:switchTitle)
        try await wait("source view") { studio.selected?.summary == "A tone accompanies a blue screen." }
        let firstFolder = project.folder!, firstFile = firstFolder.appendingPathComponent("project.json")
        let copy = firstFolder.deletingLastPathComponent().appendingPathComponent("Second MCP sample")
        let original = try Data(contentsOf: firstFile)
        try fs.copyItem(at: firstFolder, to: copy)
        var clone = try JSONSerialization.jsonObject(with: original) as! Message
        clone["id"] = "second-mcp-sample"
        try JSONSerialization.data(withJSONObject: clone).write(to: copy.appendingPathComponent("project.json"))
        let other = StudioModel(persistSelection: false), secondActions = EditorShortcutActions(), secondOwner = UUID()
        secondActions.available = true
        other.selectedID = "second-mcp-sample"
        guard other.selected?.name == "MCP Sample" else { throw Failure("Missing second test project.") }
        service.select(other, studio, secondActions, secondOwner)
        let choices = service.choices
        guard choices.count == 2, choices[0].label == "MCP Sample, Local video (1 of 2)",
              choices[1].label == "MCP Sample, Local video (2 of 2)" else { throw Failure("Ambiguous duplicate editors.") }
        service.choose(choices[0].id)
        service.select(other, studio, secondActions, secondOwner)
        guard service.project?.id == project.id else { throw Failure("Window focus replaced the explicit choice.") }
        try await Task.sleep(for: .milliseconds(300))
        let multi = try await request("get_connection_status")
        guard multi["multiple_projects"] as? Bool == true else { throw Failure("Multiple editor status missing.") }
        _ = try await request("get_active_project_context", denied: true)
        let opened = try await request("list_projects", ["open_only":true], decision:"Allow Once",
                                       scope:"Open project names and source types", title:"Share open projects list?")
        guard let options = opened["projects"] as? [Message], options.count == 2,
              let token = options[1]["open_project_id"] as? String, options[1]["label"] as? String == choices[1].label,
              token != choices[1].id else { throw Failure("Missing temporary project choices.") }
        guard service.remembered.contains("write") else { throw Failure("Missing saved write scope.") }
        let selected = try await request("get_active_project_context", ["open_project_id":token])
        guard service.activeToken == choices[1].id, let id = selected["project_id"], let revision = selected["project_revision"] else {
            throw Failure("Consent did not update the active project.")
        }
        let update: Message = ["open_project_id":token, "project_id":id, "project_revision":revision,
                               "language":language, "summary":"Second only."]
        _ = try await request("save_generated_summary", update, decision:"Allow Once", scope:"Save new versions",
                              title:"Save summary in MCP Sample, Local video (2 of 2)?")
        try await wait("multi-editor refresh") { other.selected?.summary == "Second only." }
        guard try Data(contentsOf: firstFile) == original else { throw Failure("The first project changed.") }
        service.close(secondOwner)
        guard service.project?.id == project.id, service.choices.count == 1 else { throw Failure("Wrong fallback editor.") }
        service.close(owner)
        try await Task.sleep(for: .milliseconds(300))
        let status = try await request("get_connection_status")
        guard status["editor_open"] as? Bool == false else { throw Failure("Closing the editor failed.") }
        _ = try await request("get_existing_summary", denied: true)
        service.resetPermissions()
        try await Task.sleep(for: .milliseconds(250))
        try fs.removeItem(at: copy)
        studio.reload()
        _ = try await request("get_connection_status")
        let closedListing = try await request("list_projects", decision:"Allow Once", scope:"All project names and source types")
        guard let rows = closedListing["projects"] as? [Message],
              let destination = rows.first(where: { $0["name"] as? String == "MCP Sample" })?["library_project_id"] as? String else {
            throw Failure("Missing gallery destination.")
        }
        let galleryContext = try await request("get_active_project_context", ["library_project_id":destination],
            decision:"Allow Once", scope:"Project details", title:"Allow access to MCP Sample, Local video?")
        let galleryWrite: Message = ["library_project_id":destination, "project_id":galleryContext["project_id"]!,
            "project_revision":galleryContext["project_revision"]!, "language":galleryContext["language"]!, "summary":"Closed project save."]
        _ = try await request("save_generated_summary", galleryWrite, decision:"Allow Once", scope:"Save new versions",
                              title:"Save summary in MCP Sample, Local video?")
        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as! Message
        guard service.project == nil, written["summary"] as? String == "Closed project save." else {
            throw Failure("Named gallery save failed or opened an editor.")
        }
        let endpoint = "/private/tmp/vidistudio-\(getuid())/assistant-v1.sock"
        service.stop()
        try await wait("shutdown") { !fs.fileExists(atPath: endpoint) }
        let relaunched = ConnectedAssistants()
        defer { relaunched.stop() }
        relaunched.launched()
        try await wait("automatic startup") { relaunched.ready }
        guard relaunched.project == nil, relaunched.sessions.isEmpty else { throw Failure("Reused stale permissions.") }
        relaunched.stop()
        try await wait("MCP disable") { !fs.fileExists(atPath: endpoint) }
        print("PASS: Mac three-stage analysis and saved context, Hindi translation and language selection, listing, consent, unsaved edit protection, packaged save, editor refresh, revocation and automatic restart.")
    }
}
