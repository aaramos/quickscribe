import Foundation

/// Live or completed MCP tool activity shown cleanly inside a turn.
public struct AskToolActivity: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let toolName: String
    public let displayLabel: String
    public var isRunning: Bool
    public var isError: Bool

    public init(id: UUID = UUID(), toolName: String, displayLabel: String, isRunning: Bool = true, isError: Bool = false) {
        self.id = id
        self.toolName = toolName
        self.displayLabel = displayLabel
        self.isRunning = isRunning
        self.isError = isError
    }
}

/// One prompt-and-answer turn shown together inside the Ask conversation pane.
public struct AskTurn: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var rawTranscript: String
    public var sentPrompt: String
    public var attachments: [AskAttachment]
    public var response: String
    public var toolActivities: [AskToolActivity]
    public var isIncomplete: Bool
    public var isStreaming: Bool
    public var wasEnhanced: Bool
    public var serverName: String
    public var modelName: String
    public var thinkingLevel: ThinkingLevel
    public var telemetry: AskResponseTelemetry?
    public var thinkingText: String
    public var isThinking: Bool
    public var thinkingDurationSeconds: TimeInterval?
    /// Something the person should know about how this was answered.
    public var note: String?
    /// The persona this turn was answered with, if any.
    public var personaName: String?
    /// Pages and search results the tools returned while answering this turn.
    public var sources: [AskSource] = []
    /// Every address a tool result showed during this turn, normalized.
    public var seenURLs: Set<String> = []

    public init(
        id: UUID = UUID(),
        rawTranscript: String,
        sentPrompt: String,
        attachments: [AskAttachment] = [],
        response: String = "",
        toolActivities: [AskToolActivity] = [],
        isIncomplete: Bool = false,
        isStreaming: Bool = false,
        wasEnhanced: Bool = true,
        serverName: String = "",
        modelName: String = "",
        thinkingLevel: ThinkingLevel = .low,
        telemetry: AskResponseTelemetry? = nil,
        thinkingText: String = "",
        isThinking: Bool = false,
        thinkingDurationSeconds: TimeInterval? = nil
    ) {
        self.id = id
        self.rawTranscript = rawTranscript
        self.sentPrompt = sentPrompt
        self.attachments = attachments
        self.response = response
        self.toolActivities = toolActivities
        self.isIncomplete = isIncomplete
        self.isStreaming = isStreaming
        self.wasEnhanced = wasEnhanced
        self.serverName = serverName
        self.modelName = modelName
        self.thinkingLevel = thinkingLevel
        self.telemetry = telemetry
        self.thinkingText = thinkingText
        self.isThinking = isThinking
        self.thinkingDurationSeconds = thinkingDurationSeconds
    }
}

/// Editable draft shown on the Review Ask confirmation sheet.
public struct ConfirmDraft: Equatable, Sendable {
    public var originalTranscript: String
    public var enhancedPrompt: String
    public var enhancementSkippedReason: String?
    public var attachments: [AskAttachment]

    public init(
        originalTranscript: String,
        enhancedPrompt: String,
        enhancementSkippedReason: String? = nil,
        attachments: [AskAttachment] = []
    ) {
        self.originalTranscript = originalTranscript
        self.enhancedPrompt = enhancedPrompt
        self.enhancementSkippedReason = enhancementSkippedReason
        self.attachments = attachments
    }
}

public enum AskPillStatus: Equatable, Sendable {
    case polishing
    case thinking(ThinkingLevel)
    case runningTool(String)
    case streamingMinimized
    case doneMinimized(hasUnread: Bool)
}

public struct AskErrorState: Equatable, Sendable {
    public var title: String
    public var detail: String
    public var savedPrompt: String
    public var rawTranscript: String
    public var canRetry: Bool
    public var canSendAsIs: Bool
    public var canSwitchServer: Bool
    public var canStartNewChat: Bool
    public var pointsToAPIKey: Bool

    public init(
        title: String,
        detail: String,
        savedPrompt: String = "",
        rawTranscript: String = "",
        canRetry: Bool = true,
        canSendAsIs: Bool = false,
        canSwitchServer: Bool = true,
        canStartNewChat: Bool = false,
        pointsToAPIKey: Bool = false
    ) {
        self.title = title
        self.detail = detail
        self.savedPrompt = savedPrompt
        self.rawTranscript = rawTranscript
        self.canRetry = canRetry
        self.canSendAsIs = canSendAsIs
        self.canSwitchServer = canSwitchServer
        self.canStartNewChat = canStartNewChat
        self.pointsToAPIKey = pointsToAPIKey
    }
}

public enum AskWindowState: Equatable, Sendable {
    case hidden
    case confirming(ConfirmDraft)
    case pill(AskPillStatus)
    case streaming
    case done
    case error(AskErrorState)
}

