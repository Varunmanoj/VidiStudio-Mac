import Foundation
import SwiftUI

// These IDs belong to a saved result, never to a provider preference.
struct ProcessingRefs: Codable, Hashable {
    var text: String?
    var timing: String?
    var narration: String?
    var history: [String]?

    func id(for channel: String) -> String? {
        switch channel {
        case "text": text
        case "timing": timing
        case "narration": narration
        default: nil
        }
    }
}

struct ProcessingInput: Codable {
    var language: String
    var version: Int
    var contributors: [SavedAIProcessing]

    var title: String {
        let labels = contributors.map { ($0.channel == "timing" ? "Timing · " : "") + $0.title }
        return (["Version \(version) · " + OutputLanguage.title(language)] + labels).joined(separator: "\n")
    }
}

struct ProcessingStep: Codable {
    var provider: String
    var source: String
    var model: String?
    var returnedModel: String?
    var voice: String?
    var channel: String
    var operation: String
    var createdAt: Double
    var sourceProcessing: [String: ProcessingInput]?
    var sourceResultIDs: [String: String]?
    var segmentIDs: [String]?
    var parentIDs: [String: [String]]?

    var title: String {
        SavedAIProcessing(provider: provider, source: source, model: model, returnedModel: returnedModel, voice: voice).title
    }

    var action: String {
        let name = switch operation {
        case "earlier-version": "Earlier result"
        case "recover-speech": "Speech recovered"
        case "align-transcript", "align-imported-text": "Aligned"
        case "reanalyze-segment", "reanalyze-transcript-segment": "Re-analysed"
        case "rewrite-cue": "Rewritten"
        case "translate-results": "Translated"
        case "synthesize-tts": "Generated"
        case "transcribe": "Transcribed"
        case "save-segments", "save-cues", "save-summary": "Edited"
        default: operation.hasPrefix("import-") ? "Imported" : "Generated"
        }
        return name + " · " + channel.capitalized
    }

    func detail(_ segmentID: String?) -> String {
        if operation == "earlier-version" { return title }
        let date = Date(timeIntervalSince1970: createdAt).formatted(date: .abbreviated, time: .standard)
        let linked = segmentID.flatMap { parentIDs?[$0] }?.count ?? 0
        let origin = linked == 0 ? "" : "\nLinked source segments · \(linked)"
        return title + "\n" + date + origin
    }
}

enum SegmentProvider {
    static func filterID(_ value: String) -> String {
        ["gemini", "vertex-ai", "vertex-express"].contains(value) ? "gemini-developer" : value
    }

    static func title(_ id: String) -> String {
        switch id {
        case "all": "All providers"
        case "gemini", "gemini-developer": "Gemini"
        case "openai": "OpenAI"
        case "connected-assistant": "Connected AI assistant"
        case "mixed": "Mixed"
        case "missing": "Missing audio"
        case "unknown": "Not recorded"
        case "manual": "Manual"
        case "imported": "Imported"
        case "system", "local", "windows-core", "sapi5", "apple": "On-device"
        case "azure": "Azure"
        case "vertex-ai": "Gemini · Vertex AI"
        case "vertex-express": "Gemini · Vertex AI Express"
        case "piper": "Piper"
        case "sarvam": "Sarvam"
        case "elevenlabs": "ElevenLabs"
        default: SavedAIProvider(rawValue: id)?.title ?? "Not recorded"
        }
    }

    static func options(_ values: [String], keeping value: String) -> [(String, String)] {
        let ids = Set(values + [value]).subtracting(["all"])
        return (["all"] + ids.sorted { title($0) < title($1) }).map { ($0, title($0)) }
    }
}

extension SavedLanguageResult {
    var recordedRows: [Segment] {
        kind == "transcript" ? payload.transcript ?? [] : payload.cues ?? []
    }

    /// Read old manifests without writing, verifying a key or consulting today's settings.
    func versionFact(_ channel: String) -> SavedAIProcessing? {
        if let saved = aiProcessing?[channel] { return saved }
        guard channel == "text", processingHistoryVersion == nil, processingSteps?.isEmpty != false,
              state == "saved", ["transcript", "summary", "descriptions"].contains(kind) else { return nil }
        let imported = sourceAsset != nil || payload.youtubeCaptionSource != nil || payload.importedADTranscript != nil
        let fallback = kind == "summary" ? payload.summaryOrigin ?? origin : origin
        let origins = recordedRows.map { $0.origin ?? fallback }
        let values = origins.isEmpty ? [fallback] : origins
        let actors = Set(values.map { value in
            if value == "manual" { return "manual" }
            if ["imported", "imported_modified"].contains(value) || (imported && !["ai", "ai_modified"].contains(value)) { return "imported" }
            return "gemini-developer"
        })
        if actors.contains("gemini-developer") { return SavedAIProcessing(provider: "gemini-developer", source: "legacy") }
        return actors.count == 1 ? SavedAIProcessing(provider: actors.first!, source: "legacy") : nil
    }

