import SwiftUI

private struct TestSettings {
    var vertexProject = "on"
    var vertexBucket = "bucket"
    var aiProvider = "developer"
    var hasApiKey = false
    var models = ["summary": "saved"]
    // SELECT_PROJECT
}

// PRODUCTION_POLICY

private final class TestStudio {
    var settings = TestSettings()
    var apiKeyVerified: Bool?
    var geminiModelsLoaded = false
    struct Option { let name: String; var capability: String? = nil }
    typealias GeminiModelOption = Option
    var availableGeminiModels = (VertexModelPolicy.bundled?.preferred.values.flatMap { $0 } ?? []).map { Option(name: $0) }
    // TASK_MODELS
    // CAN_CHOOSE
}

@main private struct PickerTests {
    let studio = TestStudio()
    // BIND_MODEL

    @MainActor static func main() {
        for id in ["gemini-pro-latest", "models/gemini-flash-latest", "GEMINI-FLASH-LITE-LATEST"] {
            precondition(VertexModelPolicy.isRollingAlias(id))
        }
        for id in ["gemini-3.8-pro", "gemini-3.5-flash-lite", "gemini-4-neon"] {
            precondition(!VertexModelPolicy.isRollingAlias(id))
        }
        let form = Self()
        let studio = form.studio
        let arguments = Array(CommandLine.arguments.dropFirst())
        for index in stride(from: 0, to: arguments.count, by: 2) {
            let policy = VertexModelPolicy.bundled!
            let row = policy.projectModelGroups.flatMap(\.rows).first { $0.id == arguments[index] }!
            precondition(row.stage == arguments[index + 1])
            let binding = form.modelBinding(row)
            let compatible = policy.preferred[policy.stages[row.stage] ?? "multimodal"]!.first!
            studio.settings.aiProvider = "developer"
            studio.settings.models[row.id] = "saved"
            for (key, verified, loaded) in [(false, true, true), (true, nil, false), (true, false, true), (true, true, false)] as [(Bool, Bool?, Bool)] {
                studio.settings.hasApiKey = key
                studio.apiKeyVerified = verified
                studio.geminiModelsLoaded = loaded
                binding.wrappedValue = compatible
                precondition(!studio.canChooseDeveloperModels && binding.wrappedValue == "saved", row.id)
            }
            studio.apiKeyVerified = true
            studio.geminiModelsLoaded = true
            binding.wrappedValue = "unsupported"
            precondition(binding.wrappedValue == "saved", row.id)
            binding.wrappedValue = compatible
            precondition(studio.canChooseDeveloperModels && binding.wrappedValue == compatible, row.id)
            studio.settings.aiProvider = "vertex"
            precondition(!studio.canChooseDeveloperModels, row.id)
        }

        let suite = "ModelPickerTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = VertexProjectAvailability(defaults: defaults)
        let old = state.begin("on"), current = state.begin("on")
        state.finish("on", current, enabled: true, catalog: ["current"])
        state.finish("on", old, enabled: true, catalog: ["stale"])
        precondition(state.catalogs["on"] == ["current"] && state.catalogs["off"] == nil)
        studio.settings.selectVertexProject("off")
        precondition(studio.settings.vertexBucket.isEmpty)
        let pending = state.begin("off")
        precondition(state.catalogs["off"] == nil)
        state.finish("off", pending, enabled: false)
        precondition(state.catalogs["off"] == nil)
        studio.settings.vertexBucket = "other-bucket"
        studio.settings.selectVertexProject("")
        precondition(studio.settings.vertexBucket.isEmpty && studio.settings.vertexProject.isEmpty)
        let retry = state.begin("on")
        precondition(state.catalogs["on"] == nil)
        state.finish("on", retry, enabled: nil)
        precondition(state.catalogs["on"] == nil)
    }
}
