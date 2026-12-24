import SwiftUI
import AppKit

/// One application-owned child. Losing the private stdin pipe also closes the broker.
@MainActor @Observable
final class ConnectedAssistants {
    static let shared = ConnectedAssistants()
    static let section = "Connected AI Assistants"
    struct Session: Identifiable, Decodable {
        let id: String
        let pid: Int
        let permissions: [String]
        let authorized: Bool
    }
    private struct Event: Decodable {
        let event: String
        var pid: Int?
        var request, status, session, project, tool, path, folder, state: String?
        var sessions: [Session]?
        var permissions: [String]?
        var elapsed, offset, limit: Int?
        var ask, open_only, confirm_save: Bool?
        var target, library_target, operation: String?
    }
    static func permissionNames(_ keys: [String]) -> String {
        let names = ["open_projects":"Open project names and source types", "projects":"All project names and source types", "youtube_details":"Saved YouTube URL and video details", "prompts":"Developer prompts for video analysis", "metadata":"Project details and preferences", "audio":"Audio", "video":"Video",
                     "transcript":"Transcript", "frames":"Frames", "write":"Save new versions or change the selected result",
                     "results":"Descriptions, summary and screen text", "attachment":"Create a temporary local video attachment"]
        return keys.compactMap { names[$0] }.joined(separator: ", ")
    }
    // Only the native prompt can remember permissions. Never persist handles,
    // tickets, editor selections or caller-supplied project data.
    private static let permissionKey = "assistantAlwaysAllowed.v1"
    private(set) var remembered = Set(UserDefaults.standard.stringArray(forKey: permissionKey) ?? [])
    func resetPermissions() {
        remembered.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.permissionKey)
        revokeAll()
        AccessibilityNotification.Announcement("Assistant permissions reset").post()
    }
    struct ToolReport: Decodable, Sendable {
        let tools, gallery: Int
        let plugin, action: String
        let cached: Bool
        let library_tools, editor_tools: [String]
        let tool_descriptions: [String: String]
        let error: String?
    }
    private(set) var toolReport: ToolReport?
    private(set) var checking = false
    var toolStatus: String {
        guard let report = toolReport, report.tools > 0 else { return checking ? "Checking…" : "Tools unavailable" }
        let count = ready ? report.tools : 0
        return "\(count) available · \(report.tools) built in"
    }
    var pluginStatus: String { checking ? "Checking…" : (toolReport?.plugin ?? "Check failed") }
    var clientStatus: String {
        guard let report = toolReport else { return "Unknown" }
        if report.cached { return "Installed copy detected" }
        return report.plugin.hasPrefix("Installed locally") ? "Finish installation in ChatGPT" : "No installed copy detected"
    }
    func checkTools(install: Bool = false, remove: Bool = false) {
        guard !checking, !install || toolReport?.action.isEmpty == false,
              let executable = Bundle.main.resourceURL?.appendingPathComponent("Engine/vidistudio-engine") else { return }
        checking = true
        Task {
            let report = await Task.detached(priority: .utility) { () -> ToolReport? in
                let child = Process(), pipe = Pipe()
                child.executableURL = executable
                child.arguments = [remove ? "assistant-remove" : install ? "assistant-install" : "assistant-check"]
                child.environment = ProcessInfo.processInfo.environment.filter { key, _ in
                    ["PATH","HOME","USER","LOGNAME","TMPDIR","LANG","LC_ALL","__CF_USER_TEXT_ENCODING"].contains(key)
                }
                child.standardOutput = pipe
                child.standardError = FileHandle.nullDevice
                child.standardInput = FileHandle.nullDevice
                do {
                    try child.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    child.waitUntilExit()
                    guard child.terminationStatus == 0 else { return nil }
                    return try JSONDecoder().decode(ToolReport.self, from: data)
                } catch { return nil }
            }.value
            if remove { resetPermissions() }
            toolReport = report
            checking = false
            AccessibilityNotification.Announcement("MCP tools, \(toolStatus). Local plugin, \(pluginStatus). Desktop client, \(clientStatus).").post()
        }
    }
    private(set) var ready = false
    private(set) var status = "MCP unavailable"
    private(set) var activity = "No local processing"
    private var analysisSession: String?
    private var analysisMessage: String?
    private var analysisRunning = false
    func analysisStatus(for model: StudioModel) -> String? {
        guard active?.model === model, activeLocal, ready else { return nil }
        return analysisMessage
    }
    private func clearAnalysis() {
        analysisSession = nil
        analysisMessage = nil
        analysisRunning = false
    }
    private func analysisUpdate(_ e: Event) {
        guard let session = e.session, let text = e.status,
              sessions.contains(where: { $0.id == session }) else { return }
        guard activeLocal, e.project == project?.id, e.folder == project?.folder?.path else {
            activity = text
            AccessibilityNotification.Announcement(text).post()
            return
        }
        analysisSession = session
        analysisMessage = text
        analysisRunning = e.state == "running"
        activity = text
        AccessibilityNotification.Announcement(text).post()
    }
    private(set) var sessions: [Session] = []
    private(set) var diagnostics: [String] = []
    /// Weak window references cannot keep an editor or its media alive.
    @MainActor private final class Editor {
        let token = UUID().uuidString
        let owner: UUID
        let projectID: String
        let sourceAtOpen: String
        let folder: URL
        weak var model: StudioModel?
        weak var actions: EditorShortcutActions?
        init(_ studio: StudioModel, _ actions: EditorShortcutActions, _ owner: UUID, _ id: String, _ folder: URL) {
            self.owner = owner
            projectID = id
            sourceAtOpen = studio.selected.map { ConnectedAssistants.source($0) } ?? "other"
            self.folder = folder
            model = studio
            self.actions = actions
        }
        var project: StudioProject? {
            guard let p = model?.selected, p.id == projectID, p.folder == folder, p.integrityPlaceholder != true else { return nil }
            return p
        }
        var available: Bool {
            project != nil && model?.busy == false && actions?.available == true && actions?.hasUnsavedSummaryEdits == false
        }
    }
    struct Choice: Identifiable {
        let id, name, label, source: String
    }
    private weak var library: StudioModel?
    private struct LibraryKey: Hashable {
        let folder: URL
        let id, label, source: String
    }
    private struct LibraryEntry {
        let project: StudioProject
        let label, source, token: String
    }
    @ObservationIgnored private var libraryTokens: [LibraryKey: String] = [:]

    /// Only the native library can resolve a token. Never accept a client path,
    /// refresh an editor, or use its selection while reading saved content.
    private func libraryEntries() -> [LibraryEntry] {
        let projects = (library?.listedProjects ?? []).sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            if order == .orderedSame { return ($0.folder?.path ?? "") < ($1.folder?.path ?? "") }
            return order == .orderedAscending
        }
        let counts = Dictionary(grouping: projects, by: \.accessibleProjectName).mapValues(\.count)
        var indices: [String: Int] = [:], current: [LibraryKey: String] = [:]
        let entries = projects.map { project -> LibraryEntry in
            let name = project.accessibleProjectName, total = counts[name] ?? 1
            indices[name, default: 0] += 1
            let label = total > 1 ? "\(name) (\(indices[name]!) of \(total))" : name
            let source = Self.source(project)
            var token = ""
            if (source == "local" || source == "youtube"), project.cloudVideo == nil, project.integrityPlaceholder != true, !project.id.isEmpty, let folder = project.folder {
                let key = LibraryKey(folder: folder, id: project.id, label: label, source: source)
                token = libraryTokens[key] ?? UUID().uuidString
                current[key] = token
            }
            return LibraryEntry(project: project, label: label, source: source, token: token)
        }
        libraryTokens = current
        return entries
    }

    private func authorizeLibrary(_ e: Event) {
        guard let request = e.request else { return }
        guard let token = e.library_target, !token.isEmpty,
              let entry = libraryEntries().first(where: { $0.token == token }),
              let folder = entry.project.folder else {
            send(["reply":request, "choice":"stale"])
            return
        }
        let editing = e.event == "check" || e.event == "approve"
        if editing && entry.source != "local" && !(entry.source == "youtube" && entry.project.localYouTubePlaybackURL != nil) {
            send(["reply":request, "choice":"unsupported"])
            return
        }
        func available() -> Bool {
            guard editing else { return true }
            return library?.busy == false && editors.filter { $0.folder == folder }.allSatisfy {
                $0.projectID == entry.project.id && $0.available && $0.project.map(Self.source) == entry.source
            }
        }
        var allowed: Set<String> = ["metadata", "transcript", "results", "prompts"]
        if entry.source == "youtube" { allowed.insert("youtube_details") }
        let attachment = e.event == "library_approve" && e.tool == "compress_video_for_attachment"
            && e.permissions == ["attachment"]
        guard approval == nil, e.target == nil, available(),
              editing || (e.confirm_save != true && (attachment || Set(e.permissions ?? []).isSubset(of: allowed))) else {
            send(["reply":request, "choice":"deny"])
            return
        }
        var choice = "allow"
        if e.event == "library_approve" || e.event == "approve" {
            choice = confirm(e, entry.project, libraryLabel: entry.label)
            guard libraryEntries().contains(where: { $0.token == token }), available() else {
                send(["reply":request, "choice":"stale"])
                return
            }
        }
        send(["reply":request, "choice":choice, "folder":folder.path, "project":entry.project.id])
    }

    private var editors: [Editor] = []
    private var active: Editor?
    private var pinned = false
    var activeToken: String { active?.token ?? "" }
    var choices: [Choice] {
        let live = editors.filter { $0.project != nil }
        return live.compactMap { item in
            guard let p = item.project else { return nil }
            let matches = live.filter { $0.project?.accessibleProjectName == p.accessibleProjectName }
            let index = matches.firstIndex(where: { $0 === item }) ?? 0
            let suffix = matches.count > 1 ? " (\(index + 1) of \(matches.count))" : ""
            return Choice(id: item.token, name: p.name, label: p.accessibleProjectName + suffix,
                          source: Self.source(p))
        }
    }
    private var lifetime: FileHandle?
    func launched() {
        // A kernel lock is released even after a crash.
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let folder = support.appendingPathComponent("VidiStudio")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let descriptor = Darwin.open(folder.appendingPathComponent("desktop.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
            if descriptor >= 0 {
                lifetime = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                _ = flock(descriptor, LOCK_EX | LOCK_NB)
            }
        }
        start()
    }
    private var process: Process?
    private var input: FileHandle?
    private var approval: NSAlert?
    private var epoch = UUID()
    var project: StudioProject? { active?.project }
    private var available: Bool { active?.available == true }
    private static func source(_ project: StudioProject) -> String {
        if project.isYouTubeURLProject || project.youtubeURL?.isEmpty == false || project.youtubeVideoID?.isEmpty == false { return "youtube" }
        if project.cloudVideo != nil { return "cloud" }
        guard ["upload", "local", "file"].contains(project.sourceType ?? "upload"), !project.source.contains("://") else { return "other" }
        return "local"
    }
    private var hasLocalEditor: Bool { editors.contains { $0.project.map { Self.source($0) == "local" } == true } }
    private var activeLocal: Bool { project.map { Self.source($0) == "local" } == true }
    var mediaStatus: String {
        if project != nil && !activeLocal { return "Choose a local video or a YouTube project with a valid Local Playback Video in All Projects." }
        return canPrepare ? "Local video, audio and frames" : "Unavailable"
    }
    var canPrepare: Bool { ready && available && activeLocal }
    func select(_ studio: StudioModel, _ library: StudioModel, _ actions: EditorShortcutActions, _ owner: UUID,
                focused: Bool = true) {
        self.library = library
        guard let p = studio.selected, let folder = p.folder, p.integrityPlaceholder != true else {
            close(owner)
            return
        }
        if let existing = editors.first(where: { $0.owner == owner && $0.projectID == p.id && $0.folder == folder && $0.sourceAtOpen == Self.source(p) }) {
            existing.model = studio
            existing.actions = actions
            if focused && !pinned && existing !== active && approval == nil { activate(existing) }
            return
        }
        let item = Editor(studio, actions, owner, p.id, folder)
        editors.removeAll { $0.owner == owner || $0.project == nil }
        editors.append(item)
        if active?.owner == owner || active?.project == nil { pinned = false }
        activate(!pinned && focused || active?.project == nil || active?.owner == owner ? item : active, changed: true)
    }
    func choose(_ token: String) {
        guard approval == nil, let item = editors.first(where: { $0.token == token && $0.project != nil }) else { return }
        pinned = editors.count > 1
        activate(item)
    }
    func close(_ owner: UUID) {
        guard editors.contains(where: { $0.owner == owner }) else { return }
        editors.removeAll { $0.owner == owner || $0.project == nil }
        let remaining = active?.owner == owner || active?.project == nil ? editors.last : active
        if remaining !== active || editors.count < 2 { pinned = false }
        activate(remaining, changed: true)
    }
    private func activate(_ item: Editor?, changed: Bool = false, keeping session: String? = nil) {
        guard changed || active !== item else { return }
        if ready {
            var command = ["command":"revoke_editors"]
            if let session { command["keep"] = session }
            send(command)
            activity = "No local processing"
        }
        clearAnalysis()
        active = item
        publishEditor()
    }
    private func publishEditor() {
        if ready { send(["command":"editor", "open":project == nil ? "no" : "yes", "multiple":choices.count > 1,
                         "has_local":hasLocalEditor, "active_local":activeLocal]) }
    }
    func registerLibrary(_ studio: StudioModel) { library = studio }
    private func announce(_ text: String) {
        guard text != status else { return }
        status = text
        AccessibilityNotification.Announcement(text).post()
    }
    func start() {
        guard process == nil, let root = Bundle.main.resourceURL else { return }
        let child = Process(), commands = Pipe(), events = Pipe()
        child.executableURL = root.appendingPathComponent("Engine/vidistudio-engine")
        child.arguments = ["assistant-broker", AppVersionInfo.version]
        child.environment = ProcessInfo.processInfo.environment.filter { key, _ in
            ["PATH","HOME","USER","LOGNAME","TMPDIR","LANG","LC_ALL","__CF_USER_TEXT_ENCODING"].contains(key)
        }
        child.standardInput = commands
        child.standardOutput = events
        child.standardError = FileHandle.nullDevice
        do { try child.run() }
        catch { announce("MCP unavailable. Restart Vidi Studio to retry."); return }
        process = child
        input = commands.fileHandleForWriting
        announce("Starting local MCP")
        let generation = epoch
        Task {
            do {
                for try await line in events.fileHandleForReading.bytes.lines {
                    guard epoch == generation else { return }
                    let event = try JSONDecoder().decode(Event.self, from: Data(line.utf8))
                    receive(event)
                }
            } catch { }
            if epoch == generation {
                stop()
                announce("MCP unavailable. Restart Vidi Studio to retry.")
            }
        }
    }
    private func send(_ value: [String: Any]) {
        guard let input, var bytes = try? JSONSerialization.data(withJSONObject: value) else { return }
        bytes.append(10)
        do { try input.write(contentsOf: bytes) }
        catch { stop(); announce("Connection lost. Restart Vidi Studio to retry.") }
    }
    func stop() {
        epoch = UUID()
        approval?.window.orderOut(nil)
        if approval != nil { NSApp.abortModal() }
        try? input?.close()
        input = nil
        process = nil
        ready = false
        sessions = []
        clearAnalysis()
        activity = "No local processing"
        announce("MCP unavailable")
    }
    func revokeAll() {
        guard ready else { return }
        send(["command":"revoke"])
        sessions = []
        clearAnalysis()
        activity = "No local processing"
    }
    func disconnect(_ id: String) {
        guard sessions.contains(where: { $0.id == id }) else { return }
        send(["command":"revoke", "session":id])
    }
    func clear() {
        guard ready else { return }
        send(["command":"clear"])
        activity = "Temporary media cleared"
        AccessibilityNotification.Announcement(activity).post()
    }
    func prepare() {
        guard canPrepare, let project, let folder = project.folder else { return }
        send(["command":"prepare", "folder":folder.path, "project":project.id])
    }
    private func receive(_ e: Event) {
        let line = [e.event, e.tool, e.status, e.elapsed.map { "\($0) ms" }].compactMap { $0 }.joined(separator:" · ")
        diagnostics = Array((diagnostics + [line]).suffix(60))
        switch e.event {
        case "ready":
            ready = true
            publishEditor()
            announce("Waiting for connection")
        case "sessions":
            sessions = e.sessions ?? []
            if let id = analysisSession, !sessions.contains(where: { $0.id == id }) {
                clearAnalysis()
                activity = "No local processing"
            }
            announce(sessions.isEmpty ? "Waiting for connection" :
                sessions.contains(where: \.authorized) ? "Project authorized" : "Assistant connected")
        case "analysis":
            analysisUpdate(e)
        case "activity":
            if !analysisRunning { clearAnalysis() }
            if let analysisMessage, e.state == "completed" { activity = analysisMessage; break }
            activity = e.status ?? "Processing"
            if let analysisMessage { activity = analysisMessage + " " + activity }
            AccessibilityNotification.Announcement(activity).post()
        case "saved":
            for item in editors where item.projectID == e.project && item.folder.path == e.folder && item.available {
                item.model?.reload()
            }
            library?.reload()
            if e.status != nil { analysisUpdate(e); break }
            clearAnalysis()
            activity = switch e.tool {
            case "select_project_language": "Project language selected"
            case "select_saved_result": "Version selected"
            case "copy_results": "Results copied"
            case "translate_results": "Results translated and copied"
            default: "New version saved"
            }
            AccessibilityNotification.Announcement(activity).post()
        case "attachment":
            if let path = e.path { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)]) }
        case "library":
            guard let request = e.request else { return }
            guard approval == nil, e.open_only == true || library != nil else {
                send(["reply":request, "choice":"deny"])
                return
            }
            let choice = e.ask == true ? confirm(e, nil) : "allow"
            guard choice != "deny" else {
                send(["reply":request, "choice":"deny"])
                return
            }
            let offset = e.offset ?? 0, limit = e.limit ?? 50
            if e.open_only == true {
                let listed = choices
                let page = listed.dropFirst(offset).prefix(limit).map {
                    ["name":$0.name, "source_type":$0.source, "target":$0.id, "label":$0.label]
                }
                send(["reply":request, "choice":choice, "projects":page, "total":listed.count])
            } else {
                let listed = libraryEntries()
                let page: [[String: Any]] = listed.dropFirst(offset).prefix(limit).map {
                    ["name":$0.project.name, "source_type":$0.source, "target":$0.token, "label":$0.label,
                     "local_playback":$0.project.localYouTubePlaybackURL != nil]
                }
                send(["reply":request, "choice":choice, "projects":page, "total":listed.count])
            }
        case "library_check", "library_approve":
            authorizeLibrary(e)
        case "check", "approve":
            if e.library_target != nil { authorizeLibrary(e); return }
            guard let request = e.request else { return }
            var reply = ["reply":request, "choice":"deny"]
            // With several windows the broker must name a current editor, even on a cached call.
            let target = e.target == nil && choices.count == 1 ? active : editors.first { $0.token == e.target }
            if let project = target?.project, Self.source(project) != "local" {
                send(["reply":request, "choice":"unsupported"])
                return
            }
            if let target, let project = target.project, let folder = project.folder, target.available, approval == nil {
                reply["folder"] = folder.path
                reply["project"] = project.id
                reply["choice"] = "allow"
                if e.event == "approve" {
                    let snapshot = editors.map(\.token)
                    reply["choice"] = confirm(e, project)
                    if snapshot != editors.map(\.token) || !target.available || target.project.map({ Self.source($0) }) != "local" { reply["choice"] = "deny" }
                    if e.target != nil, reply["choice"] != "deny", let session = e.session {
                        pinned = true
                        activate(target, keeping: session)
                    }
                }
            }
            send(reply)
        default: break
        }
    }
    private func confirm(_ e: Event, _ project: StudioProject?, libraryLabel: String? = nil) -> String {
        let requested = Set(e.permissions ?? [])
        guard !requested.isEmpty, requested.allSatisfy({ !Self.permissionNames([$0]).isEmpty }) else { return "deny" }
        let attachment = e.tool == "compress_video_for_attachment" && requested == ["attachment"]
        let oneTime = e.confirm_save == true || attachment
        let missing = oneTime ? requested : requested.subtracting(remembered)
        if missing.isEmpty { return "session" }
        let alert = NSAlert()
        approval = alert
        defer { approval = nil }
        announce("Awaiting authorization")
        let label = libraryLabel ?? self.choices.first { $0.id == e.target }?.label ?? project?.name ?? ""
        let operation = e.operation?.components(separatedBy: " · ") ?? []
        if attachment, let action = operation.first {
            alert.messageText = "\(action) for \(label)?"
        } else if let libraryLabel, e.event == "library_approve" {
            alert.messageText = "Allow read-only access to \(libraryLabel)?"
        } else if let action = operation.first, e.confirm_save == true {
            alert.messageText = "\(action) in \(label)?"
        } else if e.confirm_save == true {
            let tool = e.tool ?? ""
            let kind = tool.contains("transcript") ? "transcript" : tool.contains("description") ? "audio descriptions"
                : tool.contains("summary") ? "summary" : "screen text"
            alert.messageText = "Save \(kind) in \(label)?"
        } else if project != nil { alert.messageText = "Allow access to \(label)?" }
        else { alert.messageText = e.open_only == true ? "Share open projects list?" : "Share All Projects list?" }
        let detail = operation.isEmpty ? "" : operation.dropFirst().joined(separator: " · ") + "\n\n"
        alert.informativeText = attachment ? Self.permissionNames(missing.sorted()) :
            detail + "Local Vidi Studio bridge (PID \(e.pid ?? 0)). Assistant identity unverified.\n\n\(Self.permissionNames(missing.sorted()))\n\nYour provider may process shared content online. Session lasts up to 30 minutes."
        var choices = [("Deny","deny","xmark.circle"), ("Allow Once","once","checkmark.circle")]
        if !oneTime {
            alert.informativeText += "\n\nAlways Allow shares these permissions with all local assistants across projects on this device until reset."
            choices.append(("Allow for Session","session","clock"))
            choices.append(("Always Allow","always","checkmark.shield"))
        }
        for (index, choice) in choices.enumerated() {
            let button = alert.addButton(withTitle: choice.0)
            let menu = NSMenu()
            let item = NSMenuItem(title: choice.0, action: #selector(NSButton.performClick(_:)), keyEquivalent: "")
            item.target = button
            item.image = NSImage(systemSymbolName: choice.2, accessibilityDescription: nil)
            NativeMenuIcons.applyIcon(to: item)
            menu.addItem(item)
            button.menu = menu
            if index == 0 { button.keyEquivalent = "\u{1b}" }
        }
        let previous = NSApp.keyWindow
        NSApp.activate()
        let timeout = Timer.scheduledTimer(withTimeInterval: 85, repeats: false) { _ in
            Task { @MainActor in if self.approval != nil { NSApp.abortModal() } }
        }
        RunLoop.main.add(timeout, forMode: .modalPanel)
        let result = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        timeout.invalidate()
        alert.window.orderOut(nil)
        previous?.makeKey()
        let choice = choices.indices.contains(result) ? choices[result].1 : "deny"
        announce(choice == "deny" ? "Access denied" : project == nil ? "Project list authorized" : "Project authorized")
        if choice == "always" {
            remembered.formUnion(missing)
            UserDefaults.standard.set(remembered.sorted(), forKey: Self.permissionKey)
            return "session"
        }
        return choice
    }
}

