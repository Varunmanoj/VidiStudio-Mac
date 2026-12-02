import AppKit
import SwiftUI

@MainActor @Observable
final class BillingAccount {
    struct NarrationChoices: Codable {
        let models: [String]
        let voices: [String: String]
        let voicesByModel: [String: [String: String]]?

        func voices(for model: String) -> [String: String] { voicesByModel?[model] ?? voices }
    }
    private struct Catalog: Decodable {
        let analysis: [String: [String]]
        let narration: [String: NarrationChoices]
        let speechTranscription: [String]?
    }
    static let shared = BillingAccount()
    private(set) var displayName = ""
    private(set) var email = ""
    private(set) var phone = ""
    private(set) var signedIn = false
    private(set) var accountStatusKnown = false
    private(set) var sarvamAvailable = false
    private(set) var elevenLabsAvailable = false
    private var monthlyPlan = false
    private var accountVoiceProviders = ""
    private var models: [String:String] = [:]
    private var catalog: Catalog?
    private(set) var busy = false
    private(set) var summary = "Checking account…"
    private(set) var details = ""
    var activity = ""
    private(set) var creditBalance: (available: Int, refreshed: Date)?
    private(set) var balanceIsStale = false

    private var revision: String?
    private var generation = 0
    private var monitor: Task<Void, Never>?

