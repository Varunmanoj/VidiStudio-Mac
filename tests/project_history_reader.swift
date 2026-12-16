import Foundation

/// Read-only. Exercise StudioModel's actual decoder and Inspector/filter data for
/// an earlier Store or Mac library without invoking a service or rewriting files.
@main
struct ProjectHistoryReader {
    @MainActor
    static func main() throws {
        precondition(AIModelDisplay.name("models/gemini-3.5-transcribe") == "Gemini 3.5 Transcribe")
        precondition(AIModelDisplay.name("gemini-2.5-flash-lite-preview-tts") == "Gemini 2.5 Flash-Lite TTS — Preview")
        precondition(AIModelDisplay.name("gpt-transcribe") == "GPT Transcribe")
        precondition(AIModelDisplay.name("gpt-6.3-astra") == "GPT-6.3 Astra")
        precondition(AIModelDisplay.name("gpt-realtime-2.1-mini") == "GPT Realtime 2.1 Mini")
        precondition(AIModelDisplay.name("My archived model") == "My archived model")
        precondition(AIModelDisplay.active("Gemini", model: "gemini-3.5-transcribe") == "Gemini 3.5 Transcribe")
        precondition(AIModelDisplay.active("OpenAI", model: "gpt-6.3-astra") == "OpenAI · GPT-6.3 Astra")
        precondition(AIModelDisplay.label(provider: "openai", model: "gpt-6.3-astra", returned: "gpt-6.3-astra", voice: "marin") == "GPT-6.3 Astra · Marin")
        var totals = SegmentProcessingTotals()
        totals.add(provider: "Gemini", model: "Gemini 3.5 Transcribe")
        totals.add(provider: "OpenAI", model: "GPT Transcribe")
        totals.add(provider: "OpenAI", model: "GPT-6.3 Astra")
        totals.add(provider: "OpenAI", model: "GPT Transcribe")
        precondition(totals.title == "Gemini · 1 segment\nGemini 3.5 Transcribe\nOpenAI · 3 segments\n2 with GPT Transcribe\n1 with GPT-6.3 Astra")
        var files = 0, versions = 0, inherited = 0, priorLabels = 0, steps = 0
        for path in CommandLine.arguments.dropFirst() {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            let manifest = folder.appendingPathComponent("project.json")
            let before = try Data(contentsOf: manifest)
            guard let project = StudioModel.loadProject(at: folder) else { fatalError("Unreadable project \(files + 1)") }
            let info = ProjectVideoInformation(project: project)
            precondition([info.frameRate, info.resolution, info.videoCodec, info.videoBitRate, info.color, info.audio, info.container]
                .allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, "Missing media label or fallback")
            if project.width > 0 && project.height > 0 {
                precondition(info.resolution == "\(project.width) × \(project.height)", "Original resolution")
            }
            let filters = project.projectFilterAIProviders
            let cards = project.overviewProcessing
            precondition(cards.filter { !$0.label.hasSuffix(" timing") }.map(\.label) ==
                ["Transcript text", "Summary", "Description text", "Narration audio"])
            for row in cards {
                precondition(!row.value.isEmpty && !row.value.contains("gpt-") && !row.value.contains("gemini-"))
            }
            for version in project.savedLanguageResults where version.state == "saved" && version.kind != "adAudio" {
                versions += 1
                let fact = version.versionFact("text")
                if version.processingSteps?.isEmpty != false {
                    if let saved = version.aiProcessing?["text"] {
                        precondition(fact?.title == saved.title)
                        priorLabels += 1
                    } else if fact?.source == "legacy" && fact?.provider == "gemini-developer" {
                        precondition(filters.contains(.geminiDeveloper))
                        inherited += 1
                    }
                }
                for channel in ["text", "timing", "narration"] {
                    if let label = version.providerSummary(channel, project: project) {
                        precondition(label.contains(" segment") && !label.contains("gpt-") && !label.contains("gemini-"))
                    }
                    for row in version.recordedRows {
                        if let id = row.processing?.id(for: channel) {
                            let step = version.processingSteps?[id]
                            precondition(step != nil)
                            precondition(version.contributor(row, channel: channel) == SegmentProvider.filterID(step!.provider))
                            steps += 1
                        }
                        if version.processingSteps == nil, channel == "text",
                           !["imported", "manual", "imported_modified"].contains(row.origin ?? version.origin),
                           fact?.provider == "gemini-developer", version.sourceAsset == nil {
                            precondition(version.contributor(row, channel: channel) == "gemini-developer")
                        }
                    }
                }
            }
            let after = try Data(contentsOf: manifest)
            precondition(before == after)
            files += 1
        }
        precondition(files > 0 && versions > 0)
        print("PASS \(files) read-only projects, \(versions) saved analysis versions, \(inherited) default Gemini labels, \(priorLabels) earlier labels, \(steps) current step references")
    }
}