/// Pure, UI-free state machine governing the Ask pane and conversation lifecycle.
public struct AskConversationState: Equatable, Sendable {
    public var state: AskWindowState = .hidden
    public var turns: [AskTurn] = []
    public var pendingAttachments: [AskAttachment] = []
    public var activeThinking: ThinkingLevel = .low
    public var isPolishingInPane: Bool = false

    private var isPaneCurrentlyOpen: Bool {
        state == .done || state == .streaming
    }

    public init(activeThinking: ThinkingLevel = .low) {
        self.activeThinking = activeThinking
    }

    public mutating func beginPolish() {
        if isPaneCurrentlyOpen {
            isPolishingInPane = true
            state = .streaming
        } else {
            isPolishingInPane = false
            state = .pill(.polishing)
        }
    }

    public mutating func polishSucceeded(
        kind: AskModeKind,
        raw: String,
        polished: String,
        serverName: String,
        modelName: String
    ) {
        let keepOpen = isPaneCurrentlyOpen
        isPolishingInPane = false
        switch kind {
        case .quick:
            sendTurn(
                prompt: polished,
                raw: raw,
                attachments: pendingAttachments,
                wasEnhanced: true,
                serverName: serverName,
                modelName: modelName,
                forceKeepPaneOpen: keepOpen
            )
            pendingAttachments = []
        case .review:
            state = .confirming(ConfirmDraft(
                originalTranscript: raw,
                enhancedPrompt: polished,
                enhancementSkippedReason: nil,
                attachments: pendingAttachments
            ))
        }
    }

    /// M1 uses a compact "Send as-is" card; M2+ opens the Confirm sheet prefilled with raw words.
    public mutating func polishFailed(raw: String, reason: String, useConfirmSheet: Bool) {
        isPolishingInPane = false
        if useConfirmSheet {
            state = .confirming(ConfirmDraft(
                originalTranscript: raw,
                enhancedPrompt: raw,
                enhancementSkippedReason: reason,
                attachments: pendingAttachments
            ))
        } else {
            state = .error(AskErrorState(
                title: "Could not polish prompt",
                detail: "\(reason) You can send your words as-is or try again.",
                savedPrompt: raw,
                rawTranscript: raw,
                canRetry: false,
                canSendAsIs: true,
                canSwitchServer: true,
                canStartNewChat: false,
                pointsToAPIKey: false
            ))
        }
    }

    public mutating func sendTurn(
        prompt: String,
        raw: String,
        attachments: [AskAttachment],
        wasEnhanced: Bool,
        serverName: String,
        modelName: String,
        forceKeepPaneOpen: Bool = false
    ) {
        let keepOpen = forceKeepPaneOpen || isPaneCurrentlyOpen
        isPolishingInPane = false
        let turn = AskTurn(
            rawTranscript: raw,
            sentPrompt: prompt,
            attachments: attachments,
            response: "",
            isIncomplete: false,
            isStreaming: true,
            wasEnhanced: wasEnhanced,
            serverName: serverName,
            modelName: modelName,
            thinkingLevel: activeThinking
        )
        turns.append(turn)
        state = keepOpen ? .streaming : .pill(.thinking(activeThinking))
    }

    /// Replaces the failed/incomplete last turn in place so Retry never duplicates a message.
    @discardableResult
    public mutating func replaceAndRetryLastTurn(serverName: String, modelName: String) -> AskTurn? {
        guard !turns.isEmpty else { return nil }
        let keepOpen = isPaneCurrentlyOpen || turns.count > 1
        isPolishingInPane = false
        let idx = turns.count - 1
        turns[idx].response = ""
        turns[idx].toolActivities = []
        turns[idx].telemetry = nil
        turns[idx].note = nil
        turns[idx].thinkingText = ""
        turns[idx].isThinking = false
        turns[idx].thinkingDurationSeconds = nil
        turns[idx].isIncomplete = false
        turns[idx].isStreaming = true
        turns[idx].serverName = serverName
        turns[idx].modelName = modelName
        turns[idx].thinkingLevel = activeThinking
        state = keepOpen ? .streaming : .pill(.thinking(activeThinking))
        return turns[idx]
    }

    /// Builds the full in-session chat message history sent with each follow-up until the pane is closed.
    public func buildConversationMessages() -> [AskChatMessage] {
        var messages: [AskChatMessage] = []
        for (idx, turn) in turns.enumerated() {
            let isLast = idx == turns.count - 1
            if isLast {
                messages.append(AskChatMessage(role: .user, text: turn.sentPrompt, attachments: turn.attachments))
            } else {
                guard !turn.response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                messages.append(AskChatMessage(role: .user, text: turn.sentPrompt, attachments: turn.attachments))
                messages.append(AskChatMessage(role: .assistant, text: turn.response))
            }
        }
        return messages
    }

