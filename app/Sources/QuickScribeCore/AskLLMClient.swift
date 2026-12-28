import Foundation

/// Calm, plain-English errors for Ask mode. Never carries API keys or user prompts.
public enum AskLLMError: Error, Equatable, Sendable {
    case noServer
    case noModel
    case badAddress(String)
    case notReached(String)
    case unauthorized
    case notFound(String)
    case contextLengthExceeded(String)
    case serverError(Int, String?)
    case timedOut
    case invalidReply
    case emptyReply
    case streamInterrupted(String)
    case cancelled
    /// Apple's model could not answer; the sentence says why.
    case onDevice(String)
    case tooLongForApple

    public var title: String {
        switch self {
        case .noServer: return "No server configured"
        case .noModel: return "No model selected"
        case .badAddress: return "Check the server address"
        case .notReached: return "Could not reach server"
        case .unauthorized: return "API key was refused"
        case .notFound: return "Endpoint not found"
        case .contextLengthExceeded: return "Conversation is too long"
        case .serverError(let code, _): return "Server error (\(code))"
        case .timedOut: return "Server took too long"
        case .invalidReply: return "Unexpected server response"
        case .emptyReply: return "Server returned no answer"
        case .streamInterrupted: return "Response was interrupted"
        case .cancelled: return "Cancelled"
        case .onDevice: return "Apple's model could not answer"
        case .tooLongForApple: return "Too long for Apple's model"
        }
    }

    public var detail: String {
        switch self {
        case .noServer: return "Add an AI server in Ask Settings before sending a question."
        case .noModel: return "Pick a model for this server in Ask Settings or the Ask header."
        case .badAddress(let why): return why
        case .notReached(let why): return why.isEmpty ? "The server did not respond. Your prompt is safely saved." : why
        case .unauthorized: return "Check this server's API key in Ask Settings."
        case .notFound(let path): return "Could not find \(path) on this server. Check that the address includes /v1."
        case .contextLengthExceeded: return "This conversation exceeded the model's context limit. Start a new chat with your latest prompt carried over."
        case .serverError(_, let msg): return msg ?? "The server could not finish this request. Your prompt is safely saved."
        case .timedOut: return "No reply within the time limit. You can raise it in Ask Settings. Your prompt is saved."
        case .invalidReply: return "The server answered in a format QuickScribe could not read."
        case .emptyReply: return "The model finished without writing any visible text."
        case .streamInterrupted: return "The connection dropped mid-answer. You can retry cleanly."
        case .cancelled: return "Stopped."
        case .onDevice(let why): return why
        case .tooLongForApple: return "Apple's model holds only a few pages at once. Send something shorter, or pick a larger model on a server."
        }
    }

    public var pointsToAPIKey: Bool {
        self == .unauthorized
    }

    public var isContextOverflow: Bool {
        if case .contextLengthExceeded = self { return true }
        return false
    }
}

/// One tool call emitted by an OpenAI-compatible model during streaming.
public struct AskToolCall: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let argumentsJSON: String

    public init(id: String, name: String, argumentsJSON: String) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
    }
}

/// Summarized speed and token telemetry captured for an Ask response.
public struct AskResponseTelemetry: Equatable, Sendable {
    public let promptTokens: Int?
    public let completionTokens: Int?
    public let totalTokens: Int?
    public let reasoningTokens: Int?
    public let cachedPromptTokens: Int?
    public let estimatedOutputTokens: Int
    public let timeToFirstTokenSeconds: TimeInterval?
    public let generationDurationSeconds: TimeInterval
    public let totalDurationSeconds: TimeInterval
    public let serverTokensPerSecond: Double?

