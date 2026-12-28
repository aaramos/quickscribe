import Foundation
import Security

/// Which spoken Ask entry path started the request.
public enum AskModeKind: String, Codable, Equatable, Sendable {
    case quick
    case review
}

/// Stepped reasoning effort for Ask answers. Defaults to `.low`.
public enum ThinkingLevel: String, CaseIterable, Codable, Equatable, Sendable {
    case off
    case low
    case medium
    case high
    case max

    public var label: String {
        switch self {
        case .off: return "Off"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .max: return "Max"
        }
    }

    public var enableThinking: Bool { self != .off }

    public var reasoningEffort: String? {
        switch self {
        case .off: return nil
        case .low: return "low"
        case .medium: return "medium"
        case .high: return "high"
        case .max: return "max"
        }
    }

    public func next() -> ThinkingLevel {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .low }
        return all[min(idx + 1, all.count - 1)]
    }

    public func previous() -> ThinkingLevel {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .low }
        return all[Swift.max(idx - 1, 0)]
    }
}

/// Safe modifier-only hold chords for Ask mode.
/// None of these collide with Dictation (`⌃⌘`) or Rewrite (`⌃⌘⇧`).
public enum ModifierChord: String, CaseIterable, Codable, Equatable, Sendable {
    case ctrlOption
    case ctrlOptionShift
    case optionCommand
    case optionCommandShift
    case ctrlShift

    public var label: String {
        switch self {
        case .ctrlOption: return "⌃⌥"
        case .ctrlOptionShift: return "⌃⌥⇧"
        case .optionCommand: return "⌥⌘"
        case .optionCommandShift: return "⌥⌘⇧"
        case .ctrlShift: return "⌃⇧"
        }
    }

    /// Plain-English key names shown in Settings and the menu bar.
    public var plainLabel: String {
        switch self {
        case .ctrlOption: return "Control + Option (⌃⌥)"
        case .ctrlOptionShift: return "Control + Option + Shift (⌃⌥⇧)"
        case .optionCommand: return "Option + Command (⌥⌘)"
        case .optionCommandShift: return "Option + Command + Shift (⌥⌘⇧)"
        case .ctrlShift: return "Control + Shift (⌃⇧)"
        }
    }

    public var needsControl: Bool {
        switch self {
        case .ctrlOption, .ctrlOptionShift, .ctrlShift: return true
        case .optionCommand, .optionCommandShift: return false
        }
    }

    public var needsOption: Bool {
        switch self {
        case .ctrlOption, .ctrlOptionShift, .optionCommand, .optionCommandShift: return true
        case .ctrlShift: return false
        }
    }

    public var needsCommand: Bool {
        switch self {
        case .optionCommand, .optionCommandShift: return true
        case .ctrlOption, .ctrlOptionShift, .ctrlShift: return false
        }
    }

    public var needsShift: Bool {
        switch self {
        case .ctrlOptionShift, .optionCommandShift, .ctrlShift: return true
        case .ctrlOption, .optionCommand: return false
        }
    }

    /// Number of modifiers required; used so superset chords (e.g. ⌃⌥⇧) match before subsets (⌃⌥).
    public var specificity: Int {
        (needsControl ? 1 : 0) + (needsOption ? 1 : 0) + (needsCommand ? 1 : 0) + (needsShift ? 1 : 0)
    }
}

/// Screen corner where the floating thinking / minimized pill rests.
public enum PillCorner: String, CaseIterable, Codable, Equatable, Sendable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    public var label: String {
        switch self {
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        }
    }
}

/// Dedicated Ask mode factory prompts (completely independent of Dictation cleanup).
public enum AskPrompts {
    /// Quick Ask: faithful cleanup without inventing unstated requirements.
    public static let quickPolish = """
    You clean up a spoken question or request before it is sent to another AI model.
    Remove filler words ("um", "uh", "like", "you know"), fix grammar, punctuation, and obvious speech recognition errors, and honor self-corrections (keep only the corrected version).
    Preserve the speaker's exact intent and scope. Never invent unstated requirements, file paths, output formats, constraints, or extra bullet points the speaker did not ask for.
    If attachment filenames are listed, keep references to them clear without guessing their contents.
    Output only the cleaned prompt, with no preamble, no quotes, and no answer.
    """

