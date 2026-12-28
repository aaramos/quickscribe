import AppKit
import Combine
import QuickScribeCore

/// Coordinates Ask mode's conversation state, streaming calls, model lists,
/// attachments, copy actions, and smart insertion into the active app.
@MainActor
final class AskController: ObservableObject {
    @Published private(set) var model = AskConversationState(activeThinking: .low)
    @Published private(set) var settings: AskSettings
    @Published private(set) var cachedModels: [UUID: [ModelEntry]] = [:]
    @Published private(set) var refreshingServers: Set<UUID> = []
    @Published private(set) var cachedMCPTools: [UUID: [MCPToolDefinition]] = [:]
    @Published private(set) var mcpStatusNote: String?
    @Published private(set) var copiedItemID: String?
    @Published private(set) var insertFeedback: String?
    /// Why the last picture of the screen could not be added.
    @Published private(set) var screenProblem: String?
    @Published private(set) var isAddingScreen = false

    let store: AskSettingsStore
    let endpointStore: EndpointSettingsStore?
    private let client: AskLLMClient
    private let mcpClient: MCPClient
    private let contextProvider: AskContextProviding
    private let appTracker: ActiveAppTracker
    private let screenPicker: ScreenPicking
    /// Changes when a chat ends, so a picture picked for it can't land in the next one.
    private var chatNumber = 0
    private var latestPick = 0
    private var reading: [UUID: Task<String, Never>] = [:]
    private var activeTask: Task<Void, Never>?
    private var requestGeneration = 0
    private var copyResetTask: Task<Void, Never>?
    private var activeTurnStart: Date?
    private var activeTurnFirstSignal: Date?
    private var activeThinkingStart: Date?
    private var activeThinkingAccumulated: TimeInterval = 0
    private var pendingThinkingDelta = ""
    private var pendingAnswerDelta = ""
    private var streamFlushTask: Task<Void, Never>?
    private var lastNotifiedWindowState: AskWindowState?

    var onOpenSettings: (() -> Void)?
    var onSettingsChanged: (() -> Void)?
    var onStateChanged: ((AskWindowState) -> Void)?
    /// Hides Ask's own windows while the picture is taken.
    var onHideForPicture: ((Bool) -> Void)?
    var onFocusRequested: (() -> Void)?

    /// Controlled by milestone scope; true because all 4 milestones are built.
    var useConfirmSheetOnPolishFailure = true

    init(
        store: AskSettingsStore,
        endpointStore: EndpointSettingsStore? = nil,
        client: AskLLMClient = AskLLMClient(),
        mcpClient: MCPClient = MCPClient(),
        contextProvider: AskContextProviding? = nil,
        appTracker: ActiveAppTracker? = nil,
        screenPicker: ScreenPicking? = nil
    ) {
        self.store = store
        self.endpointStore = endpointStore
        self.client = client
        self.mcpClient = mcpClient
        self.contextProvider = contextProvider ?? LiveAskContextProvider()
        self.appTracker = appTracker ?? ActiveAppTracker()
        self.screenPicker = screenPicker ?? SystemScreenPicker()
        let loaded = store.load()
        self.settings = loaded
        self.model = AskConversationState(activeThinking: loaded.effectiveThinking)
    }

    /// Location is looked up only for someone who turned on both Ask and sharing.
    private var mayLookUpLocation: Bool { settings.enabled && settings.shareTimeAndLocation }

    /// Pre-warms approximate/Mac location so the first Ask turn has zero wait.
    func warmContext() {
        guard mayLookUpLocation else { return }
        let override = settings.customLocation
        Task { [weak self] in
            guard let self else { return }
            _ = await self.contextProvider.resolveLocation(customOverride: override)
            self.objectWillChange.send()
        }
    }

    var currentLocationSummary: String {
        guard settings.shareTimeAndLocation else {
            return "Location sharing is off: nothing is looked up or sent"
        }
        guard settings.enabled else {
            return "Ask mode is off: nothing is looked up or sent"
        }
        let override = settings.customLocation.trimmingCharacters(in: .whitespacesAndNewlines)
        if !override.isEmpty {
            return "Using override: \(override)"
        }
        if let cached = contextProvider.cachedLocation(), !cached.displayName.isEmpty {
            return "Detected: \(cached.displayName) (\(cached.source))"
        }
        return contextProvider.macLocationStatusSummary
    }