    public init(
        promptTokens: Int? = nil,
        completionTokens: Int? = nil,
        totalTokens: Int? = nil,
        reasoningTokens: Int? = nil,
        cachedPromptTokens: Int? = nil,
        estimatedOutputTokens: Int = 0,
        timeToFirstTokenSeconds: TimeInterval? = nil,
        generationDurationSeconds: TimeInterval = 0,
        totalDurationSeconds: TimeInterval = 0,
        serverTokensPerSecond: Double? = nil
    ) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
        self.reasoningTokens = reasoningTokens
        self.cachedPromptTokens = cachedPromptTokens
        self.estimatedOutputTokens = estimatedOutputTokens
        self.timeToFirstTokenSeconds = timeToFirstTokenSeconds
        self.generationDurationSeconds = generationDurationSeconds
        self.totalDurationSeconds = totalDurationSeconds
        self.serverTokensPerSecond = serverTokensPerSecond
    }

    public var isEstimated: Bool { completionTokens == nil }
    public var effectiveCompletionTokens: Int { completionTokens ?? estimatedOutputTokens }

    public var tokensPerSecond: Double? {
        if let serverTokensPerSecond, serverTokensPerSecond > 0 {
            return serverTokensPerSecond
        }
        let tokens = effectiveCompletionTokens
        let duration = generationDurationSeconds >= 0.05 ? generationDurationSeconds : totalDurationSeconds
        guard tokens > 0, duration >= 0.05 else { return nil }
        return Double(tokens) / duration
    }

    public var summaryParts: [String] {
        var parts: [String] = []
        if let tps = tokensPerSecond {
            let formatted = tps >= 100 ? String(format: "%.0f tok/s", tps) : String(format: "%.1f tok/s", tps)
            parts.append(formatted)
        }
        let out = effectiveCompletionTokens
        if out > 0 {
            parts.append("\(isEstimated ? "~" : "")\(out) \(out == 1 ? "token" : "tokens")")
        }
        if totalDurationSeconds >= 0.01 {
            parts.append(Self.formatDuration(totalDurationSeconds))
        }
        if let ttft = timeToFirstTokenSeconds, ttft >= 0.01 {
            parts.append("\(Self.formatDuration(ttft)) first token")
        }
        return parts
    }

    public var summaryLine: String {
        summaryParts.joined(separator: " · ")
    }

    public var detailTooltip: String {
        var lines: [String] = []
        if let tps = tokensPerSecond {
            let formatted = tps >= 100 ? String(format: "%.0f tok/s", tps) : String(format: "%.1f tok/s", tps)
            lines.append("Speed: \(formatted)\(isEstimated && serverTokensPerSecond == nil ? " (estimated)" : "")")
        }
        let out = effectiveCompletionTokens
        if out > 0 {
            lines.append("Returned: \(out) \(out == 1 ? "token" : "tokens")\(isEstimated ? " (estimated)" : "")")
        }
        if let reasoningTokens, reasoningTokens > 0 {
            lines.append("Thinking: \(reasoningTokens) tokens")
        }
        if let promptTokens {
            lines.append("Prompt: \(promptTokens) tokens")
        }
        if let cachedPromptTokens, cachedPromptTokens > 0 {
            lines.append("Cached prompt: \(cachedPromptTokens) tokens")
        }
        if let totalTokens {
            lines.append("Total: \(totalTokens) tokens")
        }
        if let ttft = timeToFirstTokenSeconds, ttft >= 0.01 {
            lines.append("First token: \(Self.formatDuration(ttft))")
        }
        if totalDurationSeconds >= 0.01 {
            lines.append("Total time: \(Self.formatDuration(totalDurationSeconds))")
        }
        return lines.joined(separator: "\n")
    }

    public static func formatDuration(_ seconds: TimeInterval) -> String {
        if seconds < 1.0 {
            return "\(Int((seconds * 1000).rounded())) ms"
        }
        if seconds < 60.0 {
            return String(format: "%.1fs", seconds)
        }
        let mins = Int(seconds) / 60
        let secs = Int((seconds - Double(mins * 60)).rounded())
        return "\(mins)m \(secs)s"
    }

    public static func merged(rounds: [AskResponseTelemetry], wallClockSeconds: TimeInterval) -> AskResponseTelemetry? {
        guard !rounds.isEmpty else { return nil }
        if rounds.count == 1 {
            let r = rounds[0]
            return AskResponseTelemetry(
                promptTokens: r.promptTokens,
                completionTokens: r.completionTokens,
                totalTokens: r.totalTokens,
                reasoningTokens: r.reasoningTokens,
                cachedPromptTokens: r.cachedPromptTokens,
                estimatedOutputTokens: r.estimatedOutputTokens,
                timeToFirstTokenSeconds: r.timeToFirstTokenSeconds,
                generationDurationSeconds: r.generationDurationSeconds,
                totalDurationSeconds: max(r.totalDurationSeconds, wallClockSeconds),
                serverTokensPerSecond: r.serverTokensPerSecond
            )
        }

        func sumOptional(_ values: [Int?]) -> Int? {
            let nonNil = values.compactMap { $0 }
            return nonNil.isEmpty ? nil : nonNil.reduce(0, +)
        }

        let allHaveExactCompletion = rounds.allSatisfy { $0.completionTokens != nil }
        let mergedCompletion: Int? = allHaveExactCompletion ? rounds.compactMap(\.completionTokens).reduce(0, +) : nil
        let mergedEstimated = rounds.reduce(0) { $0 + $1.effectiveCompletionTokens }
        let mergedGenDuration = rounds.reduce(0.0) { $0 + $1.generationDurationSeconds }

        let weightedServerTPS: Double?
        if rounds.allSatisfy({ ($0.serverTokensPerSecond ?? 0) > 0 && $0.effectiveCompletionTokens > 0 }) {
            let totalOut = Double(rounds.reduce(0) { $0 + $1.effectiveCompletionTokens })
            let totalTime = rounds.reduce(0.0) { acc, r in
                acc + Double(r.effectiveCompletionTokens) / (r.serverTokensPerSecond ?? 1)
            }
            weightedServerTPS = totalTime > 0 ? totalOut / totalTime : nil
        } else {
            weightedServerTPS = nil
        }

        return AskResponseTelemetry(
            promptTokens: sumOptional(rounds.map(\.promptTokens)),
            completionTokens: mergedCompletion,
            totalTokens: sumOptional(rounds.map(\.totalTokens)),
            reasoningTokens: sumOptional(rounds.map(\.reasoningTokens)),
            cachedPromptTokens: sumOptional(rounds.map(\.cachedPromptTokens)),
            estimatedOutputTokens: mergedEstimated,
            timeToFirstTokenSeconds: rounds.first?.timeToFirstTokenSeconds,
            generationDurationSeconds: mergedGenDuration,
            totalDurationSeconds: max(wallClockSeconds, mergedGenDuration),
            serverTokensPerSecond: weightedServerTPS
        )
    }
}

/// Completed result of one streaming chat turn (text and/or tool calls).
public struct AskStreamResult: Equatable, Sendable {
    public let content: String
    public let toolCalls: [AskToolCall]
    public let finishReason: String?
    public let telemetry: AskResponseTelemetry?
    /// Something the person should know about how this was answered.
    public let note: String?

    public init(
        content: String,
        toolCalls: [AskToolCall] = [],
        finishReason: String? = nil,
        telemetry: AskResponseTelemetry? = nil,
        note: String? = nil
    ) {
        self.note = note
        self.content = content
        self.toolCalls = toolCalls
        self.finishReason = finishReason
        self.telemetry = telemetry
    }
}