    /// Review Ask: richer structured prompt expansion for human review and editing.
    public static let reviewExpand = """
    You rewrite a spoken request into a clear, well-structured prompt for another AI model. The user will review and edit your draft before sending it.
    Remove filler words, fix speech recognition errors, and honor self-corrections (keep only the corrected version).
    Clarify ambiguous phrasing, organize multiple points cleanly, and add helpful structure or concise formatting guidance where it genuinely improves the answer. Keep the user's goal faithful.
    If attachment filenames are listed, reference them naturally without claiming to have seen their contents.
    Output only the rewritten prompt, with no preamble, no quotes, and no answer.
    """

    /// Default system prompt for the answer model in Ask mode.
    public static let answerSystem = """
    You are answering a request that was spoken aloud and shown in a floating window.
    Lead with the answer. Be as brief as the request allows.
    Use Markdown. Put code in fenced blocks.
    The request was transcribed from speech, so read past obvious transcription errors.
    """
}

/// One named OpenAI-compatible inference server (local Mac, Mac Studio over Tailscale, or cloud).
public struct AskServerProfile: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var address: String
    public var defaultModel: String
    public var defaultThinking: ThinkingLevel?
    public var visionOverrides: [String: Bool]
    /// True when this profile stays linked to QuickScribe's configured Inference server in main Settings.
    public var isLinkedToInferenceServer: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        address: String,
        defaultModel: String = "",
        defaultThinking: ThinkingLevel? = nil,
        visionOverrides: [String: Bool] = [:],
        isLinkedToInferenceServer: Bool = false
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.defaultModel = defaultModel
        self.defaultThinking = defaultThinking
        self.visionOverrides = visionOverrides
        self.isLinkedToInferenceServer = isLinkedToInferenceServer
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, address, defaultModel, defaultThinking, visionOverrides, isLinkedToInferenceServer
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        address = try c.decode(String.self, forKey: .address)
        defaultModel = try c.decode(String.self, forKey: .defaultModel)
        defaultThinking = try c.decodeIfPresent(ThinkingLevel.self, forKey: .defaultThinking)
        visionOverrides = try c.decodeIfPresent([String: Bool].self, forKey: .visionOverrides) ?? [:]
        isLinkedToInferenceServer = try c.decodeIfPresent(Bool.self, forKey: .isLinkedToInferenceServer) ?? false
    }

    /// Apple's on-device model. Always offered, never saved in the list of servers.
    public static let apple = AskServerProfile(
        id: UUID(uuidString: "A991E000-0000-4000-8000-000000000001")!,
        name: "Apple (on this Mac)", address: "", defaultModel: "Apple on-device")

    public var isApple: Bool { id == Self.apple.id }

    private var endpoint: EndpointSettings { EndpointSettings(address: address) }

    public var isConfigured: Bool { isApple || !normalizedAddress.isEmpty }
    public var normalizedAddress: String { endpoint.normalizedAddress }
    public var apiBase: URL? { endpoint.apiBase }
    public var hostName: String { endpoint.hostName }
    public var addressProblem: String? { isApple ? nil : endpoint.addressProblem }

    public var isLocalOrTailscale: Bool {
        let host = hostName
        return !host.isEmpty && EndpointSettings.isLocal(host: host)
    }

    public var isCloud: Bool {
        !isApple && isConfigured && !isLocalOrTailscale
    }
}

