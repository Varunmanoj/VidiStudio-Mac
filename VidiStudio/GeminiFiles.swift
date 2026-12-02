import AppKit
import Foundation
import SwiftUI

struct GeminiFileRecord: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let mime: String
    let state: String
    let source: String
    let sizeBytes: Int64?
    let createdAt: String?
    let expiresAt: String?

    var status: String {
        switch state {
        case "ACTIVE": "Ready"
        case "PROCESSING": "Processing"
        case "FAILED": "Failed"
        default: "Unknown"
        }
    }
    var size: String { GeminiFileQuota.size(sizeBytes) }
    var expiry: String { GeminiFileQuota.date(expiresAt, fallback: "No expiry reported") }
    var origin: String {
        switch source {
        case "UPLOADED": "Uploaded"
        case "REGISTERED": "Registered"
        case "GENERATED": "Generated"
        default: "Unknown"
        }
    }
}

struct GeminiFileQuota: Decodable, Sendable {
    let files: [GeminiFileRecord]
    let perFileBytes: Int64
    let projectBytes: Int64
    let usedBytes: Int64?
    let availableBytes: Int64?
    let retentionHours: Int
    let nextExpiry: String?
    let checkedAt: String

    static func size(_ bytes: Int64?) -> String {
        guard let bytes else { return "Unavailable" }
        if bytes == 0 { return "0 bytes" }
        if bytes >= 1 << 30 {
            return (Double(bytes) / Double(1 << 30)).formatted(.number.precision(.fractionLength(0...2))) + " GiB"
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }

    static func date(_ raw: String?, fallback: String = "Unavailable") -> String {
        guard let raw,
              let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw))
                ?? (try? Date.ISO8601FormatStyle().parse(raw)) else { return fallback }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    var rows: [(String, String)] {
        [
            ("Local video limit", ByteCountFormatter.string(fromByteCount: perFileBytes, countStyle: .decimal)),
            ("Standard project quota", Self.size(projectBytes)),
            ("Stored uploads", Self.size(usedBytes)),
            ("Estimated space remaining", Self.size(availableBytes)),
            ("File records", files.count.formatted()),
            ("Uploaded file retention", "\(retentionHours) hours"),
            ("Next reported expiry", Self.date(nextExpiry, fallback: "None reported")),
            ("Last checked", Self.date(checkedAt))
        ]
    }
}

extension StudioModel {
    var canBrowseGeminiFiles: Bool {
        settings.aiProvider == "developer" && DeveloperKeyVerification.shared.accepts(settings.apiKey)
    }
}

enum GeminiFilesReader {
    private struct Response: Decodable, Sendable {
        let geminiFiles: GeminiFileQuota?
        let geminiFilesError: Bool?
        let geminiFileDeleted: Bool?
        let message: String?
    }
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String = "Could not load Gemini Files. Try again.") { errorDescription = message }
    }

    static func load(key: String) async throws -> GeminiFileQuota {
        guard let quota = try await request(key: key, arguments: ["gemini-files"]).geminiFiles else { throw Failure() }
        return quota
    }

    static func delete(key: String, id: String) async throws {
        guard try await request(key: key, arguments: ["gemini-files-delete", "--name", id]).geminiFileDeleted == true else {
            throw Failure("Could not delete the Gemini file. Try again.")
        }
    }

    private static func request(key: String, arguments: [String]) async throws -> Response {
        try await Task.detached {
            guard let executable = Bundle.main.resourceURL?.appendingPathComponent("Engine/vidistudio-engine") else {
                throw Failure()
            }
            let process = Process(), output = Pipe()
            process.executableURL = executable
            process.arguments = arguments
            var environment = ProcessInfo.processInfo.environment
            environment["VIDISTUDIO_API_KEY"] = key
            process.environment = environment
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let bytes = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw Failure() }
            for line in bytes.split(separator: 10) {
                guard let response = try? JSONDecoder().decode(Response.self, from: Data(line)) else { continue }
                if response.geminiFiles != nil || response.geminiFileDeleted == true { return response }
                if response.geminiFilesError == true { throw Failure(response.message ?? "Could not load Gemini Files. Try again.") }
            }
            throw Failure()
        }.value
    }
}

extension Notification.Name {
    static let geminiFilesDidChange = Self("VidiStudioGeminiFilesDidChange")
}

struct GeminiFilesSettingsSection: View {
    let studio: StudioModel
    @Environment(\.openWindow) private var openWindow
    @State private var quota: GeminiFileQuota?
    @State private var issue: String?
    @State private var refresh = 0

    var body: some View {
        if studio.canBrowseGeminiFiles {
            Section("Gemini Files") {
                if let quota {
                    ForEach(quota.rows, id: \.0) { label, value in
                        LabeledContent(label, value: value)
                    }
                } else if let issue {
                    Text(issue).foregroundStyle(.secondary)
                } else {
                    ProgressView("Checking Files quota…")
                }
                Button("Browse Gemini Files…", systemImage: "doc.on.doc") {
                    if studio.canBrowseGeminiFiles { openWindow(id: "gemini-files-browser") }
                }
            }
            .onChange(of: issue) { _, message in
                if let message {
                    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                        userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .geminiFilesDidChange)) { _ in refresh += 1 }
            .task(id: "\(DeveloperKeyVerification.shared.revision)-\(refresh)") {
                quota = nil
                issue = nil
                let revision = DeveloperKeyVerification.shared.revision
                do {
                    let result = try await GeminiFilesReader.load(key: studio.settings.apiKey)
                    if !Task.isCancelled && studio.canBrowseGeminiFiles && revision == DeveloperKeyVerification.shared.revision {
                        quota = result
                    }
                } catch {
                    if !Task.isCancelled && studio.canBrowseGeminiFiles && revision == DeveloperKeyVerification.shared.revision {
                        issue = error.localizedDescription
                    }
                }
            }
        }
    }
}