    func earlierFact(_ row: Segment, channel: String) -> SavedAIProcessing? {
        let prior = previousAIProcessing?[channel] ?? aiProcessing?[channel]
        if channel == "narration" {
            guard row.audio?.isEmpty == false else { return nil }
            if row.audioOrigin == "imported" { return SavedAIProcessing(provider: "imported", source: "legacy") }
            guard processingHistoryVersion == nil || previousAIProcessing != nil else { return nil }
            let engine = row.resolvedAudioEngine ?? payload.narrationEngine
            let parts = row.audioSettings?.components(separatedBy: "|") ?? []
            let speaker = row.resolvedAudioVoice ?? payload.narrationVoice
            let savedModel = parts.count >= 3 && ["gemini", "openai"].contains(parts[0]) ? parts[2] : nil
            let provider = engine == "gemini" ? "gemini-developer" : engine
            var fact = prior ?? SavedAIProcessing(provider: provider ?? "gemini-developer", source: "legacy")
            if let provider, provider != "gemini-developer", provider != fact.provider {
                fact = SavedAIProcessing(provider: provider, source: "legacy")
            }
            fact.model = savedModel ?? fact.model
            fact.voice = speaker ?? fact.voice
            return fact
        }
        let origin = row.origin ?? self.origin
        if origin == "manual" { return SavedAIProcessing(provider: "manual", source: "legacy") }
        if ["imported", "imported_modified"].contains(origin) ||
            ((sourceAsset != nil || payload.youtubeCaptionSource != nil) && !["ai", "ai_modified"].contains(origin)) {
            return SavedAIProcessing(provider: "imported", source: "legacy")
        }
        if let label = previousAIProcessing?["text"] { return label.source == "assigned" ? nil : label }
        guard processingHistoryVersion == nil, processingSteps?.isEmpty != false else { return nil }
        return aiProcessing?["text"] ?? SavedAIProcessing(provider: "gemini-developer", source: "legacy")
    }

    func contributor(_ row: Segment, channel: String) -> String {
        if channel == "narration", row.audio?.isEmpty != false { return "missing" }
        if let ref = row.processing?.id(for: channel), let step = processingSteps?[ref] {
            return SegmentProvider.filterID(step.provider)
        }
        return SegmentProvider.filterID(earlierFact(row, channel: channel)?.provider ?? "unknown")
    }

    var analysisProviders: Set<SavedAIProvider> {
        guard state == "saved", ["transcript", "descriptions", "summary"].contains(kind) else { return [] }
        if processingSteps?.isEmpty != false || recordedRows.isEmpty && kind != "summary" {
            return analysisProvider.map { [$0] } ?? []
        }
        var providers = Set<SavedAIProvider>()
        let refs = kind == "summary" ? [processing] : recordedRows.map(\.processing)
        for row in refs {
            for id in [row?.text, row?.timing].compactMap({ $0 }) {
                if let step = processingSteps?[id], let provider = SavedAIProvider(rawValue: SegmentProvider.filterID(step.provider)) {
                    providers.insert(provider)
                }
            }
        }
        if recordedRows.contains(where: { contributor($0, channel: "text") == "unknown" }) {
            let legacy = previousAIProcessing?["text"] ?? aiProcessing?["text"]
            providers.insert(legacy.flatMap { SavedAIProvider(rawValue: $0.provider) } ?? .unknown)
        }
        return providers
    }