    public mutating func receiveThinkingDelta() {
        if case .pill(.thinking) = state { return }
        if case .pill(.streamingMinimized) = state { return }
        if case .pill(.polishing) = state {
            state = .pill(.thinking(activeThinking))
        }
    }

    public mutating func appendThinkingDelta(_ delta: String) {
        guard !delta.isEmpty else { return }
        if !turns.isEmpty {
            let idx = turns.count - 1
            turns[idx].thinkingText += delta
            turns[idx].isThinking = true
        }
        receiveThinkingDelta()
    }

    public mutating func beginToolActivity(_ activity: AskToolActivity) {
        guard !turns.isEmpty else { return }
        turns[turns.count - 1].toolActivities.append(activity)
        if case .pill(.thinking) = state {
            state = .pill(.runningTool(activity.displayLabel))
        }
    }

    public mutating func finishToolActivity(id: UUID, isError: Bool) {
        guard !turns.isEmpty else { return }
        let last = turns.count - 1
        if let idx = turns[last].toolActivities.firstIndex(where: { $0.id == id }) {
            turns[last].toolActivities[idx].isRunning = false
            turns[last].toolActivities[idx].isError = isError
        }
        if case .pill(.runningTool) = state {
            state = .pill(.thinking(activeThinking))
        }
    }

    public mutating func receiveFirstAnswerToken(thinkingDuration: TimeInterval? = nil) {
        if !turns.isEmpty {
            let idx = turns.count - 1
            turns[idx].isThinking = false
            if let thinkingDuration, thinkingDuration > 0 {
                turns[idx].thinkingDurationSeconds = thinkingDuration
            }
        }
        switch state {
        case .pill(.polishing), .pill(.thinking), .pill(.runningTool):
            state = .streaming
        case .pill(.streamingMinimized):
            // Respect minimized state until the user expands.
            break
        default:
            state = .streaming
        }
    }

    public mutating func appendAnswerDelta(_ delta: String) {
        guard !turns.isEmpty else { return }
        turns[turns.count - 1].response += delta
    }

    public mutating func setPersonaNameForCurrentTurn(_ name: String?) {
        guard !turns.isEmpty else { return }
        turns[turns.count - 1].personaName = name
    }

    /// Remembers what a tool result showed, for the link check and for later turns.
    public mutating func recordToolEvidence(_ evidence: AskToolEvidence) {
        guard !turns.isEmpty, !evidence.isEmpty else { return }
        let idx = turns.count - 1
        turns[idx].sources = AskGrounding.merged(turns[idx].sources + evidence.sources)
        turns[idx].seenURLs.formUnion(evidence.seenURLs)
    }

    /// The sources of each finished turn before the current one, oldest first.
    public func earlierSources() -> [[AskSource]] {
        turns.dropLast().map(\.sources)
    }

    /// Addresses the answer may link to: those any tool showed in this chat. Empty when no
    /// tool returned an address, and then links are not checked at all.
    public func toolSeenURLs() -> Set<String> {
        turns.reduce(into: Set<String>()) { $0.formUnion($1.seenURLs) }
    }

    /// Addresses the person gave: in what they said, typed, or showed on screen.
    public func personGivenURLs() -> Set<String> {
        var urls = Set<String>()
        for turn in turns {
            urls.formUnion(AskGrounding.urls(in: turn.rawTranscript))
            urls.formUnion(AskGrounding.urls(in: turn.sentPrompt))
            for item in turn.attachments {
                if let words = item.screen?.text { urls.formUnion(AskGrounding.urls(in: words)) }
            }
        }
        return urls
    }

    /// Removes links no tool returned from the finished answer. Returns a note for the
    /// person when any were removed.
    /// Whether a tool returned this address or the person gave it. The answer view loads a
    /// picture by itself only then.
    public func isSourcedMedia(_ address: String) -> Bool {
        AskMedia.isSourced(address, allowed: toolSeenURLs().union(personGivenURLs()))
    }

    public mutating func removeUnsourcedLinks() -> String? {
        let seen = toolSeenURLs()
        guard !seen.isEmpty, let last = turns.last else { return nil }
        let check = AskGrounding.checkLinks(in: last.response, allowed: seen.union(personGivenURLs()))
        guard check.removed > 0 else { return nil }
        turns[turns.count - 1].response = check.text
        return AskGrounding.removedLinksNote(check.removed)
    }

    public mutating func clearIntermediateResponseForToolRound() {
        guard !turns.isEmpty else { return }
        turns[turns.count - 1].response = ""
    }