/// One message in an Ask conversation sent to an OpenAI-compatible server.
public struct AskChatMessage: Equatable, Sendable {
    public enum Role: String, Equatable, Sendable {
        case system
        case user
        case assistant
        case tool
    }

    public let role: Role
    public let text: String
    public let attachments: [AskAttachment]
    public let toolCalls: [AskToolCall]
    public let toolCallID: String?
    public let toolName: String?

    public init(
        role: Role,
        text: String,
        attachments: [AskAttachment] = [],
        toolCalls: [AskToolCall] = [],
        toolCallID: String? = nil,
        toolName: String? = nil
    ) {
        self.role = role
        self.text = text
        self.attachments = attachments
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.toolName = toolName
    }
}

/// Stream events emitted during Ask generation.
public enum AskStreamEvent: Equatable, Sendable {
    case thinkingDelta(String)
    case contentDelta(String)
    case finished(String?)
}

/// Result returned when testing an Ask server profile.
public struct AskServerTestResult: Equatable, Sendable {
    public let ok: Bool
    public let summary: String
    public let latencyMs: Int?
    public let modelCount: Int
    public let visionCount: Int
    public let models: [ModelEntry]

    public init(ok: Bool, summary: String, latencyMs: Int?, modelCount: Int = 0, visionCount: Int = 0, models: [ModelEntry] = []) {
        self.ok = ok
        self.summary = summary
        self.latencyMs = latencyMs
        self.modelCount = modelCount
        self.visionCount = visionCount
        self.models = models
    }
}

/// Separates reasoning tokens from visible answer tokens, supporting both:
/// - `delta.reasoning_content` / `delta.reasoning`
/// - inline `<think>...</think>` tags split across arbitrary SSE chunks.
public struct ReasoningStreamParser: Sendable {
    private static let openTag = "<think>"
    private static let closeTag = "</think>"

    private var inThink = false
    private var pending = ""

    public init() {}

    public mutating func consume(contentDelta: String) -> [(isThinking: Bool, text: String)] {
        guard !contentDelta.isEmpty else { return [] }
        pending += contentDelta
        var out: [(Bool, String)] = []

        while !pending.isEmpty {
            let tag = inThink ? Self.closeTag : Self.openTag
            if let range = pending.range(of: tag) {
                let before = String(pending[..<range.lowerBound])
                if !before.isEmpty { out.append((inThink, before)) }
                pending = String(pending[range.upperBound...])
                inThink.toggle()
            } else {
                // Hold back only a suffix that could be the start of the tag across chunk boundaries.
                let keep = Self.partialTagPrefixLength(of: pending, tag: tag)
                let emitCount = pending.count - keep
                if emitCount > 0 {
                    let idx = pending.index(pending.startIndex, offsetBy: emitCount)
                    out.append((inThink, String(pending[..<idx])))
                    pending = String(pending[idx...])
                }
                break
            }
        }
        return out
    }

    public mutating func flush() -> [(isThinking: Bool, text: String)] {
        guard !pending.isEmpty else { return [] }
        let rem = pending
        pending = ""
        return [(inThink, rem)]
    }

    private static func partialTagPrefixLength(of text: String, tag: String) -> Int {
        let maxCheck = min(text.count, tag.count - 1)
        guard maxCheck > 0 else { return 0 }
        for len in stride(from: maxCheck, through: 1, by: -1) {
            let suffix = text.suffix(len)
            if tag.hasPrefix(suffix) { return len }
        }
        return 0
    }