    func providerSummary(_ channel: String, project: StudioProject) -> String? {
        guard kind != "summary", !recordedRows.isEmpty else { return nil }
        var totals = SegmentProcessingTotals()
        var labels: [String: String] = [:]
        for row in recordedRows {
            let provider: String
            let label: String
            if channel == "narration" && !(row.audio.map { project.hasFile($0) } ?? false) {
                provider = "missing"
                label = ""
            } else if let id = row.processing?.id(for: channel), let step = processingSteps?[id] {
                provider = step.provider
                label = labels[id] ?? AIModelDisplay.label(provider: provider, model: step.model,
                                                          returned: step.returnedModel, voice: step.voice)
                labels[id] = label
            } else {
                let fact = earlierFact(row, channel: channel)
                provider = fact?.provider ?? "unknown"
                label = AIModelDisplay.label(provider: provider, model: fact?.model, returned: fact?.returnedModel, voice: fact?.voice)
            }
            totals.add(provider: SegmentProvider.title(SegmentProvider.filterID(provider)), model: label)
        }
        return totals.title
    }

    var timingLabel: String { kind == "transcript" ? "Transcript timing" : "Description timing" }

    func savedProcessing(_ channel: String, project: StudioProject) -> String {
        providerSummary(channel, project: project) ?? versionFact(channel)?.title ?? SavedAIProvider.unknown.title
    }
}

extension StudioProject {
    func processingResult(_ kind: String, language: String) -> SavedLanguageResult? {
        let id = activeLanguageResultID(kind, language: language)
        return savedLanguageResults.first {
            $0.kind == kind && $0.state == "saved" && $0.language == language && $0.id == id
        }
    }

    /// Only saved work from the displayed language belongs in the Overview card.
    var overviewProcessing: [(label: String, value: String)] {
        var rows: [(String, String)] = []
        for (kind, label) in [("transcript", "Transcript text"), ("summary", "Summary"), ("descriptions", "Description text")] {
            let result = processingResult(kind, language: overviewLanguageCode)
            rows.append((label, result?.savedProcessing("text", project: self) ?? "No saved result"))
            if let result, result.processingSteps != nil, let timing = result.providerSummary("timing", project: self) {
                rows.append((result.timingLabel, timing))
            }
            if kind == "descriptions" {
                let audio = result?.showsNarrationProvider == true ? result?.savedProcessing("narration", project: self) : nil
                rows.append(("Narration audio", audio ?? "No saved result"))
            }
        }
        return rows
    }
}

struct InspectorProcessingHistory: View {
    let result: SavedLanguageResult
    let selectedID: String?
    private var task: String {
        switch result.kind {
        case "descriptions": "Description"
        case "summary": "Summary"
        default: "Transcript"
        }
    }

    var body: some View {
        ForEach(["transcript", "summary"], id: \.self) { kind in
            if result.kind != kind, let input = result.sourceProcessing?[kind] {
                ProviderInformationRow(label: task + " source · " + SavedLanguageResult.kindTitle(kind), value: input.title)
            }
        }
        if result.kind == "summary" {
            history(result.processing, heading: "Summary history")
        } else if let selectedID, let index = result.recordedRows.firstIndex(where: { $0.id == selectedID }) {
            history(result.recordedRows[index].processing, heading: "\(task) segment \(index + 1) history")
        }
    }

    @ViewBuilder private func history(_ refs: ProcessingRefs?, heading: String) -> some View {
        let ids = refs?.history ?? []
        Text(heading).font(.caption.bold()).accessibilityAddTraits(.isHeader)
        if ids.isEmpty {
            let row = result.recordedRows.first { $0.id == selectedID }
            if let fact = row.flatMap({ result.earlierFact($0, channel: "text") }) ?? result.versionFact("text") {
                ProviderInformationRow(label: "Earlier result · Text", value: fact.title)
            } else {
                Text("Not recorded").foregroundStyle(.secondary)
            }
            if let row, let voice = result.earlierFact(row, channel: "narration") {
                ProviderInformationRow(label: "Earlier result · Narration", value: voice.title)
            }
        }
        ForEach(ids, id: \.self) { id in
            if let step = result.processingSteps?[id] {
                ProviderInformationRow(label: step.action, value: step.detail(selectedID))
                if step.channel == "text" {
                    ForEach(["transcript", "summary"], id: \.self) { kind in
                        if let input = step.sourceProcessing?[kind], result.kind != kind,
                           step.sourceResultIDs?[kind] != result.sourceResultIDs?[kind] {
                            ProviderInformationRow(label: task + " earlier source · " + SavedLanguageResult.kindTitle(kind), value: input.title)
                        }
                    }
                }
            }
        }
    }
}

func ProviderInformationRow(label: String, value: String) -> InspectorInformationRow {
    InspectorInformationRow(label: label, value: ProviderDisplay.marked(value), spokenValue: value)
}