    public mutating func finishStream(telemetry: AskResponseTelemetry? = nil, thinkingDuration: TimeInterval? = nil, note: String? = nil) {
        if !turns.isEmpty {
            let idx = turns.count - 1
            turns[idx].note = note
            turns[idx].isStreaming = false
            turns[idx].isThinking = false
            turns[idx].telemetry = telemetry
            if turns[idx].thinkingDurationSeconds == nil,
               let thinkingDuration, thinkingDuration > 0,
               !turns[idx].thinkingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                turns[idx].thinkingDurationSeconds = thinkingDuration
            }
        }
        if case .pill(.streamingMinimized) = state {
            state = .pill(.doneMinimized(hasUnread: true))
        } else {
            state = .done
        }
    }

    public mutating func stopStream(telemetry: AskResponseTelemetry? = nil, thinkingDuration: TimeInterval? = nil) {
        if !turns.isEmpty {
            let idx = turns.count - 1
            turns[idx].isStreaming = false
            turns[idx].isThinking = false
            turns[idx].isIncomplete = true
            if let telemetry {
                turns[idx].telemetry = telemetry
            }
            if turns[idx].thinkingDurationSeconds == nil,
               let thinkingDuration, thinkingDuration > 0,
               !turns[idx].thinkingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                turns[idx].thinkingDurationSeconds = thinkingDuration
            }
        }
        state = .done
    }

    public mutating func failStream(_ error: AskLLMError, savedPrompt: String) {
        let hadPartial = !(turns.last?.response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if !turns.isEmpty {
            let idx = turns.count - 1
            turns[idx].isStreaming = false
            turns[idx].isThinking = false
            turns[idx].isIncomplete = true
        }
        if hadPartial {
            // Preserve partial streamed output directly in the conversation pane.
            state = .done
            return
        }
        state = .error(AskErrorState(
            title: error.title,
            detail: error.detail,
            savedPrompt: savedPrompt,
            rawTranscript: turns.last?.rawTranscript ?? savedPrompt,
            canRetry: !savedPrompt.isEmpty,
            canSendAsIs: false,
            canSwitchServer: true,
            canStartNewChat: error.isContextOverflow,
            pointsToAPIKey: error.pointsToAPIKey
        ))
    }

    public mutating func minimize() {
        switch state {
        case .streaming:
            state = .pill(.streamingMinimized)
        case .done:
            state = .pill(.doneMinimized(hasUnread: false))
        default:
            break
        }
    }

    public mutating func expandFromPill() {
        switch state {
        case .pill(.streamingMinimized):
            state = .streaming
        case .pill(.doneMinimized):
            state = .done
        case .pill(.thinking), .pill(.polishing), .pill(.runningTool):
            state = .streaming
        default:
            break
        }
    }

    /// Safe Escape: only stops or closes Ask when the Ask pane actually has keyboard focus.
    /// Returns true if the event was consumed.
    @discardableResult
    public mutating func handleEscape(paneHasFocus: Bool) -> Bool {
        switch state {
        case .hidden:
            return false
        case .confirming:
            // They belonged to the question that was cancelled, not to the next one.
            pendingAttachments.removeAll()
            state = turns.isEmpty ? .hidden : .done
            return true
        case .pill:
            // Global Esc can cancel waiting only if caller explicitly passes paneHasFocus = true.
            guard paneHasFocus else { return false }
            close()
            return true
        case .streaming:
            guard paneHasFocus else { return false }
            stopStream()
            return true
        case .done, .error:
            guard paneHasFocus else { return false }
            close()
            return true
        }
    }

    /// Opens the conversation window, so something added can be seen before it is sent.
    public mutating func openForAttachment() {
        switch state {
        case .hidden, .error: state = .done
        case .pill: expandFromPill()
        case .confirming, .streaming, .done: break
        }
    }

    /// Fills in the words of a screen picture, wherever it has got to.
    public mutating func setWords(_ text: String, for id: UUID) {
        func fill(_ items: [AskAttachment]) -> [AskAttachment] { items.map { $0.id == id ? $0.withWords(text) : $0 } }
        pendingAttachments = fill(pendingAttachments)
        for i in turns.indices { turns[i].attachments = fill(turns[i].attachments) }
        if case .confirming(var draft) = state {
            draft.attachments = fill(draft.attachments)
            state = .confirming(draft)
        }
    }

    public mutating func newChat() {
        turns.removeAll()
        pendingAttachments.removeAll()
        isPolishingInPane = false
        state = .hidden
    }

    public mutating func close() {
        turns.removeAll()
        pendingAttachments.removeAll()
        isPolishingInPane = false
        state = .hidden
    }

    /// Clears history and returns the last prompt so the user can carry it into a fresh chat.
    public mutating func startNewChatCarryingLastPrompt() -> String? {
        let last = turns.last?.sentPrompt ?? {
            if case .error(let err) = state { return err.savedPrompt }
            return nil
        }()
        turns.removeAll()
        pendingAttachments.removeAll()
        isPolishingInPane = false
        state = .hidden
        return last
    }
}
