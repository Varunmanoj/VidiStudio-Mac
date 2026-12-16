import Foundation

/// Presentation only. Always send, save and compare the original model IDs.
enum AIModelDisplay {
    static func name(_ identifier: String) -> String {
        let key = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let leaf = key.split(separator: "/").last.map(String.init) ?? key
        let lower = leaf.lowercased()
        guard lower.hasPrefix("gemini-") || lower.hasPrefix("gpt-") else { return key }

        var parts = lower.replacingOccurrences(of: "flash-lite", with: "flashlite")
            .replacingOccurrences(of: "custom-tools", with: "customtools").split(separator: "-").map(String.init)
        let gemini = parts.removeFirst() == "gemini"
        var name = gemini ? "Gemini" : "GPT"
        if !gemini, let version = parts.first, version.first?.isNumber == true {
            name += "-" + parts.removeFirst()
        }
        var qualifiers: [String] = []
        for part in parts {
            switch part {
            case "preview", "latest": qualifiers.append(part.capitalized)
            case "exp", "experimental": qualifiers.append("Experimental")
            case "customtools": qualifiers.append("Custom Tools")
            case "flashlite": name += " Flash-Lite"
            case "tts", "stt", "api": name += " " + part.uppercased()
            default: name += " " + (part.first?.isNumber == true ? part : part.capitalized)
            }
        }
        return qualifiers.isEmpty ? name : name + " — " + qualifiers.joined(separator: ", ")
    }

    static func label(provider: String, model: String?, returned: String?, voice: String?) -> String {
        var names: [String] = []
        for value in [model, returned].compactMap({ $0 }).map(name) where !value.isEmpty && !names.contains(value) {
            names.append(value)
        }
        if let voice, !voice.isEmpty { names.append(provider == "openai" ? voice.capitalized : voice) }
        return names.joined(separator: " · ")
    }

    static func active(_ provider: String, model: String?) -> String {
        guard let model, !model.isEmpty else { return provider }
        let title = name(model)
        return title.hasPrefix(provider + " ") ? title : provider + " · " + title
    }
}

/// The opt-in Gemini action ranks numeric releases only within a task's eligible
/// catalog. Break ties by ID so both desktops agree even if the API order differs.
enum GeminiModelVersion {
    static func latest(_ choices: [String]) -> String? {
        func rank(_ id: String) -> (Int, Int, Int) {
            let leaf = String(id.split(separator: "/").last ?? "")
            let parts = leaf.dropFirst("gemini-".count).prefix { $0.isNumber || $0 == "." }
                .split(separator: ".").prefix(3).map { Int($0) ?? 0 } + [0, 0, 0]
            return (parts[0], parts[1], parts[2])
        }
        return choices.min { lhs, rhs in
            let a = rank(lhs), b = rank(rhs)
            return a == b ? lhs < rhs : a > b
        }
    }
}

/// Count the current contribution to one channel, never the number of API calls or history entries.
struct SegmentProcessingTotals {
    private var counts: [String: [String: Int]] = [:]

    mutating func add(provider: String, model: String) {
        counts[provider, default: [:]][model, default: 0] += 1
    }

    var title: String {
        counts.keys.sorted().map { provider in
            let models = counts[provider] ?? [:]
            let total = models.values.reduce(0, +)
            var lines = ["\(provider) · \(total) " + (total == 1 ? "segment" : "segments")]
            for (name, count) in models.sorted(by: { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }) {
                if name.isEmpty {
                    if models.count > 1 { lines.append("\(count) without a recorded model") }
                } else {
                    lines.append(models.count > 1 ? "\(count) with \(name)" : name)
                }
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n")
    }
}

/// Display only. Keep provider identifiers and accessibility labels free of icon characters.
enum ProviderDisplay {
    static func inherited(_ id: String) -> String {
        id == "openai" ? "Use default (OpenAI)" : "Use default (Gemini)"
    }

    static func symbol(_ id: String, fallback: String) -> String {
        switch id {
        case "gemini", "gemini-developer": "sparkle"
        case "openai": "circle.circle"
        default: fallback
        }
    }

    static func marked(_ label: String) -> String {
        label.components(separatedBy: "\n").map { line in
            var text = line
            for (name, icon) in [("Gemini", "✦"), ("OpenAI", "◎")] {
                if let match = text.range(of: name) { text.insert(contentsOf: icon + " ", at: match.lowerBound) }
            }
            return text
        }.joined(separator: "\n")
    }
}