    /// Removes `<think>...</think>` sections from non-streaming / polish text.
    public static func stripThinkBlocks(from text: String) -> String {
        var parser = ReasoningStreamParser()
        var parts = parser.consume(contentDelta: text)
        parts.append(contentsOf: parser.flush())
        return parts.filter { !$0.isThinking }.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Intercepts inline `<tool_call>...</tool_call>` XML blocks emitted inside `delta.content`
/// (both Qwen4 `<function=name><parameter=key>value</parameter></function>` XML and JSON-in-XML)
/// so raw tool-call markup NEVER leaks into the visible Answer.
public struct InlineToolCallStreamParser: Sendable {
    private static let openTag = "<tool_call>"
    private static let closeTag = "</tool_call>"

    private var inToolCall = false
    private var pending = ""
    private var parsedCalls: [AskToolCall] = []

    public init() {}

    public mutating func consume(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        pending += text
        var visibleOut = ""

        while !pending.isEmpty {
            let tag = inToolCall ? Self.closeTag : Self.openTag
            if let range = pending.range(of: tag) {
                let before = String(pending[..<range.lowerBound])
                if inToolCall {
                    if let call = Self.parseToolCallBlock(before, index: parsedCalls.count) {
                        parsedCalls.append(call)
                    }
                } else if !before.isEmpty {
                    visibleOut += before
                }
                pending = String(pending[range.upperBound...])
                inToolCall.toggle()
            } else {
                let keep = Self.partialTagPrefixLength(of: pending, tag: tag)
                let emitCount = pending.count - keep
                if !inToolCall && emitCount > 0 {
                    let idx = pending.index(pending.startIndex, offsetBy: emitCount)
                    visibleOut += String(pending[..<idx])
                    pending = String(pending[idx...])
                }
                break
            }
        }
        return visibleOut
    }

    public mutating func flush() -> (visible: String, toolCalls: [AskToolCall]) {
        let tailVisible: String
        if inToolCall {
            // Unclosed `<tool_call>` truncated mid-stream: try parsing it, never leak raw XML.
            if let call = Self.parseToolCallBlock(pending, index: parsedCalls.count) {
                parsedCalls.append(call)
            }
            tailVisible = ""
        } else {
            tailVisible = pending
        }
        pending = ""
        inToolCall = false
        let outCalls = parsedCalls
        parsedCalls = []
        return (tailVisible, outCalls)
    }

    public static func stripToolCallBlocks(from text: String) -> String {
        var parser = InlineToolCallStreamParser()
        var clean = parser.consume(text)
        clean += parser.flush().visible
        return clean.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func parseToolCallBlock(_ inner: String, index: Int) -> AskToolCall? {
        let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Format 1: JSON inside <tool_call>...</tool_call>
        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let name = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            let argsJSON: String
            if let argsStr = obj["arguments"] as? String {
                argsJSON = argsStr
            } else if let argsObj = obj["arguments"],
                      let argsData = try? JSONSerialization.data(withJSONObject: argsObj) {
                argsJSON = String(decoding: argsData, as: UTF8.self)
            } else if let paramsObj = obj["parameters"],
                      let paramsData = try? JSONSerialization.data(withJSONObject: paramsObj) {
                argsJSON = String(decoding: paramsData, as: UTF8.self)
            } else {
                argsJSON = "{}"
            }
            let callID = (obj["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "inline_\(index)_\(UUID().uuidString.prefix(8))"
            return AskToolCall(id: callID, name: name, argumentsJSON: argsJSON)
        }

        // Format 2: Qwen4 / Qwen3.5 XML `<function=NAME><parameter=KEY>VALUE</parameter></function>`
        guard let fnRegex = try? NSRegularExpression(pattern: #"<function=([^>\s]+)\s*>([\s\S]*?)(?:</function>|$)"#),
              let fnMatch = fnRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let nameRange = Range(fnMatch.range(at: 1), in: trimmed),
              let bodyRange = Range(fnMatch.range(at: 2), in: trimmed) else {
            return nil
        }

        let name = String(trimmed[nameRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let body = String(trimmed[bodyRange])

        var params: [String: Any] = [:]
        if let paramRegex = try? NSRegularExpression(pattern: #"<parameter=([^>\s]+)\s*>([\s\S]*?)</parameter>"#) {
            let matches = paramRegex.matches(in: body, range: NSRange(body.startIndex..., in: body))
            for m in matches {
                guard let keyRange = Range(m.range(at: 1), in: body),
                      let valRange = Range(m.range(at: 2), in: body) else { continue }
                let key = String(body[keyRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                let rawVal = String(body[valRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else { continue }
                params[key] = coerceParameterValue(rawVal)
            }
        }

        let argsJSON: String
        if let data = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]) {
            argsJSON = String(decoding: data, as: UTF8.self)
        } else {
            argsJSON = "{}"
        }
        return AskToolCall(id: "inline_\(index)_\(UUID().uuidString.prefix(8))", name: name, argumentsJSON: argsJSON)
    }

    private static func coerceParameterValue(_ raw: String) -> Any {
        if raw.lowercased() == "true" { return true }
        if raw.lowercased() == "false" { return false }
        if let intVal = Int(raw), String(intVal) == raw { return intVal }
        if raw.contains("."), let doubleVal = Double(raw) { return doubleVal }
        return raw
    }

    private static func partialTagPrefixLength(of text: String, tag: String) -> Int {
        let maxCheck = min(text.count, tag.count - 1)
        guard maxCheck > 0 else { return 0 }
        for len in stride(from: maxCheck, through: 1, by: -1) {
            let suffix = text.suffix(len)
            if tag.hasPrefix(suffix) { return len }
        }
        return 0
    }
}

/// Streaming OpenAI-compatible client for Ask mode (zero UI dependencies).
public struct AskLLMClient: Sendable {
    private let session: URLSession
    public let apple: any AppleAnswering
    public static let maxPolishContextChars = 1_500

    public init(session: URLSession? = nil, apple: any AppleAnswering = AppleAnswerer()) {
        self.apple = apple
        self.session = session ?? OpenAICompatClient.sharedSession
    }

    // MARK: - Payload helpers

    static func buildPolishUserMessage(
        rawTranscript: String,
        attachmentNames: String?,
        previousTurn: (prompt: String, response: String)?
    ) -> String {
        var sections: [String] = []
        if let previousTurn, !previousTurn.prompt.isEmpty {
            let trimmedResponse = String(previousTurn.response.prefix(maxPolishContextChars))
            sections.append("Previous turn:\nUser: \(previousTurn.prompt)\nAssistant: \(trimmedResponse)")
        }
        if let attachmentNames, !attachmentNames.isEmpty {
            sections.append("Attached files (contents not shown): \(attachmentNames)")
        }
        sections.append("<spoken_request>\n\(rawTranscript)\n</spoken_request>\n\nRewrite this spoken request as a prompt. Do not answer it or carry it out.")
        return sections.joined(separator: "\n\n")
    }

    static func chatPayload(
        model: String,
        messages: [AskChatMessage],
        thinking: ThinkingLevel,
        includeThinkingFields: Bool,
        includeStreamOptions: Bool = true,
        tools: [MCPToolDefinition] = [],
        toolChoice: String = "auto",
        maxTokens: Int? = nil,
        temperature: Double? = nil
    ) throws -> Data {
        let encodedMessages: [[String: Any]] = messages.map { msg in
            switch msg.role {
            case .user:
                if !msg.attachments.isEmpty {
                    return [
                        "role": msg.role.rawValue,
                        "content": AskAttachment.buildUserContent(prompt: msg.text, attachments: msg.attachments),
                    ]
                }
                return ["role": msg.role.rawValue, "content": msg.text]
            case .assistant:
                if !msg.toolCalls.isEmpty {
                    let calls: [[String: Any]] = msg.toolCalls.map { call in
                        [
                            "id": call.id,
                            "type": "function",
                            "function": [
                                "name": call.name,
                                "arguments": call.argumentsJSON,
                            ],
                        ]
                    }
                    return [
                        "role": "assistant",
                        "content": msg.text.isEmpty ? NSNull() : msg.text,
                        "tool_calls": calls,
                    ]
                }
                return ["role": "assistant", "content": msg.text]
            case .tool:
                var dict: [String: Any] = [
                    "role": "tool",
                    "content": msg.text,
                ]
                if let id = msg.toolCallID { dict["tool_call_id"] = id }
                if let name = msg.toolName { dict["name"] = name }
                return dict
            case .system:
                return ["role": "system", "content": msg.text]
            }
        }
        var payload: [String: Any] = [
            "model": model,
            "messages": encodedMessages,
            "stream": true,
        ]
        if includeStreamOptions {
            payload["stream_options"] = ["include_usage": true]
        }
        if !tools.isEmpty {
            payload["tools"] = tools.map { $0.openAIToolDictionary() }
            payload["tool_choice"] = toolChoice
        }
        if let maxTokens { payload["max_tokens"] = maxTokens }
        if let temperature { payload["temperature"] = temperature }
        if includeThinkingFields {
            payload["chat_template_kwargs"] = ["enable_thinking": thinking.enableThinking]
            if let effort = thinking.reasoningEffort {
                payload["reasoning_effort"] = effort
            }
        }
        return try JSONSerialization.data(withJSONObject: payload)
    }

    // MARK: - Streaming answer

    /// Streams chat completions with a patient thinking timeout:
    /// `firstSignalTimeout` applies ONLY until the first SSE delta arrives (thinking, content, or tool call).
    public func streamChat(
        profile: AskServerProfile,
        apiKey: String?,
        model: String,
        messages: [AskChatMessage],
        thinking: ThinkingLevel,
        firstSignalTimeout: TimeInterval = AskSettings.defaultFirstTokenTimeout,
        onEvent: @escaping @Sendable (AskStreamEvent) -> Void
    ) async throws -> String {
        try await streamChatTurn(
            profile: profile,
            apiKey: apiKey,
            model: model,
            messages: messages,
            thinking: thinking,
            tools: [],
            firstSignalTimeout: firstSignalTimeout,
            onEvent: onEvent
        ).content
    }

    public func streamChatTurn(
        profile: AskServerProfile,
        apiKey: String?,
        model: String,
        messages: [AskChatMessage],
        thinking: ThinkingLevel,
        tools: [MCPToolDefinition] = [],
        toolChoice: String = "auto",
        temperature: Double? = nil,
        firstSignalTimeout: TimeInterval = AskSettings.defaultFirstTokenTimeout,
        onEvent: @escaping @Sendable (AskStreamEvent) -> Void
    ) async throws -> AskStreamResult {
        if profile.isApple {
            return try await apple.turn(messages: messages, tools: tools, allowsToolCalls: toolChoice != "none",
                                        rewriting: false, firstSignalTimeout: firstSignalTimeout, onEvent: onEvent)
        }
        guard profile.isConfigured else { throw AskLLMError.noServer }
        if let problem = profile.addressProblem { throw AskLLMError.badAddress(problem) }
        guard let base = profile.apiBase else {
            throw AskLLMError.badAddress("That server address does not look valid. Example: http://127.0.0.1:1234/v1")
        }
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty else { throw AskLLMError.noModel }

        let url = base.appendingPathComponent("chat/completions")
        let body = try Self.chatPayload(
            model: cleanModel,
            messages: messages,
            thinking: thinking,
            includeThinkingFields: true,
            includeStreamOptions: true,
            tools: tools,
            toolChoice: toolChoice,
            temperature: temperature
        )
        do {
            return try await performStream(
                url: url, body: body, apiKey: apiKey,
                firstSignalTimeout: firstSignalTimeout, onEvent: onEvent
            )
        } catch let retry as RetryableHTTP400 {
            if Self.isContextOverflow(body: retry.body) {
                throw AskLLMError.contextLengthExceeded(retry.body)
            }
            // Retry once without thinking control fields or stream_options for strict OpenAI servers.
            let plainBody = try Self.chatPayload(
                model: cleanModel,
                messages: messages,
                thinking: thinking,
                includeThinkingFields: false,
                includeStreamOptions: false,
                tools: tools,
                toolChoice: toolChoice,
                temperature: temperature
            )
            do {
                return try await performStream(
                    url: url, body: plainBody, apiKey: apiKey,
                    firstSignalTimeout: firstSignalTimeout, onEvent: onEvent
                )
            } catch let again as RetryableHTTP400 {
                if Self.isContextOverflow(body: again.body) {
                    throw AskLLMError.contextLengthExceeded(again.body)
                }
                throw AskLLMError.serverError(400, Self.extractErrorMessage(from: again.body))
            }
        }
    }

    // MARK: - Prompt polishing

    public func polishPrompt(
        profile: AskServerProfile,
        apiKey: String?,
        model: String,
        rawTranscript: String,
        systemPrompt: String,
        attachmentNames: String? = nil,
        previousTurn: (prompt: String, response: String)? = nil,
        timeout: TimeInterval = 10
    ) async throws -> String {
        let userText = Self.buildPolishUserMessage(
            rawTranscript: rawTranscript,
            attachmentNames: attachmentNames,
            previousTurn: previousTurn
        )
        let messages: [AskChatMessage] = [
            AskChatMessage(role: .system, text: systemPrompt),
            AskChatMessage(role: .user, text: userText),
        ]
        if profile.isApple {
            return try await apple.turn(messages: messages, tools: [], allowsToolCalls: false, rewriting: true,
                                        firstSignalTimeout: timeout, onEvent: { _ in }).content
        }
        let raw = try await streamChat(
            profile: profile,
            apiKey: apiKey,
            model: model,
            messages: messages,
            thinking: .off,
            firstSignalTimeout: timeout,
            onEvent: { _ in }
        )
        let cleaned = ReasoningStreamParser.stripThinkBlocks(from: raw)
        guard !cleaned.isEmpty else { throw AskLLMError.emptyReply }
        return cleaned
    }

    // MARK: - One short answer

    /// One reply to one message, with no thinking and no tools: for small jobs such as
    /// drafting a persona.
    public func shortAnswer(
        profile: AskServerProfile,
        apiKey: String?,
        model: String,
        systemPrompt: String,
        userText: String,
        timeout: TimeInterval = 30
    ) async throws -> String {
        let messages: [AskChatMessage] = [
            AskChatMessage(role: .system, text: systemPrompt),
            AskChatMessage(role: .user, text: userText),
        ]
        if profile.isApple {
            return try await apple.turn(messages: messages, tools: [], allowsToolCalls: false, rewriting: true,
                                        firstSignalTimeout: timeout, onEvent: { _ in }).content
        }
        let raw = try await streamChat(
            profile: profile, apiKey: apiKey, model: model, messages: messages,
            thinking: .off, firstSignalTimeout: timeout, onEvent: { _ in }
        )
        let cleaned = ReasoningStreamParser.stripThinkBlocks(from: raw)
        guard !cleaned.isEmpty else { throw AskLLMError.emptyReply }
        return cleaned
    }

    // MARK: - Profile test

    public func testProfile(
        profile: AskServerProfile,
        apiKey: String?,
        timeout: TimeInterval = 10
    ) async -> AskServerTestResult {
        if profile.isApple {
            let problem = apple.problem()
            return AskServerTestResult(ok: problem == nil, summary: problem ?? "Ready on this Mac.", latencyMs: nil)
        }
        guard profile.isConfigured else {
            return AskServerTestResult(ok: false, summary: "No server address entered.", latencyMs: nil)
        }
        if let problem = profile.addressProblem {
            return AskServerTestResult(ok: false, summary: problem, latencyMs: nil)
        }
        let endpoint = EndpointSettings(address: profile.address)
        let client = OpenAICompatClient(settings: endpoint, apiKey: apiKey, timeout: timeout, session: session)
        let start = Date()
        let result = await client.fetchModels()
        let elapsedMs = Int((Date().timeIntervalSince(start) * 1000).rounded())
        switch result {
        case .success(let entries):
            let llmCount = entries.filter { ModelCatalog.kind(of: $0) == .cleanup }.count
            let vlmCount = entries.filter { $0.isVisionCapable(override: profile.visionOverrides[$0.id]) }.count
            let summary = "Connected in \(elapsedMs) ms. \(llmCount) chat \(llmCount == 1 ? "model" : "models"), \(vlmCount) vision."
            return AskServerTestResult(ok: true, summary: summary, latencyMs: elapsedMs,
                                       modelCount: llmCount, visionCount: vlmCount, models: entries)
        case .failure(let error):
            return AskServerTestResult(ok: false, summary: error.message, latencyMs: elapsedMs)
        }
    }

    // MARK: - Transport internals

    private struct RetryableHTTP400: Error { let body: String }

    private final class FirstSignalGate: @unchecked Sendable {
        private let lock = NSLock()
        private var signalled = false
        private var timedOut = false
        private var timer: DispatchSourceTimer?

        init(timeout: TimeInterval, onTimeout: @escaping @Sendable () -> Void) {
            let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
            t.schedule(deadline: .now() + max(0.05, timeout))
            t.setEventHandler { [weak self] in
                guard let self else { return }
                let shouldFire: Bool = {
                    self.lock.lock()
                    defer { self.lock.unlock() }
                    if self.signalled { return false }
                    self.timedOut = true
                    return true
                }()
                if shouldFire { onTimeout() }
            }
            self.timer = t
            t.resume()
        }

        func markSignalArrived() {
            lock.lock()
            if !signalled {
                signalled = true
                timer?.cancel()
                timer = nil
            }
            lock.unlock()
        }

        func cancel() {
            lock.lock()
            timer?.cancel()
            timer = nil
            lock.unlock()
        }

        var didTimeOut: Bool {
            lock.lock(); defer { lock.unlock() }
            return timedOut
        }
    }

    private final class CancelBox: @unchecked Sendable {
        private let lock = NSLock()
        private var action: (@Sendable () -> Void)?
        private var fired = false
        func set(_ onCancel: @escaping @Sendable () -> Void) {
            lock.lock()
            let shouldFire = fired
            action = onCancel
            lock.unlock()
            if shouldFire { onCancel() }
        }
        func cancel() {
            lock.lock()
            fired = true
            let cb = action
            action = nil
            lock.unlock()
            cb?()
        }
    }

    private func performStream(
        url: URL,
        body: Data,
        apiKey: String?,
        firstSignalTimeout: TimeInterval,
        onEvent: @escaping @Sendable (AskStreamEvent) -> Void
    ) async throws -> AskStreamResult {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        // Patient socket limit while streaming/thinking; never shorter than the first-reply wait.
        req.timeoutInterval = max(60 * 10, firstSignalTimeout + 60)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = body

        let requestStart = Date()
        let cancelBox = CancelBox()
        let gate = FirstSignalGate(timeout: firstSignalTimeout) {
            cancelBox.cancel()
        }
        defer { gate.cancel() }

        let sessionRef = self.session
        let streamTask = Task<AskStreamResult, Error> {
            let (bytes, response): (URLSession.AsyncBytes, URLResponse)
            do {
                (bytes, response) = try await sessionRef.bytes(for: req)
            } catch {
                if gate.didTimeOut { throw AskLLMError.timedOut }
                if Task.isCancelled { throw AskLLMError.cancelled }
                throw Self.mapTransportError(error)
            }

            guard let http = response as? HTTPURLResponse else {
                throw AskLLMError.invalidReply
            }
            if http.statusCode == 400 {
                gate.markSignalArrived()
                var errData = Data()
                for try await byte in bytes {
                    errData.append(byte)
                    if errData.count >= 16_384 { break }
                }
                throw RetryableHTTP400(body: String(decoding: errData, as: UTF8.self))
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                throw AskLLMError.unauthorized
            }
            if http.statusCode == 404 {
                throw AskLLMError.notFound("chat/completions")
            }
            if !(200...299).contains(http.statusCode) {
                var errData = Data()
                for try await byte in bytes {
                    errData.append(byte)
                    if errData.count >= 16_384 { break }
                }
                let raw = String(decoding: errData, as: UTF8.self)
                if Self.isContextOverflow(body: raw) {
                    throw AskLLMError.contextLengthExceeded(raw)
                }
                throw AskLLMError.serverError(http.statusCode, Self.extractErrorMessage(from: raw))
            }

            var parser = ReasoningStreamParser()
            var toolCallParser = InlineToolCallStreamParser()
            var visible = ""
            var finishReason: String?
            var sawDone = false
            var sawDataLine = false
            var sawParseable = false
            var toolAccumulators: [Int: (id: String, name: String, args: String)] = [:]
            var firstSignalDate: Date?
            var visibleChars = 0
            var thinkingChars = 0
            var promptTokens: Int?
            var completionTokens: Int?
            var totalTokens: Int?
            var reasoningTokens: Int?
            var cachedPromptTokens: Int?
            var serverTokensPerSecond: Double?
            var serverPredictedN: Int?
            var serverPromptN: Int?

            func intValue(_ raw: Any?) -> Int? {
                if let n = raw as? Int { return n }
                if let d = raw as? Double { return Int(d.rounded()) }
                if let num = raw as? NSNumber { return num.intValue }
                return nil
            }
            func doubleValue(_ raw: Any?) -> Double? {
                if let d = raw as? Double { return d }
                if let n = raw as? Int { return Double(n) }
                if let num = raw as? NSNumber { return num.doubleValue }
                return nil
            }

            do {
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    guard line.hasPrefix("data:") else { continue }
                    let chunk = line.dropFirst("data:".count).drop(while: { $0 == " " })
                    if chunk.trimmingCharacters(in: .whitespaces) == "[DONE]" {
                        gate.markSignalArrived()
                        sawDone = true
                        break
                    }
                    sawDataLine = true
                    guard let json = try? JSONSerialization.jsonObject(with: Data(chunk.utf8)) as? [String: Any] else { continue }
                    if json["choices"] != nil || json["usage"] != nil || json["timings"] != nil {
                        sawParseable = true
                    }

                    // Parse usage/timings BEFORE checking choices.first (OpenAI sends usage with choices: []).
                    if let usage = json["usage"] as? [String: Any] {
                        if let p = intValue(usage["prompt_tokens"]) ?? intValue(usage["input_tokens"]) { promptTokens = p }
                        if let c = intValue(usage["completion_tokens"]) ?? intValue(usage["output_tokens"]) { completionTokens = c }
                        if let t = intValue(usage["total_tokens"]) { totalTokens = t }
                        if let cDetails = usage["completion_tokens_details"] as? [String: Any],
                           let r = intValue(cDetails["reasoning_tokens"]) {
                            reasoningTokens = r
                        }
                        if let pDetails = usage["prompt_tokens_details"] as? [String: Any],
                           let cached = intValue(pDetails["cached_tokens"]) {
                            cachedPromptTokens = cached
                        }
                        if let tps = doubleValue(usage["completion_tokens_per_second"]) ?? doubleValue(usage["tokens_per_second"]), tps > 0 {
                            serverTokensPerSecond = tps
                        }
                    }
                    if let timings = json["timings"] as? [String: Any] {
                        if let tps = doubleValue(timings["predicted_per_second"]), tps > 0 {
                            serverTokensPerSecond = tps
                        }
                        if let pn = intValue(timings["predicted_n"]) { serverPredictedN = pn }
                        if let prn = intValue(timings["prompt_n"]) { serverPromptN = prn }
                    }

                    guard let choices = json["choices"] as? [[String: Any]],
                          let choice = choices.first else { continue }
                    if let reason = choice["finish_reason"] as? String {
                        finishReason = reason
                    }
                    if let delta = choice["delta"] as? [String: Any] {
                        if let reasoning = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String),
                           !reasoning.isEmpty {
                            gate.markSignalArrived()
                            if firstSignalDate == nil { firstSignalDate = Date() }
                            thinkingChars += reasoning.count
                            onEvent(.thinkingDelta(reasoning))
                        }
                        if let tcDeltas = delta["tool_calls"] as? [[String: Any]], !tcDeltas.isEmpty {
                            gate.markSignalArrived()
                            if firstSignalDate == nil { firstSignalDate = Date() }
                            for tc in tcDeltas {
                                let idx = (tc["index"] as? Int) ?? 0
                                var current = toolAccumulators[idx] ?? (id: "", name: "", args: "")
                                if let id = tc["id"] as? String, !id.isEmpty { current.id = id }
                                if let fn = tc["function"] as? [String: Any] {
                                    if let name = fn["name"] as? String, !name.isEmpty { current.name += name }
                                    if let args = fn["arguments"] as? String, !args.isEmpty { current.args += args }
                                }
                                toolAccumulators[idx] = current
                            }
                        }
                        if let content = delta["content"] as? String, !content.isEmpty {
                            gate.markSignalArrived()
                            if firstSignalDate == nil { firstSignalDate = Date() }
                            for segment in parser.consume(contentDelta: content) {
                                if segment.isThinking {
                                    thinkingChars += segment.text.count
                                    onEvent(.thinkingDelta(segment.text))
                                } else {
                                    let clean = toolCallParser.consume(segment.text)
                                    if !clean.isEmpty {
                                        visibleChars += clean.count
                                        visible += clean
                                        onEvent(.contentDelta(clean))
                                    }
                                }
                            }
                        }
                    }
                }
            } catch {
                if gate.didTimeOut { throw AskLLMError.timedOut }
                if error is CancellationError || Task.isCancelled { throw AskLLMError.cancelled }
                throw AskLLMError.streamInterrupted(error.localizedDescription)
            }

            for segment in parser.flush() {
                if segment.isThinking {
                    thinkingChars += segment.text.count
                    onEvent(.thinkingDelta(segment.text))
                } else {
                    let clean = toolCallParser.consume(segment.text)
                    if !clean.isEmpty {
                        visibleChars += clean.count
                        visible += clean
                        onEvent(.contentDelta(clean))
                    }
                }
            }

            let (tailVisible, inlineToolCalls) = toolCallParser.flush()
            if !tailVisible.isEmpty {
                visibleChars += tailVisible.count
                visible += tailVisible
                onEvent(.contentDelta(tailVisible))
            }

            guard sawDataLine, sawParseable else { throw AskLLMError.invalidReply }
            if finishReason == nil && !sawDone {
                throw AskLLMError.streamInterrupted("Connection closed before the answer finished.")
            }

            var assembledTools: [AskToolCall] = toolAccumulators.keys.sorted().compactMap { idx in
                guard let entry = toolAccumulators[idx], !entry.name.isEmpty else { return nil }
                let callID = entry.id.isEmpty ? "call_\(idx)_\(UUID().uuidString.prefix(8))" : entry.id
                return AskToolCall(id: callID, name: entry.name, argumentsJSON: entry.args)
            }
            assembledTools.append(contentsOf: inlineToolCalls)
            let trimmed = visible.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty && assembledTools.isEmpty { throw AskLLMError.emptyReply }

            let endDate = Date()
            let totalDuration = max(0, endDate.timeIntervalSince(requestStart))
            let ttft = firstSignalDate.map { max(0, $0.timeIntervalSince(requestStart)) }
            let genDuration = firstSignalDate.map { max(0, endDate.timeIntervalSince($0)) } ?? totalDuration
            let outputChars = visibleChars + thinkingChars
            let estimatedOut = outputChars > 0 ? max(1, (outputChars + 3) / 4) : 0
            let finalPrompt = promptTokens ?? serverPromptN
            let finalCompletion = completionTokens ?? serverPredictedN
            let finalTotal = totalTokens ?? {
                guard let p = finalPrompt, let c = finalCompletion else { return nil }
                return p + c
            }()
            let telemetry = AskResponseTelemetry(
                promptTokens: finalPrompt,
                completionTokens: finalCompletion,
                totalTokens: finalTotal,
                reasoningTokens: reasoningTokens,
                cachedPromptTokens: cachedPromptTokens,
                estimatedOutputTokens: estimatedOut,
                timeToFirstTokenSeconds: ttft,
                generationDurationSeconds: genDuration,
                totalDurationSeconds: totalDuration,
                serverTokensPerSecond: serverTokensPerSecond
            )

            onEvent(.finished(finishReason))
            return AskStreamResult(
                content: trimmed,
                toolCalls: assembledTools,
                finishReason: finishReason,
                telemetry: telemetry
            )
        }
        cancelBox.set { streamTask.cancel() }

        return try await withTaskCancellationHandler {
            try await streamTask.value
        } onCancel: {
            gate.cancel()
            streamTask.cancel()
        }
    }

    private static func mapTransportError(_ error: Error) -> AskLLMError {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return .timedOut
            case .cancelled: return .cancelled
            default: return .notReached(urlError.localizedDescription)
            }
        }
        return .notReached("Could not connect to the server.")
    }

    static func isContextOverflow(body: String) -> Bool {
        let lower = body.lowercased()
        let hints = ["context length", "maximum context", "token limit", "too many tokens", "prompt is too long", "context_length_exceeded"]
        return hints.contains(where: lower.contains)
    }

    private static func extractErrorMessage(from body: String) -> String? {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let err = json["error"] as? [String: Any], let msg = err["message"] as? String, !msg.isEmpty {
            return msg
        }
        if let msg = json["error"] as? String, !msg.isEmpty {
            return msg
        }
        return nil
    }
}