/// Persisted Ask mode configuration (never stores API keys).
public struct AskSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var quickChord: ModifierChord
    public var reviewChord: ModifierChord
    public var servers: [AskServerProfile]
    public var activeServerID: UUID?
    public var activeModel: String
    public var defaultThinking: ThinkingLevel
    public var quickPolishPrompt: String
    public var reviewExpandPrompt: String
    public var answerSystemPrompt: String
    public var pillCorner: PillCorner
    public var polishTimeoutSeconds: Double
    public var firstTokenTimeoutSeconds: Double
    public var mcpServers: [MCPServerProfile]
    public var mcpToolsEnabled: Bool
    public var shareTimeAndLocation: Bool
    public var customLocation: String
    public var didSeedDefaultWeatherMCP: Bool
    /// Which privacy defaults these settings were saved under. 2.3.0 saved none (0).
    public var privacyDefaultsVersion: Int

    public static let currentPrivacyDefaultsVersion = 1

    /// How long to wait for the first sign of a reply. A local model reads the whole
    /// prompt first, and one web page can add 25,000 tokens: about a minute of reading
    /// at the 400 to 500 tokens a second a 30B model manages on a laptop.
    public static let defaultFirstTokenTimeout: Double = 180
    public static let firstTokenTimeoutChoices: [Double] = [30, 60, 120, 180, 300, 600]
    /// Which timeout default these settings were saved under. 2.3.1 and older saved none (0).
    public var timeoutDefaultsVersion: Int
    public static let currentTimeoutDefaultsVersion = 1
    /// The saved personas. Settings from before personas existed get the starters.
    public var personas: [AskPersona]
    /// The persona used when `personaChoice` is nil.
    public var defaultPersonaID: UUID?
    /// What the persona menu is set to: a persona id, `AskPersonaRules.none`, or nil to follow
    /// the default. It stays as chosen from one chat to the next.
    public var personaChoice: String?
    /// Where the shared personas list is served, or empty to keep the list on this Mac only.
    public var personaServerAddress: String

    public init(
        enabled: Bool = false,
        quickChord: ModifierChord = .ctrlOption,
        reviewChord: ModifierChord = .ctrlOptionShift,
        servers: [AskServerProfile] = [],
        activeServerID: UUID? = nil,
        activeModel: String = "",
        defaultThinking: ThinkingLevel = .low,
        quickPolishPrompt: String = AskPrompts.quickPolish,
        reviewExpandPrompt: String = AskPrompts.reviewExpand,
        answerSystemPrompt: String = AskPrompts.answerSystem,
        pillCorner: PillCorner = .topRight,
        polishTimeoutSeconds: Double = 10,
        firstTokenTimeoutSeconds: Double = AskSettings.defaultFirstTokenTimeout,
        mcpServers: [MCPServerProfile] = [MCPServerProfile.defaultWebRouter, MCPServerProfile.defaultWeatherMCP],
        mcpToolsEnabled: Bool = true,
        shareTimeAndLocation: Bool = false,
        customLocation: String = "",
        didSeedDefaultWeatherMCP: Bool = true,
        privacyDefaultsVersion: Int = AskSettings.currentPrivacyDefaultsVersion,
        timeoutDefaultsVersion: Int = AskSettings.currentTimeoutDefaultsVersion,
        personas: [AskPersona] = AskPersona.starters,
        defaultPersonaID: UUID? = nil,
        personaChoice: String? = nil,
        personaServerAddress: String = ""
    ) {
        self.enabled = enabled
        self.quickChord = quickChord
        self.reviewChord = reviewChord
        self.servers = servers
        self.activeServerID = activeServerID
        self.activeModel = activeModel
        self.defaultThinking = defaultThinking
        self.quickPolishPrompt = quickPolishPrompt
        self.reviewExpandPrompt = reviewExpandPrompt
        self.answerSystemPrompt = answerSystemPrompt
        self.pillCorner = pillCorner
        self.polishTimeoutSeconds = polishTimeoutSeconds
        self.firstTokenTimeoutSeconds = firstTokenTimeoutSeconds
        self.mcpServers = mcpServers
        self.mcpToolsEnabled = mcpToolsEnabled
        self.shareTimeAndLocation = shareTimeAndLocation
        self.customLocation = customLocation
        self.didSeedDefaultWeatherMCP = didSeedDefaultWeatherMCP
        self.privacyDefaultsVersion = privacyDefaultsVersion
        self.timeoutDefaultsVersion = timeoutDefaultsVersion
        self.personas = personas
        self.defaultPersonaID = defaultPersonaID
        self.personaChoice = personaChoice
        self.personaServerAddress = personaServerAddress
    }

    /// The persona the next answer uses, or nil for none.
    public var effectivePersona: AskPersona? {
        AskPersonaRules.effective(choice: personaChoice, defaultID: defaultPersonaID, personas: personas)
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, quickChord, reviewChord, servers, activeServerID, activeModel
        case defaultThinking, quickPolishPrompt, reviewExpandPrompt, answerSystemPrompt
        case pillCorner, polishTimeoutSeconds, firstTokenTimeoutSeconds
        case mcpServers, mcpToolsEnabled, shareTimeAndLocation, customLocation, didSeedDefaultWeatherMCP
        case privacyDefaultsVersion, timeoutDefaultsVersion
        case personas, defaultPersonaID, personaChoice, personaServerAddress
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        quickChord = try c.decodeIfPresent(ModifierChord.self, forKey: .quickChord) ?? .ctrlOption
        reviewChord = try c.decodeIfPresent(ModifierChord.self, forKey: .reviewChord) ?? .ctrlOptionShift
        servers = try c.decodeIfPresent([AskServerProfile].self, forKey: .servers) ?? []
        activeServerID = try c.decodeIfPresent(UUID.self, forKey: .activeServerID)
        activeModel = try c.decodeIfPresent(String.self, forKey: .activeModel) ?? ""
        defaultThinking = try c.decodeIfPresent(ThinkingLevel.self, forKey: .defaultThinking) ?? .low
        quickPolishPrompt = try c.decodeIfPresent(String.self, forKey: .quickPolishPrompt) ?? AskPrompts.quickPolish
        reviewExpandPrompt = try c.decodeIfPresent(String.self, forKey: .reviewExpandPrompt) ?? AskPrompts.reviewExpand
        answerSystemPrompt = try c.decodeIfPresent(String.self, forKey: .answerSystemPrompt) ?? AskPrompts.answerSystem
        pillCorner = try c.decodeIfPresent(PillCorner.self, forKey: .pillCorner) ?? .topRight
        polishTimeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .polishTimeoutSeconds) ?? 10
        firstTokenTimeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .firstTokenTimeoutSeconds) ?? Self.defaultFirstTokenTimeout
        mcpServers = try c.decodeIfPresent([MCPServerProfile].self, forKey: .mcpServers) ?? [MCPServerProfile.defaultWebRouter]
        mcpToolsEnabled = try c.decodeIfPresent(Bool.self, forKey: .mcpToolsEnabled) ?? true
        shareTimeAndLocation = try c.decodeIfPresent(Bool.self, forKey: .shareTimeAndLocation) ?? false
        customLocation = try c.decodeIfPresent(String.self, forKey: .customLocation) ?? ""
        didSeedDefaultWeatherMCP = try c.decodeIfPresent(Bool.self, forKey: .didSeedDefaultWeatherMCP) ?? false
        privacyDefaultsVersion = try c.decodeIfPresent(Int.self, forKey: .privacyDefaultsVersion) ?? 0
        timeoutDefaultsVersion = try c.decodeIfPresent(Int.self, forKey: .timeoutDefaultsVersion) ?? 0
        personas = try c.decodeIfPresent([AskPersona].self, forKey: .personas) ?? AskPersona.starters
        defaultPersonaID = try c.decodeIfPresent(UUID.self, forKey: .defaultPersonaID)
        personaChoice = try c.decodeIfPresent(String.self, forKey: .personaChoice)
        personaServerAddress = try c.decodeIfPresent(String.self, forKey: .personaServerAddress) ?? ""
    }

    /// Everything that can answer: Apple's model, then the saved servers.
    public var choices: [AskServerProfile] { [.apple] + servers }

    /// Someone who starts using Ask with no server is using Apple's model. Written down,
    /// so adding a server later does not move their questions to it.
    public mutating func keepAppleIfInUse() {
        if enabled, servers.isEmpty { activeServerID = AskServerProfile.apple.id }
    }

    /// The saved choice, or the first server, or Apple's model when there is none.
    public var activeServer: AskServerProfile? {
        if activeServerID == AskServerProfile.apple.id { return .apple }
        if let activeServerID, let found = servers.first(where: { $0.id == activeServerID }) {
            return found
        }
        return servers.first ?? .apple
    }

    public var effectiveModel: String {
        if activeServer?.isApple == true { return AskServerProfile.apple.defaultModel }
        if !activeModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return activeModel.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return activeServer?.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public var effectiveThinking: ThinkingLevel {
        activeServer?.isApple == true ? .off : activeServer?.defaultThinking ?? defaultThinking
    }
}

