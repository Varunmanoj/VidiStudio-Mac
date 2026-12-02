import AppKit
import SwiftUI

struct GeminiFilesBrowser: View {
    let studio: StudioModel
    @Environment(\.dismissWindow) private var dismissWindow
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var table = false
    @State private var selection: String?
    @State private var quota: GeminiFileQuota?
    @State private var issue: String?
    @State private var refresh = 0
    @State private var loading = true
    @State private var deleting = false
    @State private var deletionIssue: String?

    private var listing: Bool { loading || (quota == nil && issue == nil) }
    private var selectedFile: GeminiFileRecord? { files.first { $0.id == selection } }
    private var canDelete: Bool { selectedFile != nil && !loading && !deleting && studio.canBrowseGeminiFiles }

    private var files: [GeminiFileRecord] {
        (quota?.files ?? []).filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) ||
                $0.id.localizedCaseInsensitiveContains(query) || $0.mime.localizedCaseInsensitiveContains(query)
        }.sorted { ($0.createdAt ?? "", $0.id) > ($1.createdAt ?? "", $1.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Gemini Files").font(.title2.bold()).accessibilityHeading(.h1)
            if studio.canBrowseGeminiFiles {
                HStack {
                    TextField("Search files", text: $query)
                        .focused($searchFocused)
                        .accessibilityIdentifier("gemini-files-search")
                    Button(action: reload) {
                        HStack(spacing: 6) {
                            Group {
                                if listing {
                                    ProgressView().progressViewStyle(.circular).controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                            }
                            .frame(width: 16, height: 16)
                            .accessibilityHidden(true)
                            Text("Refresh")
                        }
                    }
                        .disabled(listing || deleting)
                    Button("Done", action: close).keyboardShortcut(.cancelAction)
                }
                HStack {
                    Picker("Files layout", selection: $table) {
                        Text("List View").tag(false)
                        Text("Table View").tag(true)
                    }.pickerStyle(.segmented).fixedSize()
                    Spacer()
                    Menu("Actions", systemImage: "ellipsis.circle") {
                        Button("Search files", systemImage: "magnifyingglass") { searchFocused = true }
                            .keyboardShortcut("f")
                        Button("Refresh", systemImage: "arrow.clockwise", action: reload).keyboardShortcut("r")
                            .disabled(listing || deleting)
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            if let selectedFile { confirmDeletion(selectedFile) }
                        }.disabled(!canDelete)
                        Divider()
                        Toggle("List View", systemImage: "list.bullet", isOn: Binding(get: { !table }, set: { if $0 { table = false } }))
                        Toggle("Table View", systemImage: "tablecells", isOn: Binding(get: { table }, set: { if $0 { table = true } }))
                        Divider()
                        Button("Done", systemImage: "xmark", action: close)
                    }
                }
                if let quota {
                    Text("\(quota.files.count.formatted()) file records · \(GeminiFileQuota.size(quota.usedBytes)) of \(GeminiFileQuota.size(quota.projectBytes)) in listed uploads")
                        .foregroundStyle(.secondary)
                }
                fileResults
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                if let deletionIssue {
                    Text(deletionIssue).foregroundStyle(.secondary)
                }
                if let file = selectedFile {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(file.id).textSelection(.enabled)
                            Text([file.mime, file.origin, "Created \(GeminiFileQuota.date(file.createdAt))", "Expires \(file.expiry)"]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                        }.font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("Delete", systemImage: "trash", role: .destructive) { confirmDeletion(file) }
                            .disabled(!canDelete)
                            .accessibilityIdentifier("gemini-files-delete")
                    }
                }
            } else {
                ContentUnavailableView("Personal Gemini key unavailable", systemImage: "key")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 620, maxWidth: .infinity, minHeight: 430, maxHeight: .infinity, alignment: .topLeading)
        .task(id: "\(studio.canBrowseGeminiFiles)-\(DeveloperKeyVerification.shared.revision)-\(refresh)") {
            let revision = DeveloperKeyVerification.shared.revision
            quota = nil
            issue = nil
            guard studio.canBrowseGeminiFiles else { selection = nil; return }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                let value = try await GeminiFilesReader.load(key: studio.settings.apiKey)
                guard !Task.isCancelled, studio.canBrowseGeminiFiles, revision == DeveloperKeyVerification.shared.revision else { return }
                quota = value
                if !value.files.contains(where: { $0.id == selection }) { selection = nil }
            } catch {
                guard !Task.isCancelled, studio.canBrowseGeminiFiles, revision == DeveloperKeyVerification.shared.revision else { return }
                issue = error.localizedDescription
            }
        }
        .onChange(of: studio.canBrowseGeminiFiles ? listing : nil, initial: true) { _, listingState in
            guard let listingState else { return }
            if listingState {
                announce("Loading Gemini Files…")
                return
            }
            announce(issue ?? (files.isEmpty ? "No Gemini files" : "\(files.count.formatted()) Gemini files loaded"))
        }
        .onChange(of: studio.canBrowseGeminiFiles) { _, canBrowse in
            if !canBrowse { quota = nil; issue = nil; selection = nil; deletionIssue = nil }
        }
    }

    @ViewBuilder private var fileResults: some View {
        if listing {
            Text("Loading Gemini Files…").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let issue {
            ContentUnavailableView("Could not load Gemini Files", systemImage: "exclamationmark.triangle", description: Text(issue))
        } else if files.isEmpty {
            ContentUnavailableView(query.isEmpty ? "No Gemini files" : "No matching files", systemImage: "doc.on.doc")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .accessibilityIdentifier("gemini-files-empty")
        } else if table {
            Table(files, selection: $selection) {
                TableColumn("File", value: \.title)
                TableColumn("Size", value: \.size).width(min: 75, ideal: 95)
                TableColumn("Status", value: \.status).width(min: 85, ideal: 102)
                TableColumn("Expires", value: \.expiry)
            }.accessibilityLabel("Gemini Files table")
                .contextMenu(forSelectionType: String.self) { ids in deletionMenu(ids) }
        } else {
            List(files, selection: $selection) { file in
                HStack {
                    Image(systemName: file.mime.hasPrefix("video/") ? "film" : "doc")
                        .accessibilityHidden(true)
                    VStack(alignment: .leading) {
                        Text(file.title)
                        Text("\(file.size) · \(file.status) · Expires \(file.expiry)")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }.tag(file.id).accessibilityElement(children: .combine)
            }.accessibilityLabel("Gemini Files list")
                .contextMenu(forSelectionType: String.self) { ids in deletionMenu(ids) }
        }
    }

    private func deletionMenu(_ ids: Set<String>) -> some View {
        let file = ids.count == 1 ? files.first { ids.contains($0.id) } : nil
        return Button("Delete", systemImage: "trash", role: .destructive) {
            if let file { confirmDeletion(file) }
        }.disabled(file == nil || loading || deleting || !studio.canBrowseGeminiFiles)
    }

    private func confirmDeletion(_ file: GeminiFileRecord) {
        guard !listing, !deleting, studio.canBrowseGeminiFiles else { return }
        let key = studio.settings.apiKey
        let revision = DeveloperKeyVerification.shared.revision
        guard DeletionConfirmation.ask("Delete Gemini File?",
              message: "\(file.title) will be removed from Gemini Files. Any analysis using this file may fail.", action: "Delete"),
              studio.canBrowseGeminiFiles, revision == DeveloperKeyVerification.shared.revision, key == studio.settings.apiKey,
              quota?.files.contains(where: { $0.id == file.id }) == true else { return }
        deletionIssue = nil
        deleting = true
        Task {
            defer { deleting = false }
            do {
                try await GeminiFilesReader.delete(key: key, id: file.id)
                guard studio.canBrowseGeminiFiles, revision == DeveloperKeyVerification.shared.revision, key == studio.settings.apiKey else { return }
                selection = nil
                refresh += 1
                NotificationCenter.default.post(name: .geminiFilesDidChange, object: nil)
                announce("Gemini file deleted")
            } catch {
                guard studio.canBrowseGeminiFiles, revision == DeveloperKeyVerification.shared.revision, key == studio.settings.apiKey else { return }
                deletionIssue = error.localizedDescription
                announce(error.localizedDescription)
            }
        }
    }

    private func announce(_ message: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func reload() {
        guard !loading, !deleting, studio.canBrowseGeminiFiles else { return }
        loading = true
        deletionIssue = nil
        refresh += 1
    }
    private func close() { dismissWindow(id: "gemini-files-browser") }
}