    func requestMacLocationPermission() {
        contextProvider.requestMacLocationPermission()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.mayLookUpLocation else { return }
            _ = await self.contextProvider.resolveLocation(customOverride: self.settings.customLocation)
            self.objectWillChange.send()
        }
    }

    /// Resolves the API key for a profile. For the linked default server, lazily falls back
    /// to QuickScribe's main Inference server key without ever exposing it to added servers.
    func resolvedAPIKey(for profile: AskServerProfile) -> String? {
        guard !profile.isApple else { return nil }
        if let profileKey = store.apiKey(for: profile.id) {
            return profileKey
        }
        guard profile.isLinkedToInferenceServer else { return nil }
        return endpointStore?.apiKey()
    }

    /// Ensures the linked default server stays synced with QuickScribe's configured Inference server.
    func ensureDefaultServerSynced() {
        guard let endpointStore else { return }
        var synced = store.syncWithConfiguredEndpoint(endpointStore.load())
        keepAppleIfInUse(&synced)
        settings = synced
        if model.state == .hidden {
            model.activeThinking = synced.effectiveThinking
        }
    }

    private func keepAppleIfInUse(_ settings: inout AskSettings) {
        let before = settings
        settings.keepAppleIfInUse()
        if settings != before { store.save(settings) }
    }

    var activeServer: AskServerProfile? { settings.activeServer }
    /// Why Apple's model can't answer, or nil.
    var appleProblem: String? { client.apple.problem() }
    var usesApple: Bool { activeServer?.isApple == true }
    /// Another place to send the question, for the error card.
    var canSwitchServer: Bool { settings.choices.count > 1 }
    /// Apple's model has thinking of neither kind, so there is nothing to set.
    var offersThinking: Bool { !usesApple }
    /// With no server there is one button fewer to wonder about.
    var offersTools: Bool { !usesApple || hasEnabledMCPServer }
    var activeModelName: String { settings.effectiveModel }

    var activeServerDisplayName: String {
        guard let server = activeServer else { return "No Server" }
        if server.isApple { return server.name }
        let modelName = activeModelName.isEmpty ? "No Model" : activeModelName
        return "\(server.name) · \(shortModelName(modelName))"
    }

    var isCurrentModelVisionCapable: Bool {
        guard let server = activeServer else { return false }
        if server.isApple { return client.apple.seesImages }
        let id = activeModelName
        guard !id.isEmpty else { return false }
        let override = server.visionOverrides[id]
        if let override { return override }
        if let entry = cachedModels[server.id]?.first(where: { $0.id == id }) {
            return entry.isVisionCapable(override: nil)
        }
        return false
    }

    var hasPendingImageAttachment: Bool {
        model.pendingAttachments.contains { $0.isImage && !$0.isRejected }
    }

    var imageBlockedByNonVisionModel: Bool {
        !isCurrentModelVisionCapable && currentAttachmentList().contains(where: \.needsVision)
    }

    /// Where a picture of the screen goes, said before it is sent.
    var screenDestination: String {
        guard let server = activeServer else { return "" }
        let what = isCurrentModelVisionCapable ? "" : "Words only. "
        return what + (server.isThisMac ? "Stays on this Mac" : "Will be sent to \(server.name)")
    }

    /// Follow-ups send earlier pictures again, perhaps to a server chosen since.
    var earlierScreenNotice: String? {
        guard let server = activeServer, !server.isThisMac,
              model.turns.contains(where: { $0.attachments.contains { $0.screen != nil } }) else { return nil }
        return "Follow-ups also send the screen picture above to \(server.name)."
    }

    var canSendCurrentComposer: Bool {
        !imageBlockedByNonVisionModel
    }

    var isConfirming: Bool {
        if case .confirming = model.state { return true }
        return false
    }

    func reloadSettings() {
        settings = store.load()
        if model.state == .hidden {
            model.activeThinking = settings.effectiveThinking
        }
        onStateChanged?(model.state)
    }

    func updateSettings(_ changed: AskSettings) {
        var updated = changed
        updated.keepAppleIfInUse()
        let before = settings
        settings = updated
        store.save(updated)
        model.activeThinking = updated.effectiveThinking
        onSettingsChanged?()
        if before.personaServerAddress != updated.personaServerAddress {
            personaBase = nil   // another list, or none: nothing here is known to it yet
            syncPersonas(after: 1.0)
        } else if before.personas != updated.personas, !applyingSharedPersonas {
            syncPersonas(after: 1.0)   // typing settles before anything is sent
        }
    }

    // MARK: - Shared personas

    /// What the Personas section of Ask Settings says about the shared list.
    @Published private(set) var personaSyncStatus = ""
    /// The shared list as last read, so the next sync knows what changed here since.
    private var personaBase: [AskPersona]?
    private var personaSyncTask: Task<Void, Never>?
    private var personaSyncQueued = false
    private var lastPersonaSync = Date.distantPast
    private var applyingSharedPersonas = false

    var usesSharedPersonas: Bool {
        !settings.personaServerAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Brings this Mac's personas and the shared list into step. One sync runs at a time;
    /// a request made meanwhile runs once it is done.
    func syncPersonas(after delay: TimeInterval = 0) {
        guard usesSharedPersonas else {
            personaBase = nil
            personaSyncStatus = ""
            return
        }
        guard personaSyncTask == nil else {
            personaSyncQueued = true
            return
        }
        personaSyncTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            await self?.runPersonaSync()
            guard let self else { return }
            self.personaSyncTask = nil
            if self.personaSyncQueued {
                self.personaSyncQueued = false
                self.syncPersonas(after: 0.8)
            }
        }
    }

    /// A read of the shared list before an answer, at most once a minute, and never waited for.
    private func refreshSharedPersonasIfStale() {
        guard usesSharedPersonas, Date().timeIntervalSince(lastPersonaSync) > 60 else { return }
        syncPersonas()
    }

    private func runPersonaSync() async {
        let address = settings.personaServerAddress
        let remote = AskPersonaRemote(address: address, token: store.mcpToken(for: MCPServerProfile.sharedPersonasID),
                                      client: mcpClient)
        let localAtStart = settings.personas
        do {
            var shared = try await remote.list()
            let plan = personaBase.map { AskPersonaSync.plan(local: localAtStart, base: $0) }
                ?? AskPersonaSync.firstContactPlan(local: localAtStart, server: shared)
            if !plan.isEmpty {
                try await remote.apply(plan)
                shared = try await remote.list()
            }
            guard settings.personaServerAddress == address else { return }
            personaBase = shared
            lastPersonaSync = Date()
            if settings.personas == localAtStart {
                let merged = AskPersonaSync.merged(local: localAtStart, server: shared)
                if merged != settings.personas {
                    var changed = settings
                    changed.personas = merged
                    applyingSharedPersonas = true
                    updateSettings(changed)
                    applyingSharedPersonas = false
                }
            } else {
                personaSyncQueued = true   // edited while this ran: send the rest next
            }
            personaSyncStatus = "Shared list in step: \(shared.count) \(shared.count == 1 ? "persona" : "personas")."
        } catch let error as MCPError {
            personaSyncStatus = "Shared list not reached (\(error.message)) Using the copy on this Mac."
        } catch {
            personaSyncStatus = "Shared list not reached. Using the copy on this Mac."
        }
    }

    // MARK: - Spoken Ask entry

    func handleWillStartSpokenAsk() {
        if model.state == .streaming {
            stopStreaming()
        }
    }

    func handleSpokenRequest(transcript: String, isReview: Bool) {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        ensureDefaultServerSynced()

        guard let server = activeServer, server.isConfigured, server.addressProblem == nil else {
            cancelActiveTask()
            let err: AskLLMError = (activeServer?.addressProblem).map { .badAddress($0) } ?? .noServer
            model.state = .error(AskErrorState(
                title: err.title,
                detail: err.detail,
                savedPrompt: trimmed,
                rawTranscript: trimmed,
                canRetry: false,
                canSendAsIs: false,
                canSwitchServer: canSwitchServer,
                canStartNewChat: false,
                pointsToAPIKey: false
            ))
            notifyState()
            return
        }

        cancelActiveTask()
        requestGeneration += 1
        let gen = requestGeneration
        let kind: AskModeKind = isReview ? .review : .quick
        let systemPrompt = isReview ? settings.reviewExpandPrompt : settings.quickPolishPrompt
        let apiKey = resolvedAPIKey(for: server)
        let attachmentNames = AskAttachment.filenameSummary(for: model.pendingAttachments)
        let prevTurn: (prompt: String, response: String)? = model.turns.last.map { ($0.sentPrompt, $0.response) }
        let timeout = settings.polishTimeoutSeconds

        model.beginPolish()
        notifyState()

        activeTask = Task { [weak self] in
            guard let self else { return }
            let modelName: String
            if !self.activeModelName.isEmpty {
                modelName = self.activeModelName
            } else if let autoModel = await self.resolveFirstAvailableChatModel(for: server, apiKey: apiKey) {
                guard self.requestGeneration == gen, !Task.isCancelled else { return }
                modelName = autoModel
                self.selectModel(autoModel)
            } else {
                guard self.requestGeneration == gen, !Task.isCancelled else { return }
                self.model.state = .error(AskErrorState(
                    title: AskLLMError.noModel.title,
                    detail: AskLLMError.noModel.detail,
                    savedPrompt: trimmed,
                    rawTranscript: trimmed,
                    canRetry: false,
                    canSendAsIs: false,
                    canSwitchServer: self.canSwitchServer,
                    canStartNewChat: false,
                    pointsToAPIKey: false
                ))
                self.notifyState()
                return
            }

            do {
                let polished = try await self.client.polishPrompt(
                    profile: server,
                    apiKey: apiKey,
                    model: modelName,
                    rawTranscript: trimmed,
                    systemPrompt: systemPrompt,
                    attachmentNames: attachmentNames,
                    previousTurn: prevTurn,
                    timeout: timeout
                )
                guard self.requestGeneration == gen, !Task.isCancelled else { return }
                self.model.polishSucceeded(
                    kind: kind,
                    raw: trimmed,
                    polished: polished,
                    serverName: server.name,
                    modelName: modelName
                )
                self.notifyState()
                if kind == .quick {
                    self.startAnswerStream(gen: gen)
                }
            } catch {
                guard self.requestGeneration == gen, !Task.isCancelled else { return }
                let reason = (error as? AskLLMError)?.detail ?? "Polishing was skipped."
                self.model.polishFailed(
                    raw: trimmed,
                    reason: reason,
                    useConfirmSheet: self.useConfirmSheetOnPolishFailure
                )
                self.notifyState()
            }
        }
    }

    private func resolveFirstAvailableChatModel(for server: AskServerProfile, apiKey: String?) async -> String? {
        let result = await client.testProfile(profile: server, apiKey: apiKey, timeout: 6)
        guard result.ok else { return nil }
        cachedModels[server.id] = result.models
        return result.models.first { ModelCatalog.kind(of: $0) == .cleanup }?.id
    }

    // MARK: - Confirm Sheet actions

    func confirmSend(editedPrompt: String) {
        let prompt = editedPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !imageBlockedByNonVisionModel else { return }
        guard case .confirming(let draft) = model.state else { return }
        guard let server = activeServer, !activeModelName.isEmpty else {
            openMissingConfigError(savedPrompt: prompt)
            return
        }
        cancelActiveTask()
        requestGeneration += 1
        let gen = requestGeneration
        let wasEnhanced = draft.enhancementSkippedReason == nil && prompt != draft.originalTranscript
        let validAttachments = draft.attachments.filter { !$0.isRejected }
        model.pendingAttachments = []
        model.sendTurn(
            prompt: prompt,
            raw: draft.originalTranscript,
            attachments: validAttachments,
            wasEnhanced: wasEnhanced,
            serverName: server.name,
            modelName: activeModelName
        )
        notifyState()
        startAnswerStream(gen: gen)
    }

    func confirmSendOriginal() {
        guard case .confirming(let draft) = model.state else { return }
        guard !imageBlockedByNonVisionModel else { return }
        guard let server = activeServer, !activeModelName.isEmpty else {
            openMissingConfigError(savedPrompt: draft.originalTranscript)
            return
        }
        cancelActiveTask()
        requestGeneration += 1
        let gen = requestGeneration
        let validAttachments = draft.attachments.filter { !$0.isRejected }
        model.pendingAttachments = []
        model.sendTurn(
            prompt: draft.originalTranscript,
            raw: draft.originalTranscript,
            attachments: validAttachments,
            wasEnhanced: false,
            serverName: server.name,
            modelName: activeModelName
        )
        notifyState()
        startAnswerStream(gen: gen)
    }

    func cancelConfirm() {
        cancelActiveTask()
        model.handleEscape(paneHasFocus: true)
        notifyState()
    }

    // MARK: - Typed follow-up (sent verbatim — NEVER polished)

    func sendTypedFollowUp(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !imageBlockedByNonVisionModel else { return }
        ensureDefaultServerSynced()
        guard let server = activeServer, server.isConfigured, server.addressProblem == nil else {
            openMissingConfigError(savedPrompt: trimmed)
            return
        }
        cancelActiveTask()
        requestGeneration += 1
        let gen = requestGeneration
        let validAttachments = model.pendingAttachments.filter { !$0.isRejected }
        model.pendingAttachments = []
        if activeModelName.isEmpty {
            model.sendTurn(
                prompt: trimmed,
                raw: trimmed,
                attachments: validAttachments,
                wasEnhanced: false,
                serverName: server.name,
                modelName: ""
            )
            notifyState()
            let apiKey = resolvedAPIKey(for: server)
            activeTask = Task { [weak self] in
                guard let self else { return }
                guard let autoModel = await self.resolveFirstAvailableChatModel(for: server, apiKey: apiKey) else {
                    guard self.requestGeneration == gen, !Task.isCancelled else { return }
                    self.model.failStream(.noModel, savedPrompt: trimmed)
                    self.notifyState()
                    return
                }
                guard self.requestGeneration == gen, !Task.isCancelled else { return }
                self.selectModel(autoModel)
                if !self.model.turns.isEmpty {
                    self.model.turns[self.model.turns.count - 1].modelName = autoModel
                }
                self.startAnswerStream(gen: gen)
            }
            return
        }
        model.sendTurn(
            prompt: trimmed,
            raw: trimmed,
            attachments: validAttachments,
            wasEnhanced: false,
            serverName: server.name,
            modelName: activeModelName
        )
        notifyState()
        startAnswerStream(gen: gen)
    }

    // MARK: - Streaming & recovery

    private func startAnswerStream(gen: Int) {
        screenProblem = nil
        refreshSharedPersonasIfStale()
        guard let server = activeServer else {
            model.failStream(.noServer, savedPrompt: model.turns.last?.sentPrompt ?? "")
            notifyState()
            return
        }
        let modelName = activeModelName
        let apiKey = resolvedAPIKey(for: server)
        let thinking = model.activeThinking
        let timeout = settings.firstTokenTimeoutSeconds
        let promptForError = model.turns.last?.sentPrompt ?? ""
        let useMCP = settings.mcpToolsEnabled
        let shareTimeAndLocation = settings.shareTimeAndLocation
        let customLocation = settings.customLocation
        let enabledMCPServers = settings.mcpServers.filter { $0.enabled && $0.isConfigured && $0.addressProblem == nil }
        let baseSystemPrompt = settings.answerSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)

        // A model without vision gets the words from a picture of the screen.
        let hasScreen = model.turns.contains { $0.attachments.contains { $0.screen != nil } }
        let sendsWords = hasScreen && !isCurrentModelVisionCapable
        let sendsBoth = hasScreen && !sendsWords && (server.isApple || model.turns.contains { $0.attachments.contains { $0.screen?.more.isEmpty == false } })

        let turnStart = Date()
        activeTurnStart = turnStart
        activeTurnFirstSignal = nil
        activeThinkingStart = nil
        activeThinkingAccumulated = 0

        activeTask = Task { [weak self] in
            guard let self else { return }
            if sendsWords || sendsBoth {
                for item in self.model.turns.flatMap(\.attachments) where item.screen != nil && item.screen?.text == nil {
                    self.model.setWords(await self.reading[item.id]?.value ?? "", for: item.id)
                }
                guard self.requestGeneration == gen, !Task.isCancelled else { return }
            }
            let history = self.model.buildConversationMessages()
            let conversationMessages = sendsWords ? AskScreen.wordsOnly(history)
                : sendsBoth ? (server.isApple ? AskScreen.withWordsForApple(history) : AskScreen.withWordsForScrolled(history)) : history
            let screenNote = sendsWords ? AskScreen.textOnlyNote
                : server.isApple && self.model.turns.last?.attachments.contains(where: AskScreen.isCutForApple) == true ? AskScreen.appleCutNote : nil
            var roundTelemetries: [AskResponseTelemetry] = []

            let resolvedLocation: AskLocationInfo? = shareTimeAndLocation
                ? await self.contextProvider.resolveLocation(customOverride: customLocation)
                : nil
            guard self.requestGeneration == gen, !Task.isCancelled else { return }

            // Collect built-in Time/Location tools and enabled MCP tools (best effort: never break plain Ask if an MCP server is down).
            var activeTools: [MCPToolDefinition] = AskLocalContextFormatter.builtInTools(shareTimeAndLocation: shareTimeAndLocation)
            var toolRouter = MCPToolRouter()
            if useMCP && !enabledMCPServers.isEmpty {
                var warnings: [String] = []
                for mcpServer in enabledMCPServers {
                    guard self.requestGeneration == gen, !Task.isCancelled else { return }
                    if let cached = self.cachedMCPTools[mcpServer.id] {
                        for tool in cached {
                            activeTools.append(toolRouter.add(tool, server: mcpServer))
                        }
                    } else {
                        let token = self.store.mcpToken(for: mcpServer.id)
                        do {
                            let discovered = try await self.mcpClient.listTools(profile: mcpServer, apiKey: token, timeout: 6)
                            guard self.requestGeneration == gen, !Task.isCancelled else { return }
                            self.cachedMCPTools[mcpServer.id] = discovered
                            for tool in discovered {
                                activeTools.append(toolRouter.add(tool, server: mcpServer))
                            }
                        } catch let err as MCPError {
                            warnings.append("\(mcpServer.name): \(err.message)")
                        } catch {
                            warnings.append("\(mcpServer.name): unavailable")
                        }
                    }
                }
                self.mcpStatusNote = warnings.isEmpty ? nil : warnings.joined(separator: " ")
            } else {
                self.mcpStatusNote = nil
            }

            var messages: [AskChatMessage] = []
            var sysPrompt = baseSystemPrompt
            if shareTimeAndLocation {
                let ctxBlock = AskLocalContextFormatter.systemContextBlock(
                    date: Date(),
                    timeZone: .current,
                    location: resolvedLocation
                )
                sysPrompt = sysPrompt.isEmpty ? ctxBlock : "\(sysPrompt)\n\n\(ctxBlock)"
            }
            // Tools beyond this Mac's own clock and location: they bring in outside facts.
            let hasLookupTools = activeTools.contains { $0.serverID != AskLocalContextFormatter.localServerID }
            // Apple's model has too little room for the sources of earlier turns.
            let ledger = server.isApple ? nil : AskGrounding.ledgerBlock(turns: self.model.earlierSources())
            var additions: [String] = []
            if !activeTools.isEmpty { additions.append(AskGrounding.toolGuidance) }
            if hasLookupTools || ledger != nil { additions.append(AskGrounding.accuracyRules) }
            if let ledger { additions.append(ledger) }
            // Only when there can be an address worth showing: from a tool, an earlier
            // answer's sources, or the person.
            if !server.isApple, hasLookupTools || ledger != nil || !self.model.personGivenURLs().isEmpty {
                additions.append(AskMedia.guidance)
            }
            for addition in additions {
                sysPrompt = sysPrompt.isEmpty ? addition : "\(sysPrompt)\n\n\(addition)"
            }
            // Last, so it reads as an addition to everything above it.
            let persona = self.settings.effectivePersona
            if let persona {
                let section = AskPersonaRules.promptSection(persona)
                sysPrompt = sysPrompt.isEmpty ? section : "\(sysPrompt)\n\n\(section)"
            }
            self.model.setPersonaNameForCurrentTurn(persona?.name)
            // Looked-up answers should stick to the sources, so sample less freely.
            let temperature: Double? = hasLookupTools ? AskGrounding.lookupTemperature : nil
            if !sysPrompt.isEmpty {
                messages.append(AskChatMessage(role: .system, text: sysPrompt))
            }
            messages.append(contentsOf: conversationMessages)

            do {
                // Each round's results have to share Apple's small limit.
                let maxRounds = server.isApple ? 4 : 7
                for round in 0..<maxRounds {
                    guard self.requestGeneration == gen, !Task.isCancelled else { return }
                    let isFinalRound = (round == maxRounds - 1)
                    var roundMessages = messages
                    if isFinalRound && !activeTools.isEmpty {
                        roundMessages.append(AskChatMessage(
                            role: .system,
                            text: AskGrounding.finalRoundNudge
                        ))
                    }
                    let result = try await self.client.streamChatTurn(
                        profile: server,
                        apiKey: apiKey,
                        model: modelName,
                        messages: roundMessages,
                        thinking: thinking,
                        tools: activeTools,
                        toolChoice: isFinalRound ? "none" : "auto",
                        temperature: temperature,
                        firstSignalTimeout: timeout,
                        onEvent: { [weak self] event in
                            Task { @MainActor in
                                guard let self, self.requestGeneration == gen else { return }
                                switch event {
                                case .thinkingDelta(let chunk):
                                    if self.activeTurnFirstSignal == nil { self.activeTurnFirstSignal = Date() }
                                    if self.activeThinkingStart == nil { self.activeThinkingStart = Date() }
                                    let needsImmediate = self.model.state == .pill(.polishing)
                                        || self.model.turns.last?.thinkingText.isEmpty == true
                                        || self.model.turns.last?.isThinking == false
                                    if !chunk.isEmpty {
                                        self.pendingThinkingDelta += chunk
                                        if needsImmediate {
                                            self.flushPendingStreamDeltas()
                                        } else {
                                            self.scheduleStreamFlush()
                                        }
                                    } else {
                                        self.model.receiveThinkingDelta()
                                        self.notifyState()
                                    }
                                case .contentDelta(let chunk):
                                    if self.activeTurnFirstSignal == nil { self.activeTurnFirstSignal = Date() }
                                    self.pendingAnswerDelta += chunk
                                    let needsTransition = (self.model.state != .streaming && self.model.state != .pill(.streamingMinimized))
                                        || (self.model.turns.last?.isThinking == true)
                                        || (self.model.turns.last?.response.isEmpty == true)
                                    if needsTransition {
                                        self.flushPendingStreamDeltas()
                                    } else {
                                        self.scheduleStreamFlush()
                                    }
                                case .finished:
                                    self.flushPendingStreamDeltas()
                                }
                            }
                        }
                    )
                    guard self.requestGeneration == gen, !Task.isCancelled else { return }
                    if let roundTelemetry = result.telemetry {
                        roundTelemetries.append(roundTelemetry)
                    }

                    if result.toolCalls.isEmpty || isFinalRound {
                        let cleanFinal = result.content.trimmingCharacters(in: .whitespacesAndNewlines)
                        if cleanFinal.isEmpty && isFinalRound {
                            // One plain-text synthesis fallback with no tools declared if the final round emitted only stripped tool XML.
                            let fallbackMessages = roundMessages + [
                                AskChatMessage(
                                    role: .user,
                                    text: AskGrounding.fallbackSynthesisRequest
                                ),
                            ]
                            if let synth = try? await self.client.streamChatTurn(
                                profile: server,
                                apiKey: apiKey,
                                model: modelName,
                                messages: fallbackMessages,
                                thinking: .off,
                                tools: [],
                                temperature: temperature,
                                firstSignalTimeout: timeout,
                                onEvent: { [weak self] event in
                                    Task { @MainActor in
                                        guard let self, self.requestGeneration == gen else { return }
                                        if case .contentDelta(let chunk) = event {
                                            self.pendingAnswerDelta += chunk
                                            let needsImmediate = (self.model.state != .streaming && self.model.state != .pill(.streamingMinimized))
                                                || (self.model.turns.last?.isThinking == true)
                                                || (self.model.turns.last?.response.isEmpty == true)
                                            if needsImmediate {
                                                self.flushPendingStreamDeltas()
                                            } else {
                                                self.scheduleStreamFlush()
                                            }
                                        }
                                    }
                                }
                            ) {
                                if let rt = synth.telemetry { roundTelemetries.append(rt) }
                            }
                        }
                        self.flushPendingStreamDeltas()
                        let thinkSecs = self.pauseThinkingTimer()
                        let merged = AskResponseTelemetry.merged(
                            rounds: roundTelemetries,
                            wallClockSeconds: max(0, Date().timeIntervalSince(turnStart))
                        )
                        self.activeTurnStart = nil
                        self.activeTurnFirstSignal = nil
                        self.activeThinkingStart = nil
                        self.activeThinkingAccumulated = 0
                        let linkNote = self.model.removeUnsourcedLinks()
                        self.model.finishStream(telemetry: merged, thinkingDuration: thinkSecs,
                                                note: [screenNote, result.note, linkNote].compactMap { $0 }.joined(separator: " ").nilIfEmpty)
                        self.notifyState()
                        return
                    }

                    self.flushPendingStreamDeltas()
                    _ = self.pauseThinkingTimer()
                    self.model.clearIntermediateResponseForToolRound()
                    self.notifyState()
                    messages.append(AskChatMessage(role: .assistant, text: result.content, toolCalls: result.toolCalls))
                    for call in result.toolCalls {
                        guard self.requestGeneration == gen, !Task.isCancelled else { return }
                        let route = toolRouter.route(for: call.name)
                        let shownName = route?.toolName ?? call.name
                        let label = Self.toolActivityLabel(name: shownName, argumentsJSON: call.argumentsJSON)
                        let activity = AskToolActivity(toolName: shownName, displayLabel: label, isRunning: true, isError: false)
                        self.model.beginToolActivity(activity)
                        self.notifyState()

                        if call.name == AskLocalContextFormatter.timeToolName {
                            let res = AskLocalContextFormatter.executeTimeTool(argumentsJSON: call.argumentsJSON)
                            self.model.finishToolActivity(id: activity.id, isError: res.isError)
                            self.notifyState()
                            messages.append(AskChatMessage(
                                role: .tool,
                                text: res.text,
                                toolCallID: call.id,
                                toolName: call.name
                            ))
                            continue
                        }

                        if call.name == AskLocalContextFormatter.locationToolName {
                            let freshLoc = await self.contextProvider.resolveLocation(customOverride: customLocation)
                            guard self.requestGeneration == gen, !Task.isCancelled else { return }
                            let res = AskLocalContextFormatter.formatLocationToolResult(freshLoc)
                            self.model.finishToolActivity(id: activity.id, isError: res.isError)
                            self.notifyState()
                            messages.append(AskChatMessage(
                                role: .tool,
                                text: res.text,
                                toolCallID: call.id,
                                toolName: call.name
                            ))
                            continue
                        }

                        guard let route else {
                            self.model.finishToolActivity(id: activity.id, isError: true)
                            messages.append(AskChatMessage(
                                role: .tool,
                                text: "Tool '\(call.name)' is not available.",
                                toolCallID: call.id,
                                toolName: call.name
                            ))
                            continue
                        }

                        let token = self.store.mcpToken(for: route.server.id)
                        do {
                            let callResult = try await self.mcpClient.callTool(
                                profile: route.server,
                                apiKey: token,
                                name: route.toolName,
                                argumentsJSON: call.argumentsJSON,
                                timeout: 45
                            )
                            guard self.requestGeneration == gen, !Task.isCancelled else { return }
                            self.model.finishToolActivity(id: activity.id, isError: callResult.isError)
                            if !callResult.isError {
                                self.model.recordToolEvidence(AskGrounding.evidence(
                                    toolName: route.toolName, argumentsJSON: call.argumentsJSON, resultText: callResult.text
                                ))
                            }
                            self.notifyState()
                            messages.append(AskChatMessage(
                                role: .tool,
                                text: callResult.text,
                                toolCallID: call.id,
                                toolName: call.name
                            ))
                        } catch let err as MCPError {
                            guard self.requestGeneration == gen, !Task.isCancelled else { return }
                            self.model.finishToolActivity(id: activity.id, isError: true)
                            self.notifyState()
                            messages.append(AskChatMessage(
                                role: .tool,
                                text: "Tool call failed: \(err.message)",
                                toolCallID: call.id,
                                toolName: call.name
                            ))
                        } catch {
                            guard self.requestGeneration == gen, !Task.isCancelled else { return }
                            self.model.finishToolActivity(id: activity.id, isError: true)
                            self.notifyState()
                            messages.append(AskChatMessage(
                                role: .tool,
                                text: "Tool call failed.",
                                toolCallID: call.id,
                                toolName: call.name
                            ))
                        }
                    }
                }
                self.flushPendingStreamDeltas()
                let thinkSecs = self.pauseThinkingTimer()
                let merged = AskResponseTelemetry.merged(
                    rounds: roundTelemetries,
                    wallClockSeconds: max(0, Date().timeIntervalSince(turnStart))
                )
                self.activeTurnStart = nil
                self.activeTurnFirstSignal = nil
                self.activeThinkingStart = nil
                self.activeThinkingAccumulated = 0
                let linkNote = self.model.removeUnsourcedLinks()
                self.model.finishStream(telemetry: merged, thinkingDuration: thinkSecs,
                                        note: [screenNote, linkNote].compactMap { $0 }.joined(separator: " ").nilIfEmpty)
                self.notifyState()
            } catch {
                guard self.requestGeneration == gen, !Task.isCancelled else { return }
                self.flushPendingStreamDeltas()
                self.activeTurnStart = nil
                self.activeTurnFirstSignal = nil
                self.activeThinkingStart = nil
                self.activeThinkingAccumulated = 0
                let llmError = (error as? AskLLMError) ?? .notReached(error.localizedDescription)
                self.model.failStream(llmError, savedPrompt: promptForError)
                self.notifyState()
            }
        }
    }

    static func toolActivityLabel(name: String, argumentsJSON: String) -> String {
        let obj = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8)) as? [String: Any]) ?? [:]
        switch name {
        case "web_search":
            if let q = obj["query"] as? String, !q.isEmpty {
                let short = q.count > 36 ? String(q.prefix(34)) + "…" : q
                return "Searching: \"\(short)\""
            }
            return "Searching the web"
        case "web_scrape":
            if let raw = obj["url"] as? String, let host = URL(string: raw)?.host {
                return "Reading: \(host)"
            }
            return "Reading page"
        case "web_crawl":
            if let raw = obj["url"] as? String, let host = URL(string: raw)?.host {
                return "Crawling: \(host)"
            }
            return "Crawling site"
        case "weather_current":
            if let loc = obj["location"] as? String, !loc.isEmpty {
                return "Weather in \(loc)"
            }
            return "Checking current weather"
        case "weather_forecast":
            if let loc = obj["location"] as? String, !loc.isEmpty {
                return "Forecast for \(loc)"
            }
            return "Checking forecast"
        case "weather_alerts":
            if let loc = obj["location"] as? String, !loc.isEmpty {
                return "Weather alerts: \(loc)"
            }
            return "Checking weather alerts"
        case AskLocalContextFormatter.timeToolName:
            if let tz = obj["timezone"] as? String, !tz.isEmpty {
                return "Checking time (\(tz))"
            }
            return "Checking current time"
        case AskLocalContextFormatter.locationToolName:
            return "Checking your location"
        default:
            return "Running \(name)"
        }
    }

    func toggleMCPTools() {
        settings.mcpToolsEnabled.toggle()
        store.save(settings)
        objectWillChange.send()
    }

    func refreshMCPTools(for serverID: UUID? = nil) {
        let targets: [MCPServerProfile]
        if let serverID, let found = settings.mcpServers.first(where: { $0.id == serverID }) {
            targets = [found]
        } else {
            targets = settings.mcpServers.filter { $0.enabled }
        }
        for server in targets where server.isConfigured && server.addressProblem == nil {
            let token = store.mcpToken(for: server.id)
            Task { [weak self] in
                guard let self else { return }
                if let tools = try? await self.mcpClient.listTools(profile: server, apiKey: token, timeout: 6) {
                    self.cachedMCPTools[server.id] = tools
                }
            }
        }
    }

    var hasEnabledMCPServer: Bool {
        settings.mcpServers.contains { $0.enabled && $0.isConfigured && $0.addressProblem == nil }
    }

    var enabledMCPServerNames: [String] {
        settings.mcpServers
            .filter { $0.enabled && $0.isConfigured && $0.addressProblem == nil }
            .map(\.name)
    }

    func stopStreaming() {
        flushPendingStreamDeltas()
        let partialTelemetry = buildPartialTelemetry()
        let thinkSecs = pauseThinkingTimer()
        cancelActiveTask()
        model.stopStream(telemetry: partialTelemetry, thinkingDuration: thinkSecs)
        notifyState()
    }

    private func pauseThinkingTimer() -> TimeInterval? {
        if let start = activeThinkingStart {
            activeThinkingAccumulated += max(0, Date().timeIntervalSince(start))
            activeThinkingStart = nil
        }
        return activeThinkingAccumulated > 0 ? activeThinkingAccumulated : nil
    }

    private func buildPartialTelemetry() -> AskResponseTelemetry? {
        guard let turnStart = activeTurnStart,
              let partial = model.turns.last?.response,
              !partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let endDate = Date()
        let totalDuration = max(0, endDate.timeIntervalSince(turnStart))
        let ttft = activeTurnFirstSignal.map { max(0, $0.timeIntervalSince(turnStart)) }
        let genDuration = activeTurnFirstSignal.map { max(0, endDate.timeIntervalSince($0)) } ?? totalDuration
        let estimatedOut = max(1, (partial.count + 3) / 4)
        return AskResponseTelemetry(
            estimatedOutputTokens: estimatedOut,
            timeToFirstTokenSeconds: ttft,
            generationDurationSeconds: genDuration,
            totalDurationSeconds: totalDuration
        )
    }

    func retryLast() {
        guard let server = activeServer, !activeModelName.isEmpty else {
            openMissingConfigError(savedPrompt: model.turns.last?.sentPrompt ?? "")
            return
        }
        cancelActiveTask()
        requestGeneration += 1
        let gen = requestGeneration
        if model.replaceAndRetryLastTurn(serverName: server.name, modelName: activeModelName) == nil,
           case .error(let err) = model.state, !err.savedPrompt.isEmpty {
            model.sendTurn(
                prompt: err.savedPrompt,
                raw: err.rawTranscript,
                attachments: [],
                wasEnhanced: false,
                serverName: server.name,
                modelName: activeModelName
            )
        }
        notifyState()
        startAnswerStream(gen: gen)
    }

    func sendAsIsAfterPolishFailure() {
        guard case .error(let err) = model.state, !err.savedPrompt.isEmpty else { return }
        sendTypedFollowUp(err.savedPrompt)
    }

    func startNewChatWithLastPrompt() -> String? {
        cancelActiveTask()
        let carried = model.startNewChatCarryingLastPrompt()
        notifyState()
        return carried
    }

    // MARK: - Inline controls

    func selectServer(_ id: UUID) {
        guard let server = settings.choices.first(where: { $0.id == id }) else { return }
        let wasApple = usesApple
        settings.activeServerID = id
        settings.activeModel = server.isApple ? "" : server.defaultModel
        if server.isApple || wasApple {
            model.activeThinking = settings.effectiveThinking
        } else if let serverThinking = server.defaultThinking {
            model.activeThinking = serverThinking
        }
        store.save(settings)
        refreshModels(for: id)
        onSettingsChanged?()
        objectWillChange.send()
    }

    func selectModel(_ modelID: String) {
        guard !usesApple else { return }
        settings.activeModel = modelID
        if let idx = settings.servers.firstIndex(where: { $0.id == activeServer?.id }) {
            settings.servers[idx].defaultModel = modelID
        }
        store.save(settings)
        onSettingsChanged?()
        objectWillChange.send()
    }

    // MARK: - Personas

    var currentPersona: AskPersona? { settings.effectivePersona }

    var personaOptions: [AskPersonaOption] {
        let usable = settings.personas.filter(\.isUsable)
        return usable.isEmpty ? [] : AskPersonaRules.options(personas: usable, defaultID: settings.defaultPersonaID)
    }

    func isPersonaChosen(_ option: AskPersonaOption) -> Bool {
        AskPersonaRules.isChosen(option, choice: settings.personaChoice, personas: settings.personas)
    }

    /// Sets the persona menu: a persona id, `AskPersonaRules.none`, or nil for the default.
    /// It applies from the next message and stays for later chats.
    func choosePersona(_ value: String?) {
        var changed = settings
        changed.personaChoice = value
        updateSettings(changed)
    }

    /// Drafts a persona from a description with the Ask model. Never fails: a slow, absent or
    /// confused model costs only the wording, and the person gets a plain draft to edit.
    func draftPersona(from description: String) async -> (persona: AskPersona, usedFallback: Bool) {
        let fallback = AskPersonaDraft.fallback(description: description)
        guard let server = activeServer else { return (fallback, true) }
        let reply = try? await client.shortAnswer(
            profile: server, apiKey: resolvedAPIKey(for: server), model: activeModelName,
            systemPrompt: AskPersonaDraft.systemPrompt, userText: AskPersonaDraft.userMessage(description),
            timeout: 45
        )
        if let reply, let persona = AskPersonaDraft.parse(reply: reply, description: description) {
            return (persona, false)
        }
        return (fallback, true)
    }

    func setThinkingLevel(_ level: ThinkingLevel) {
        model.activeThinking = level
        objectWillChange.send()
    }

    func stepThinkingUp() {
        setThinkingLevel(model.activeThinking.next())
    }

    func stepThinkingDown() {
        setThinkingLevel(model.activeThinking.previous())
    }

    func refreshModels(for serverID: UUID? = nil) {
        let targets: [AskServerProfile]
        if let serverID, let found = settings.servers.first(where: { $0.id == serverID }) {
            targets = [found]
        } else {
            targets = settings.servers
        }
        for profile in targets where profile.isConfigured && profile.addressProblem == nil {
            guard !refreshingServers.contains(profile.id) else { continue }
            refreshingServers.insert(profile.id)
            let key = resolvedAPIKey(for: profile)
            Task { [weak self] in
                guard let self else { return }
                let result = await self.client.testProfile(profile: profile, apiKey: key, timeout: 6)
                self.refreshingServers.remove(profile.id)
                if result.ok {
                    self.cachedModels[profile.id] = result.models
                }
            }
        }
    }

    // MARK: - Attachments

    func addFiles(urls: [URL]) {
        for url in urls {
            let validCount = currentAttachmentList().filter { !$0.isRejected }.count
            let item = AskAttachment.fromFile(url: url, existingValidCount: validCount)
            appendAttachment(item)
        }
    }

    func addPastedImage(_ image: NSImage) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        let validCount = currentAttachmentList().filter { !$0.isRejected }.count
        let name = "screenshot-\(Int(Date().timeIntervalSince1970)).png"
        appendAttachment(AskAttachment.fromImageData(png, filename: name, mimeType: "image/png", existingValidCount: validCount))
    }

    /// Adds one picture of what the person picks. It is shown before anything is sent.
    func addScreen(_ choice: ScreenChoice) {
        // A second try replaces a picker that was left open.
        latestPick += 1
        let pick = latestPick
        isAddingScreen = true
        screenProblem = nil
        // Whether the model sees pictures decides what is sent, so find out now.
        if let server = activeServer, !server.isApple, cachedModels[server.id] == nil { refreshModels(for: server.id) }
        let chat = chatNumber
        Task { [weak self] in
            guard let self else { return }
            defer { if pick == self.latestPick { self.isAddingScreen = false } }
            do {
                guard let shot = try await self.screenPicker.pick(choice, aroundPicture: { [weak self] in self?.onHideForPicture?($0) }) else { return }
                let count = self.currentAttachmentList().filter { !$0.isRejected }.count
                let item = await AskScreen.attachment(shot.image, more: shot.more, name: shot.name, existingValidCount: count)
                guard chat == self.chatNumber else { return }
                self.model.openForAttachment()
                self.appendAttachment(item)
                self.screenProblem = shot.note
                if !item.isRejected { self.readWords(shot, for: item.id) }
            } catch {
                guard chat == self.chatNumber else { return }
                self.model.openForAttachment()
                self.screenProblem = ((error as? ScreenPickError) ?? .failed).message
            }
            self.notifyState()
            self.onFocusRequested?()
        }
    }

    /// Reads the words in the background, so the picture shows at once.
    private func readWords(_ shot: ScreenShot, for id: UUID) {
        let task = Task.detached { await AskScreen.readText(shot.image, more: shot.more) }
        reading[id] = task
        Task { [weak self] in
            let words = await task.value
            guard let self, self.reading.removeValue(forKey: id) != nil else { return }
            self.model.setWords(words, for: id)
        }
    }

    func removeAttachment(_ id: UUID) {
        reading.removeValue(forKey: id)?.cancel()
        screenProblem = nil
        if case .confirming(var draft) = model.state {
            draft.attachments.removeAll { $0.id == id }
            model.state = .confirming(draft)
        } else {
            model.pendingAttachments.removeAll { $0.id == id }
        }
        objectWillChange.send()
    }

    private func currentAttachmentList() -> [AskAttachment] {
        if case .confirming(let draft) = model.state { return draft.attachments }
        return model.pendingAttachments
    }

    private func appendAttachment(_ item: AskAttachment) {
        if case .confirming(var draft) = model.state {
            draft.attachments.append(item)
            model.state = .confirming(draft)
        } else {
            model.pendingAttachments.append(item)
        }
        objectWillChange.send()
    }

    // MARK: - Copy, Insert, Window

    func copyText(_ text: String, itemID: String) {
        _ = Insertion.copy(text)
        copiedItemID = itemID
        copyResetTask?.cancel()
        copyResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.copiedItemID == itemID { self.copiedItemID = nil }
        }
    }

    func insertLastResponse() {
        guard let response = model.turns.last?.response, !response.isEmpty else { return }
        appTracker.insertText(response) { [weak self] ok, copiedInstead in
            guard let self else { return }
            if !ok {
                self.insertFeedback = "Could not insert"
            } else if copiedInstead {
                self.insertFeedback = "Copied to clipboard"
            } else {
                self.insertFeedback = "Inserted"
            }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self?.insertFeedback = nil
            }
        }
    }

    func minimize() {
        model.minimize()
        notifyState()
    }

    func expand() {
        model.expandFromPill()
        notifyState()
    }

    func newChat() {
        cancelActiveTask()
        model.newChat()
        notifyState()
    }

    func close() {
        cancelActiveTask()
        model.close()
        notifyState()
    }

    func handleEscape(paneHasFocus: Bool) -> Bool {
        let wasStreaming = model.state == .streaming
        let consumed = model.handleEscape(paneHasFocus: paneHasFocus)
        if consumed && wasStreaming { cancelActiveTask() }
        if consumed { notifyState() }
        return consumed
    }

    func openSettings() {
        onOpenSettings?()
    }

    // MARK: - Helpers

    private func openMissingConfigError(savedPrompt: String) {
        model.state = .error(AskErrorState(
            title: "No AI server ready",
            detail: "Configure a server and pick a model in Ask Settings.",
            savedPrompt: savedPrompt,
            rawTranscript: savedPrompt,
            canRetry: false,
            canSendAsIs: false,
            canSwitchServer: canSwitchServer,
            canStartNewChat: false,
            pointsToAPIKey: false
        ))
        notifyState()
    }

    private func scheduleStreamFlush() {
        guard streamFlushTask == nil else { return }
        streamFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 33_000_000)
            guard let self, !Task.isCancelled else { return }
            self.streamFlushTask = nil
            self.flushPendingStreamDeltas()
        }
    }

    private func flushPendingStreamDeltas() {
        streamFlushTask?.cancel()
        streamFlushTask = nil

        let thinkChunk = pendingThinkingDelta
        let answerChunk = pendingAnswerDelta
        pendingThinkingDelta = ""
        pendingAnswerDelta = ""

        var changed = false
        if !thinkChunk.isEmpty {
            if let last = model.turns.last,
               !last.isThinking,
               !last.thinkingText.isEmpty,
               !last.thinkingText.hasSuffix("\n") {
                model.appendThinkingDelta("\n\n")
            }
            model.appendThinkingDelta(thinkChunk)
            changed = true
        }
        if !answerChunk.isEmpty {
            let thinkSecs = pauseThinkingTimer()
            let needsTransition = (model.state != .streaming && model.state != .pill(.streamingMinimized))
                || (model.turns.last?.isThinking == true)
            if needsTransition {
                model.receiveFirstAnswerToken(thinkingDuration: thinkSecs)
            }
            model.appendAnswerDelta(answerChunk)
            changed = true
        }
        if changed {
            notifyState()
        }
    }

    private func cancelActiveTask() {
        requestGeneration += 1
        streamFlushTask?.cancel()
        streamFlushTask = nil
        pendingThinkingDelta = ""
        pendingAnswerDelta = ""
        activeTask?.cancel()
        activeTask = nil
        activeTurnStart = nil
        activeTurnFirstSignal = nil
        activeThinkingStart = nil
        activeThinkingAccumulated = 0
    }

    private func notifyState() {
        let current = model.state
        if current == .hidden {
            chatNumber += 1
            reading.values.forEach { $0.cancel() }
            reading = [:]
            screenProblem = nil
        }
        if current != lastNotifiedWindowState {
            lastNotifiedWindowState = current
            onStateChanged?(current)
        }
    }

    /// Populates conversation state in-memory for layout and snapshot tests without network calls.
    func loadStateForTesting(_ newState: AskConversationState, serverName: String? = nil, modelName: String? = nil) {
        if let serverName {
            let profile = AskServerProfile(name: serverName, address: "http://127.0.0.1:8000", defaultModel: modelName ?? "")
            settings.servers = [profile]
            settings.activeServerID = profile.id
            if let modelName {
                settings.activeModel = modelName
            }
        }
        model = newState
        lastNotifiedWindowState = newState.state
    }

    private func shortModelName(_ name: String) -> String {
        guard name.count > 22 else { return name }
        return String(name.prefix(20)) + "…"
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