struct AssistantSettings: View {
    let developerMode: Bool
    @Binding var promptsExpanded: Bool
    private let service = ConnectedAssistants.shared
    @State private var confirmingInstall = false
    @State private var deleting = false
    @State var toolsExpanded = false
    private var installed: Bool { service.toolReport?.plugin.hasPrefix("Installed locally") == true }
    @FocusState private var setupFocus: String?
    static let prompts = [
        ("Analyze This Video", "Analyze this video in Vidi Studio. Ask which project to use if unclear. For YouTube, first verify its Local Playback Video. Use my saved developer prompts and project language at each step. Save a verbatim timed transcript, then use it with the video for a Markdown summary without timestamps. Use both saved results to describe visuals in gaps between speech and lyrics. Update me after each save."),
        ("All Projects", "List my Vidi Studio projects by name and source type. Ask which local or YouTube project to read, then show its saved transcript, summary and audio descriptions without opening an editor or generating anything."),
        ("Transcript", "Use my saved Vidi Studio Transcript prompt and project language. Listen to the full local video and transcribe only spoken words verbatim, with precise start and end times. Flag unclear speech for review. Show me the draft before saving."),
        ("Descriptions", "Use my saved Vidi Studio Audio Descriptions prompt and project language. Watch the local video and use the saved transcript and summary. Draft concise, present-tense descriptions of visible actions in gaps between speech and sung lyrics. Check the timing before saving."),
        ("Summary", "Use my saved Vidi Studio Summary prompt and project language. Watch the local video and use the saved transcript as context. Start with a Markdown title and summarize the story, actions, setting and key on-screen text without timestamps or time ranges. Show me the draft."),
        ("Refine a scene", "Use my saved Vidi Studio Audio Descriptions prompt. Review 02:30 to 02:45 against the video, transcript and summary. Describe visible expressions and surroundings within the available dialogue gaps. Show me the proposed changes first."),
        ("Proofread", "Use my saved Vidi Studio Transcript prompt. Check the words against the audio, preserve the original speech and timing, and show me proposed spelling corrections before saving."),
        ("Saved Results", "Show my Vidi Studio transcript versions and compare the two latest ones. Keep my current version selected."),
        ("Copy Results", "Copy selected Vidi Studio segments without translating. Ask which version and segments to use, then show me the target languages."),
        ("Copy and Translate", "Translate my saved transcript, summary and audio descriptions in Vidi Studio. Show me the language list and wait for my choice. Keep the original versions and timings."),
        ("Attachment", "Use my saved Vidi Studio Transcript prompt for the attached video. Confirm it matches the chosen local project and its language. Draft verbatim speech with precise start and end times for review.")
    ]
    static func action(_ id: String, _ title: String, _ icon: String, enabled: Bool = true, run: @escaping () -> Void) -> some View {
        let perform = { if enabled { run() } }
        return Button(title, systemImage: icon, action: perform)
            .accessibilityIdentifier(id)
            .contextMenu { Button(title, systemImage: icon, action: perform).disabled(!enabled) }
            .disabled(!enabled)
    }
    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        AccessibilityNotification.Announcement("Copied").post()
    }
    var body: some View {
        Section("Plugin") {
            HStack(spacing: 12) {
                if service.checking || service.toolReport == nil {
                    Text(service.pluginStatus)
                } else if installed {
                    Label {
                        Text(service.toolReport?.cached == true ? "Plugin installed" : "Installed locally · Finish in ChatGPT")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                } else {
                    Text(service.pluginStatus)
                }
                Spacer(minLength: 0)
                if !confirmingInstall && !service.checking {
                    if installed {
                        Self.action("assistant-delete", "Delete Plugin", "trash") {
                            deleting = true
                            confirmingInstall = true
                            setupFocus = "cancel"
                        }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.red)
                        .help("Delete Plugin")
                        .accessibilityLabel("Delete Plugin")
                        .focused($setupFocus, equals: "delete")
                    } else if let label = service.toolReport?.action, !label.isEmpty {
                        Self.action("assistant-install", label, "square.and.arrow.down") {
                            deleting = false
                            confirmingInstall = true
                            setupFocus = "cancel"
                        }.focused($setupFocus, equals: "install")
                    } else {
                        Self.action("assistant-retry", "Retry", "arrow.clockwise") { service.checkTools() }
                    }
                }
            }
            if !service.remembered.isEmpty {
                Text("Always Allow · " + ConnectedAssistants.permissionNames(service.remembered.sorted()))
                    .fixedSize(horizontal: false, vertical: true)
                Self.action("assistant-reset-permissions", "Reset Assistant Permissions", "arrow.counterclockwise") {
                    service.resetPermissions()
                    setupFocus = installed ? "delete" : "install"
                }
            }
            if let error = service.toolReport?.error { Text(error) }
            if confirmingInstall {
                Text(deleting ? "Delete the Vidi Studio plugin and end current access? Your projects will stay on this computer." : "Install Vidi Studio and nine skills for local AI assistants?")
                ViewThatFits(in: .horizontal) {
                    HStack { confirmActions }
                    VStack(alignment: .leading) { confirmActions }
                }
            }
        }
        .onAppear { service.checkTools() }
        .onChange(of: service.checking) { previous, now in
            if previous && !now { setupFocus = installed ? "delete" : "install" }
        }
        Section {
            DisclosureGroup(isExpanded: $toolsExpanded) {
                if let report = service.toolReport {
                    toolList("All Projects", report.library_tools)
                    toolList("Projects with local video", report.editor_tools)
                }
            } label: {
                LabeledContent("MCP tools") { Text(service.toolStatus) }.accessibilityIdentifier("assistant-tools")
            }
            .contextMenu { Toggle("MCP tools", systemImage: "wrench", isOn: $toolsExpanded) }
        }
        Section {
            DisclosureGroup(isExpanded: $promptsExpanded) {
                assistantGrid(Self.prompts.count) { index in
                    let (title, prompt) = Self.prompts[index]
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(title).font(.headline)
                            Spacer(minLength: 4)
                            Self.action("assistant-copy", "Copy", "doc.on.doc") { copy(prompt) }
                                .accessibilityLabel("Copy \(title) prompt")
                        }
                        Text(prompt).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                }
            } label: {
                Text("Suggested prompts").accessibilityIdentifier("assistant-prompts")
            }
            .contextMenu {
                Toggle("Suggested prompts", systemImage: "text.bubble", isOn: $promptsExpanded)
            }
        }
    }
    @ViewBuilder private func toolList(_ label: String, _ names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.headline).accessibilityAddTraits(.isHeader)
            toolRow("Tool", "Description").fontWeight(.semibold)
            ForEach(names, id: \.self) { name in
                let display = name.replacingOccurrences(of: "_", with: " ").capitalized
                    .replacingOccurrences(of: "Ocr", with: "OCR").replacingOccurrences(of: "Openai", with: "OpenAI")
                let description = service.toolReport?.tool_descriptions[name] ?? ""
                let copyName = { copy(name) }
                Button(action: copyName) {
                    toolRow(display, description)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("assistant-tool-" + name)
                .accessibilityLabel("\(display). \(description) Copy tool name.")
                .help("Copy \(name)")
                .contextMenu {
                    Button("Copy Tool Name", systemImage: "doc.on.doc", action: copyName)
                }
                if name != names.last { Divider() }
            }
        }
        .padding(.vertical, 6)
    }

    private func toolRow(_ name: String, _ description: String) -> some View {
        HStack(alignment: .top, spacing: 20) {
            Text(name).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Text(description).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 4)
    }

    private func assistantGrid<Cell: View>(_ count: Int, @ViewBuilder cell: @escaping (Int) -> Cell) -> some View {
        let column = GridItem(.flexible(minimum: 0), spacing: 20, alignment: .topLeading)
        return LazyVGrid(columns: [column, column], alignment: .leading, spacing: 8) {
            ForEach(0..<count, id: \.self) { index in
                cell(index).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    @ViewBuilder private var confirmActions: some View {
        Self.action("assistant-install-cancel", "Cancel", "xmark.circle") {
            confirmingInstall = false
            setupFocus = deleting ? "delete" : "install"
        }.focused($setupFocus, equals: "cancel")
        Self.action("assistant-install-confirm", deleting ? "Delete" : "Install", deleting ? "trash" : "square.and.arrow.down") {
            confirmingInstall = false
            service.checkTools(install: !deleting, remove: deleting)
        }
    }
}