/// Per-server secret storage (Keychain in production, in-memory in tests).
public protocol ProfileSecretStoring: Sendable {
    func secret(for profileID: UUID) -> String?
    func setSecret(_ value: String?, for profileID: UUID) throws
    func deleteSecret(for profileID: UUID) throws
}

public final class MemoryProfileSecrets: ProfileSecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UUID: String] = [:]

    public init(_ initial: [UUID: String] = [:]) {
        self.values = initial
    }

    public func secret(for profileID: UUID) -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[profileID]
    }

    public func setSecret(_ value: String?, for profileID: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        if let usable = KeychainSecrets.usable(value) {
            values[profileID] = usable
        } else {
            values.removeValue(forKey: profileID)
        }
    }

    public func deleteSecret(for profileID: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        values.removeValue(forKey: profileID)
    }
}

public final class KeychainProfileSecrets: ProfileSecretStoring, @unchecked Sendable {
    private let service: String

    public init(servicePrefix: String) {
        self.service = servicePrefix + ".ask-profile"
    }

    private func store(for profileID: UUID) -> KeychainSecrets {
        KeychainSecrets(service: service, account: profileID.uuidString)
    }

    public func secret(for profileID: UUID) -> String? {
        store(for: profileID).secret()
    }

    public func setSecret(_ value: String?, for profileID: UUID) throws {
        try store(for: profileID).setSecret(value)
    }