    func startMonitoring() {
        guard monitor == nil else { return }
        monitor = Task {
            while !Task.isCancelled {
                if let revision, !busy {
                    await perform("account-watch", revision: revision)
                } else {
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    func stopMonitoring() {
        monitor?.cancel()
        monitor = nil
    }

    func perform(_ command: String, revision observedRevision: String? = nil) async {
        guard !busy else { return }
        let watching = observedRevision != nil
        if !watching {
            generation += 1
            busy = true
        }
        let requestGeneration = generation
        defer { if !watching { busy = false } }
        do {
            let data = try await Task.detached {
                let process = Process(), pipe = Pipe()
                process.executableURL = Bundle.main.resourceURL?.appendingPathComponent("Engine/vidistudio-engine")
                process.arguments = [command] + (observedRevision.map { ["--wallet-revision", $0] } ?? [])
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
                return data
            }.value
            guard generation == requestGeneration, !Task.isCancelled else { return }
            for line in data.split(separator: 10) {
                guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      let account = event["billing"] as? [String: Any] else { continue }
                accountStatusKnown = true
                signedIn = account["signedIn"] as? Bool == true
                let profile = signedIn ? account["profile"] as? [String: String] : nil
                displayName = profile?["name"] ?? ""
                email = profile?["email"] ?? ""
                phone = profile?["phone"] ?? ""
                let enabled = account["enabled"] as? [String: Bool] ?? [:]
                let catalogue = account["models"] as? [String:Any] ?? [:]
                revision = signedIn ? account["revision"] as? String : nil
                let funded = signedIn && (account["available"] as? Int ?? 0) > 0
                catalog = funded ? (account["managedCatalog"].flatMap { try? JSONSerialization.data(withJSONObject: $0) })
                    .flatMap { try? JSONDecoder().decode(Catalog.self, from: $0) } : nil
                models = funded ? catalogue.compactMapValues { $0 as? String }.filter { enabled[$0.key] == true } : [:]
                sarvamAvailable = funded && enabled["narration"] == true
                monthlyPlan = signedIn && account["plan"] as? String == "Monthly"
                let accountVoiceFlags = [enabled["geminiNarration"] == true, enabled["narration"] == true,
                                         monthlyPlan && enabled["elevenlabs"] == true]
                accountVoiceProviders = zip(Self.voiceProviders, accountVoiceFlags)
                    .compactMap { provider, enabled in enabled ? provider.1 : nil }.joined(separator: ", ")
                elevenLabsAvailable = funded && enabled["elevenlabs"] == true && monthlyPlan
                guard signedIn else {
                    summary = "Signed out · Personal providers and device voices available"
                    details = ""; activity = ""; creditBalance = nil; balanceIsStale = false
                    continue
                }
                guard let available = account["available"] as? Int else { throw CocoaError(.fileReadCorruptFile) }
                let refreshed = Date(timeIntervalSince1970: (account["refreshed"] as? Double ?? 0) / 1000)
                summary = Self.credits(available)
                creditBalance = (available, refreshed)
                balanceIsStale = false
                details = ([account["plan"] as? String ?? ""] + (account["history"] as? [[String:Any]] ?? []).prefix(10).map {
                    "\($0["type"] as? String ?? "") · \(Self.credits($0["amount"] as? Int ?? 0)) credits"
                }).joined(separator:"\n")
            }
        } catch {
            guard generation == requestGeneration, !Task.isCancelled else { return }
            models = [:]
            catalog = nil
            sarvamAvailable = false
            elevenLabsAvailable = false
            if revision != nil { revision = "refresh" }
            balanceIsStale = creditBalance != nil
            summary = creditBalance.map {
                "\(Self.credits($0.available)) · Last refreshed · \($0.refreshed.formatted())"
            } ?? "Balance unavailable"
            if watching { try? await Task.sleep(for: .seconds(5)) }
        }
    }
    var hasAvailableCredits: Bool { signedIn && (creditBalance?.available ?? 0) > 0 }
    var needsSignInOrCredits: Bool {
        accountStatusKnown && (!signedIn || (!balanceIsStale && creditBalance?.available == 0))
    }
    static func credits(_ value:Int) -> String { (Double(value)/1000).formatted() }
    func managedModel(_ settings: StudioSettings) -> String? {
        managedAnalysisOptions(settings).first
    }
    func managedAnalysisOptions(_ settings: StudioSettings) -> [String] {
        guard settings.aiProvider == "vidi" else { return [] }
        return catalog?.analysis["gemini"] ?? models["gemini"].map { [$0] } ?? []
    }
    var speechTranscriptionModels: [String] { catalog?.speechTranscription ?? [] }
    func narrationChoices(_ engine: String) -> NarrationChoices? {
        guard let choices = catalog?.narration[engine], !choices.models.isEmpty, !choices.voices.isEmpty else { return nil }
        return choices
    }
    static let voiceProviders = [("gemini", "Gemini"), ("sarvam", "Sarvam"), ("elevenlabs", "ElevenLabs")]
    var eligibleVoiceProviders: [(String, String)] {
        Self.voiceProviders.filter { narrationChoices($0.0) != nil }
    }
    func providerNames(_ settings: StudioSettings) -> (analysis: String, narration: String) {
        let analysis = settings.aiProvider == "vertex" ? "Vertex AI" : "Gemini"
        let narration = switch settings.ttsMode {
        case "vidi": accountVoiceProviders.isEmpty ? "Unavailable" : accountVoiceProviders
        case "gemini": "Gemini"
        case "sarvam": "Sarvam"
        case "elevenlabs": "ElevenLabs"
        default: "On device"
        }
        return (analysis, narration)
    }
    var showsElevenLabsPlanRequirement: Bool {
        signedIn && !balanceIsStale && (creditBalance?.available ?? 0) > 0 && !monthlyPlan
    }
    func managedNarration(_ settings: StudioSettings, youtube: Bool = false) -> [String: String]? {
        guard settings.ttsMode == "vidi" else { return nil }
        let engine = settings.managedNarrationEngine
        guard let choices = narrationChoices(engine), let first = choices.models.first else { return nil }
        let modelKey = youtube && engine == "gemini" ? "narration.gemini.model.youtube" : "narration." + engine + ".model"
        let savedModel = settings.managedSelections?[modelKey]
        let model = savedModel.flatMap { choices.models.contains($0) ? $0 : nil } ?? first
        let voices = choices.voices(for: model)
        guard let firstVoice = voices.keys.sorted().first else { return nil }
        let voice = settings.managedSelections?["narration." + engine + ".voice"]
        return [
            "provider": engine == "gemini" ? "gemini_tts" : engine,
            "model": model,
            "voice": voice.flatMap { voices[$0] == nil ? nil : $0 } ?? firstVoice
        ]
    }
    func funding(_ settings: StudioSettings, googleCloudAnalysis: Bool = false) -> (String,String) {
        let ai = settings.aiProvider == "vertex" ? (settings.vertexAuth == "express" ? "Vertex express" : "Vertex " + settings.vertexProject) : "Gemini"
        let unavailable: String
        if balanceIsStale || creditBalance == nil {
            unavailable = "Credit balance unavailable"
        } else if let balance = creditBalance, balance.available <= 0 {
            unavailable = "No available credits"
        } else {
            unavailable = "Vidi credits unavailable for this provider"
        }
        let analysis: String
        if googleCloudAnalysis {
            analysis = "Vertex AI · Your Google Cloud project"
        } else if settings.aiProvider == "vidi", !signedIn {
            analysis = "Vidi Account"
        } else if settings.aiProvider != "vidi", settings.hasApiKey {
            analysis = ai + (settings.aiProvider == "vertex" && settings.vertexAuth != "express" ? " · Your Google Cloud project" : " · Your API key")
        } else if let model = managedModel(settings) {
            analysis = "Gemini · Vidi credits · " + model
        } else {
            analysis = settings.aiProvider == "vidi" ? ai + " · " + unavailable
                : signedIn ? ai + " · Personal credentials required" : ai
        }
        let voice: String
        switch settings.ttsMode {
        case "sarvam":
            voice = "Sarvam" + (settings.hasSarvamApiKey ? " · Your API key" : signedIn ? " · Personal credentials required" : "")
        case "elevenlabs":
            voice = "ElevenLabs" + (!settings.elevenlabsApiKey.isEmpty ? " · Your API key" : signedIn ? " · Personal credentials required" : "")
        case "gemini":
            voice = "Gemini voices" + (settings.hasApiKey ? " · Personal connection" : signedIn ? " · Personal credentials required" : "")
        case "vidi":
            let engine = settings.managedNarrationEngine
            let name = Self.voiceProviders.first(where: { $0.0 == engine })?.1 ?? "Gemini"
            let status = narrationChoices(engine) != nil ? "Vidi credits" : engine == "elevenlabs" && showsElevenLabsPlanRequirement ? "Monthly plan required" : unavailable
            voice = signedIn ? name + " · " + status : "Vidi Account"
        default:
            voice = "On device · Free"
        }
        return (analysis, voice)
    }
}

struct CreditSettingsChoice: View {
    @Bindable var studio: StudioModel
    let title: String
    let key: String
    let options: [(String, String)]
    var unavailableSelection: String? = nil

    var body: some View {
        let choice = Binding<String>(get: {
            let saved = key == "narration.provider" ? studio.settings.managedNarrationEngine : studio.settings.managedSelections?[key] ?? ""
            return options.first(where: { $0.0 == saved })?.0 ?? (unavailableSelection == nil ? options.first?.0 : nil) ?? ""
        }, set: { value in
            let account = BillingAccount.shared
            guard !studio.busy, account.signedIn, !account.balanceIsStale,
                  let balance = account.creditBalance, balance.available > 0,
                  options.contains(where: { $0.0 == value }) else { return }
            var selections = studio.settings.managedSelections ?? [:]
            selections[key] = value
            studio.settings.managedSelections = selections
        })
        let placeholder = unavailableSelection.map { [("", $0)] } ?? (options.isEmpty ? [("", "Unavailable")] : [])
        SpeechChoice(title: title, id: "credit-" + key, value: choice, options: placeholder + options)
            .disabled(studio.busy || options.isEmpty)
    }
}

struct CreditNarrationProviderSettings: View {
    @Bindable var studio: StudioModel

    var body: some View {
        let account = BillingAccount.shared
        let engine = studio.settings.managedNarrationEngine
        let options = account.eligibleVoiceProviders
        let unavailable = options.contains { $0.0 == engine } ? nil :
            (options.isEmpty ? "Unavailable" : "Choose a voice provider")
        CreditSettingsChoice(studio: studio, title: "Voice provider", key: "narration.provider",
                             options: options, unavailableSelection: unavailable)
        CreditNarrationChoices(studio: studio, engine: engine)
        if account.showsElevenLabsPlanRequirement {
            Text("ElevenLabs requires a monthly plan.").foregroundStyle(.secondary)
        }
    }
}

struct CreditNarrationChoices: View {
    @Bindable var studio: StudioModel
    let engine: String

    var body: some View {
        let choices = BillingAccount.shared.narrationChoices(engine)
        let prefix = "narration." + engine + "."
        let savedModel = studio.settings.managedSelections?[prefix + "model"]
        let model = choices?.models.first(where: { $0 == savedModel }) ?? choices?.models.first ?? ""
        CreditSettingsChoice(studio: studio, title: "Model", key: prefix + "model",
                             options: choices?.models.map { ($0, $0) } ?? [])
        CreditSettingsChoice(studio: studio, title: "Voice", key: prefix + "voice",
                             options: choices?.voices(for: model).sorted { $0.key < $1.key }.map { ($0.key, $0.value) } ?? [])
    }
}

struct AIAccountAccessNotice: View {
    let account: BillingAccount
    let openAISettings: () -> Void
    let openBilling: () -> Void

    private var primaryTitle: String { account.signedIn ? "Open Billing…" : "Sign in" }
    private var primaryIcon: String { account.signedIn ? "creditcard" : "person.crop.circle" }
    private func primaryAction() {
        if account.signedIn {
            openBilling()
        } else {
            Task {
                await account.perform("account-sign-in")
                if account.signedIn { NSApp.activate() }
            }
        }
    }
    @ViewBuilder private var actions: some View {
        Button(primaryTitle, systemImage: primaryIcon, action: primaryAction)
            .accessibilityIdentifier("ai-access-account-action")
            .buttonStyle(.borderedProminent)
            .disabled(account.busy)
        Button("AI Settings…", systemImage: "gear", action: openAISettings)
    }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { message; Spacer(); actions }
            VStack(alignment: .leading, spacing: 8) { message; HStack { actions } }
        }
        .padding(12)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.orange.opacity(0.3)))
        .contextMenu { actions }
        .accessibilityIdentifier("ai-account-access-notice")
    }
    private var message: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "key.slash.fill").foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("AI access required").font(.headline).accessibilityAddTraits(.isHeader)
                Text(account.signedIn
                     ? "Add Vidi credits or enter a Gemini API key in AI Settings."
                     : "Sign in to Vidi Account to use credits, or enter a Gemini API key in AI Settings.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct InspectorBillingUsage: View {
    @Environment(\.appearsActive) private var appearsActive
    let account: BillingAccount
    let settings: StudioSettings
    var googleCloudAnalysis = false

    var body: some View {
        let managedAnalysis = settings.aiProvider == "vidi" && !googleCloudAnalysis
        let managedNarration = settings.ttsMode == "vidi"
        let showCredits = account.signedIn && (managedAnalysis || managedNarration)
        let title = showCredits ? "Billing and usage" : "AI and narration"
        if showCredits || !managedAnalysis || !managedNarration {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityHeading(.h2)
                    if showCredits {
                        if let balance = account.creditBalance {
                            creditRow("Available credits", amount: balance.available)
                                .onChange(of: balance.available) { _, available in
                                    guard appearsActive, NSApp.isActive else { return }
                                    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                        userInfo: [.announcement: "Available credits: " + BillingAccount.credits(available),
                                                   .priority: NSAccessibilityPriorityLevel.medium.rawValue])
                                }
                            if account.balanceIsStale {
                                Text("Last refreshed · " + balance.refreshed.formatted())
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text(account.summary).foregroundStyle(.secondary)
                        }
                        Divider()
                    }
                    let funding = account.funding(settings, googleCloudAnalysis: googleCloudAnalysis)
                    fundingRow("AI analysis", value: funding.0)
                    fundingRow("Narration", value: funding.1)
                    if showCredits, !account.activity.isEmpty {
                        Text(account.activity).foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityGroup(title)
            .accessibilityIdentifier("inspector-billing-usage")
        }
    }

    private func creditRow(_ title: String, amount: Int) -> some View {
        let value = BillingAccount.credits(amount)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
            Spacer(minLength: 0)
            Text(value).monospacedDigit().multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private func fundingRow(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.semibold)
            Text(value).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

struct AccountBillingSettings: View {
    let account = BillingAccount.shared
    let settings: StudioSettings
    var body: some View {
        Group {
            if account.signedIn {
                Section("Profile") {
                    LabeledContent("Name", value: account.displayName.isEmpty ? "Not added" : account.displayName)
                    LabeledContent("Email", value: account.email.isEmpty ? "Unavailable" : account.email)
                    LabeledContent("Phone number", value: account.phone.isEmpty ? "Not added" : account.phone)
                }.textSelection(.enabled)
                Section("Credits and usage") {
                    LabeledContent("Available credits", value: account.summary)
                    let providers = account.providerNames(settings)
                    LabeledContent("AI analysis", value: providers.analysis)
                    LabeledContent("Narration", value: providers.narration)
                    ViewThatFits(in: .horizontal) {
                        HStack { balanceActions }
                        VStack(alignment: .leading) { balanceActions }
                    }
                    if !account.details.isEmpty { Text(account.details).textSelection(.enabled) }
                }
            }
            Section("Manage account") {
                ViewThatFits(in: .horizontal) {
                    HStack { accountActions }
                    VStack(alignment: .leading) { accountActions }
                }
            }
        }.task { await account.perform("account-dashboard") }
    }
    @ViewBuilder private var balanceActions: some View {
        action("Refresh", "arrow.clockwise", "account-dashboard")
        action("Open account dashboard", "safari", "account-web")
    }
    @ViewBuilder private var accountActions: some View {
        if account.signedIn {
            action("Sign out", "rectangle.portrait.and.arrow.right", "account-sign-out")
            action("Request account deletion", "trash", "account-delete")
        } else {
            action("Sign in", "person.crop.circle", "account-sign-in")
        }
    }
    @ViewBuilder private func action(_ title:String,_ icon:String,_ command:String) -> some View {
        let run = {
            Task {
                guard command == "account-sign-in" || account.signedIn else { return }
                await account.perform(command)
                if command == "account-sign-in" && account.signedIn {
                    AppWindowLifetime.returnToSettingsAfterSignIn()
                }
            }
        }
        let button = Button { _ = run() } label: { Label(title,systemImage:icon) }
            .contextMenu { Button { _ = run() } label: { Label(title,systemImage:icon) } }
            .disabled(account.busy)
        if command == "account-sign-out" {
            button.buttonStyle(.borderedProminent).tint(Color(red: 0.67, green: 0.125, blue: 0.16))
        } else {
            button
        }
    }
}