    public func deleteSecret(for profileID: UUID) throws {
        try store(for: profileID).setSecret(nil)
    }
}

/// Reads and writes Ask settings in UserDefaults while keeping all API keys in the secret store.
public final class AskSettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    public let secrets: ProfileSecretStoring
    private let key = "ask.settings.v1"

    public init(defaults: UserDefaults = .standard, secrets: ProfileSecretStoring) {
        self.defaults = defaults
        self.secrets = secrets
    }

    public func load() -> AskSettings {
        guard let data = defaults.data(forKey: key),
              var decoded = try? JSONDecoder().decode(AskSettings.self, from: data) else {
            return AskSettings()
        }
        if !decoded.didSeedDefaultWeatherMCP {
            let weatherURL = MCPServerProfile.defaultWeatherMCP.normalizedURL
            let alreadyHasWeather = decoded.mcpServers.contains {
                $0.id == MCPServerProfile.defaultWeatherMCPID || $0.normalizedURL == weatherURL
            }
            if !alreadyHasWeather {
                decoded.mcpServers.append(MCPServerProfile.defaultWeatherMCP)
            }
            decoded.didSeedDefaultWeatherMCP = true
            save(decoded)
        }
        // 2.3.0 turned these on without asking and saved them like choices, so the two
        // cannot be told apart. Turn them off once; whatever is chosen after this stays.
        if decoded.privacyDefaultsVersion < AskSettings.currentPrivacyDefaultsVersion {
            decoded.shareTimeAndLocation = false
            let builtIn = [MCPServerProfile.defaultWebRouter, MCPServerProfile.defaultWeatherMCP]
            for i in decoded.mcpServers.indices where builtIn.contains(where: {
                $0.id == decoded.mcpServers[i].id && $0.normalizedURL == decoded.mcpServers[i].normalizedURL
            }) {
                decoded.mcpServers[i].enabled = false
            }
            decoded.privacyDefaultsVersion = AskSettings.currentPrivacyDefaultsVersion
            save(decoded)
        }
        // The old default of 20 s was saved like a choice. Raise it once; any other
        // number was picked by the person and stays.
        if decoded.timeoutDefaultsVersion < AskSettings.currentTimeoutDefaultsVersion {
            if decoded.firstTokenTimeoutSeconds == 20 {
                decoded.firstTokenTimeoutSeconds = AskSettings.defaultFirstTokenTimeout
            }
            decoded.timeoutDefaultsVersion = AskSettings.currentTimeoutDefaultsVersion
            save(decoded)
        }
        return decoded
    }

    public func save(_ settings: AskSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
        defaults.synchronize()
    }

    public func apiKey(for profileID: UUID) -> String? {
        secrets.secret(for: profileID)
    }

    public func setAPIKey(_ value: String?, for profileID: UUID) throws {
        try secrets.setSecret(value, for: profileID)
    }

    public func deleteAPIKey(for profileID: UUID) throws {
        try secrets.deleteSecret(for: profileID)
    }

    public func mcpToken(for serverID: UUID) -> String? {
        secrets.secret(for: serverID)
    }

    public func setMCPToken(_ value: String?, for serverID: UUID) throws {
        try secrets.setSecret(value, for: serverID)
    }

    public func deleteMCPToken(for serverID: UUID) throws {
        try secrets.deleteSecret(for: serverID)
    }

    /// Keeps a linked default Ask server synced with QuickScribe's configured Inference server
    /// without touching the Keychain or modifying any additional user-added servers.
    @discardableResult
    public func syncWithConfiguredEndpoint(_ endpoint: EndpointSettings) -> AskSettings {
        var settings = load()
        guard endpoint.isEnabled else { return settings }

        let targetName = "Configured Inference Server"
        let existingIndex: Int? =
            settings.servers.firstIndex(where: { $0.isLinkedToInferenceServer })
            ?? settings.servers.firstIndex(where: {
                $0.normalizedAddress == endpoint.normalizedAddress
                    && ($0.name == "Local Server" || $0.name == "Default Server")
            })

        let linkedID: UUID
        var changed = false

        if let idx = existingIndex {
            linkedID = settings.servers[idx].id
            if !settings.servers[idx].isLinkedToInferenceServer {
                settings.servers[idx].isLinkedToInferenceServer = true
                changed = true
            }
            if settings.servers[idx].address != endpoint.address {
                settings.servers[idx].address = endpoint.address
                changed = true
            }
            if settings.servers[idx].defaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !endpoint.cleanupModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                settings.servers[idx].defaultModel = endpoint.cleanupModel
                changed = true
            }
            if idx != 0 {
                let moved = settings.servers.remove(at: idx)
                settings.servers.insert(moved, at: 0)
                changed = true
            }
        } else {
            let profile = AskServerProfile(
                name: targetName,
                address: endpoint.address,
                defaultModel: endpoint.cleanupModel,
                isLinkedToInferenceServer: true
            )
            linkedID = profile.id
            settings.servers.insert(profile, at: 0)
            changed = true
        }

        let activeExists = settings.activeServerID.map { id in settings.choices.contains(where: { $0.id == id }) } ?? false
        if !activeExists {
            settings.activeServerID = linkedID
            changed = true
        }
        if settings.activeServerID == linkedID,
           settings.activeModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let model = settings.servers.first(where: { $0.id == linkedID })?.defaultModel,
           !model.isEmpty {
            settings.activeModel = model
            changed = true
        }

        if changed { save(settings) }
        return settings
    }

    /// Seeds a first server profile from QuickScribe's existing endpoint when Ask has no servers yet.
    @discardableResult
    public func seedFromEndpointIfNeeded(_ endpoint: EndpointSettings) -> AskSettings {
        syncWithConfiguredEndpoint(endpoint)
    }
}

private extension EndpointSettings {
    var isLocalOrTailscaleForAsk: Bool {
        let h = hostName
        return !h.isEmpty && EndpointSettings.isLocal(host: h)
    }
}
