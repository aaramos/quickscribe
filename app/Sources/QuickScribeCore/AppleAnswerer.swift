import CoreGraphics
import Foundation
import FoundationModels
import ImageIO

/// Answers Ask requests on Apple's on-device model. A protocol so tests can stand in for it.
public protocol AppleAnswering: Sendable {
    /// nil when ready; otherwise a sentence a person can act on.
    func problem() -> String?
    var seesImages: Bool { get }
    /// One round: an answer, or the tool the model wants run before it can answer.
    /// `rewriting` is for polishing the person's own words, not answering them.
    func turn(
        messages: [AskChatMessage],
        tools: [MCPToolDefinition],
        allowsToolCalls: Bool,
        rewriting: Bool,
        firstSignalTimeout: TimeInterval,
        onEvent: @escaping @Sendable (AskStreamEvent) -> Void
    ) async throws -> AskStreamResult
}

public struct AppleAnswerer: AppleAnswering {
    /// Kept free for the reply, inside the same limit as the question.
    static let replyTokens = 1_400

    public init() {}

    public func problem() -> String? {
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.deviceNotEligible):
            return "This Mac can't run Apple Intelligence. Add an AI server in Ask Settings instead."
        case .unavailable(.appleIntelligenceNotEnabled):
            return "Turn on Apple Intelligence in System Settings to ask Apple's model."
        case .unavailable(.modelNotReady): return "Apple's AI model is still downloading. Try again in a while."
        case .unavailable: return "Apple's AI model isn't available right now."
        }
    }

    public var seesImages: Bool { SystemLanguageModel.default.capabilities.contains(.vision) }

    public func turn(
        messages: [AskChatMessage],
        tools: [MCPToolDefinition],
        allowsToolCalls: Bool,
        rewriting: Bool,
        firstSignalTimeout: TimeInterval,
        onEvent: @escaping @Sendable (AskStreamEvent) -> Void
    ) async throws -> AskStreamResult {
        if let problem = problem() { throw AskLLMError.onDevice(problem) }
        let signal = Flag()
        return try await withThrowingTaskGroup(of: AskStreamResult?.self) { group in
            group.addTask {
                try await run(messages: messages, tools: tools, allowsToolCalls: allowsToolCalls,
                              rewriting: rewriting, signal: signal, onEvent: onEvent)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(max(0.05, firstSignalTimeout)))
                if signal.isSet { return nil }
                throw AskLLMError.onDevice("Apple's model took too long to start. Try again.")
            }
            defer { group.cancelAll() }
            while let result = try await group.next() {
                if let result { return result }
            }
            throw AskLLMError.emptyReply
        }
    }

    private func run(
        messages: [AskChatMessage],
        tools: [MCPToolDefinition],
        allowsToolCalls: Bool,
        rewriting: Bool,
        signal: Flag,
        onEvent: @escaping @Sendable (AskStreamEvent) -> Void
    ) async throws -> AskStreamResult {
        let model = rewriting
            ? SystemLanguageModel(guardrails: .permissiveContentTransformations)
            : SystemLanguageModel.default
        let request = RequestedTool()
        let appleTools: [any Tool] = model.capabilities.contains(.toolCalling)
            ? tools.compactMap { AppleTool($0, request: request) } : []

        let start = Date()
        var firstSignal: Date?
        var visible = ""
        var usage: LanguageModelSession.Usage?
        do {
            let toolTokens = appleTools.isEmpty ? 0 : try await model.tokenCount(for: appleTools)
            let fitted = try await AppleFit.fit(
                messages, limit: model.contextSize - Self.replyTokens - toolTokens
            ) { try await model.tokenCount(for: Self.entries($0, tools: [])) }

            var entries = Self.entries(fitted.messages, tools: appleTools)
            // The session wants the last prompt handed over by itself.
            let prompt: Transcript.Prompt
            if case .prompt(let last)? = entries.last {
                prompt = last
                entries.removeLast()
            } else {
                prompt = Transcript.Prompt(segments: [.text(.init(content: Self.afterTools(allowsToolCalls)))])
            }

            let session = LanguageModelSession(model: model, tools: appleTools, transcript: Transcript(entries: entries))
            let options = GenerationOptions(
                samplingMode: rewriting ? .greedy : nil,
                maximumResponseTokens: Self.replyTokens,
                toolCallingMode: appleTools.isEmpty ? nil : (allowsToolCalls ? .allowed : .disallowed))
            for try await snapshot in session.streamResponse(options: options, prompt: { Self.prompt(from: prompt) }) {
                try Task.checkCancellation()
                usage = snapshot.usage
                // Snapshots carry the whole text so far.
                guard snapshot.content.count > visible.count, snapshot.content.hasPrefix(visible) else { continue }
                if firstSignal == nil { firstSignal = Date() }
                signal.set()
                onEvent(.contentDelta(String(snapshot.content.dropFirst(visible.count))))
                visible = snapshot.content
            }
            // A stopped stream just ends, so a stop has to be told from an answer.
            try Task.checkCancellation()
            return try finish(fitted: fitted, calls: [])
        } catch let error as LanguageModelSession.ToolCallError where error.underlyingError is StopForTool {
            signal.set()
            return try finish(fitted: nil, calls: request.calls)
        } catch {
            throw Self.classify(error)
        }

        func finish(fitted: AppleFit?, calls: [AskToolCall]) throws -> AskStreamResult {
            let text = visible.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty, calls.isEmpty { throw AskLLMError.emptyReply }
            let end = Date()
            let output = usage?.output.totalTokenCount
            onEvent(.finished(calls.isEmpty ? "stop" : "tool_calls"))
            return AskStreamResult(
                content: text,
                toolCalls: calls,
                finishReason: calls.isEmpty ? "stop" : "tool_calls",
                telemetry: AskResponseTelemetry(
                    promptTokens: usage?.input.totalTokenCount,
                    completionTokens: output,
                    totalTokens: usage?.totalTokenCount,
                    estimatedOutputTokens: output ?? (visible.count + 3) / 4,
                    timeToFirstTokenSeconds: firstSignal.map { $0.timeIntervalSince(start) },
                    generationDurationSeconds: end.timeIntervalSince(firstSignal ?? start),
                    totalDurationSeconds: end.timeIntervalSince(start)),
                note: fitted?.note)
        }
    }

    private static func afterTools(_ mayCallMore: Bool) -> String {
        mayCallMore
            ? "Use the tool results above to answer my last message. Call another tool only if they are not enough."
            : "Answer my last message now, using the tool results above."
    }

    // MARK: Transcript

    private static func entries(_ messages: [AskChatMessage], tools: [any Tool]) -> [Transcript.Entry] {
        let instructions = messages.filter { $0.role == .system }.map(\.text).joined(separator: "\n\n")
        var entries: [Transcript.Entry] = [.instructions(.init(
            segments: instructions.isEmpty ? [] : [.text(.init(content: instructions))],
            toolDefinitions: tools.map { definition(of: $0) }))]
        for message in messages {
            let text = Transcript.Segment.text(.init(content: message.text))
            switch message.role {
            case .system:
                continue
            case .user:
                entries.append(.prompt(.init(segments: segments(of: message))))
            case .assistant:
                if message.toolCalls.isEmpty {
                    entries.append(.response(.init(segments: [text])))
                } else {
                    entries.append(.toolCalls(.init(message.toolCalls.map { call in
                        .init(id: call.id, toolName: call.name,
                              arguments: (try? GeneratedContent(json: call.argumentsJSON)) ?? GeneratedContent(properties: [:]))
                    })))
                }
            case .tool:
                entries.append(.toolOutput(.init(id: message.toolCallID ?? UUID().uuidString,
                                                 toolName: message.toolName ?? "tool", segments: [text])))
            }
        }
        return entries
    }

    private static func definition(of tool: some Tool) -> Transcript.ToolDefinition { .init(tool: tool) }

    private static func segments(of message: AskChatMessage) -> [Transcript.Segment] {
        let words = AskAttachment.textContent(prompt: message.text, attachments: message.attachments)
        var out: [Transcript.Segment] = words.isEmpty ? [] : [.text(.init(content: words))]
        for item in message.attachments {
            if case .image(_, let data) = item.payload, let image = cgImage(data) {
                out.append(.attachment(.init(content: .image(.init(image)), label: item.filename)))
            }
        }
        return out
    }

    @PromptBuilder private static func prompt(from entry: Transcript.Prompt) -> Prompt {
        for segment in entry.segments {
            switch segment {
            case .text(let text): text.content
            case .attachment(let attachment):
                if case .image(let image) = attachment.content { Attachment(image.cgImage) }
            default: ""
            }
        }
    }

    private static func cgImage(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    private static func classify(_ error: Error) -> Error {
        if error is AskLLMError { return error }
        if error is CancellationError || Task.isCancelled { return AskLLMError.cancelled }
        guard let e = error as? LanguageModelError else {
            return AskLLMError.onDevice("Something went wrong inside Apple's model. Try again.")
        }
        switch e {
        case .guardrailViolation, .refusal:
            return AskLLMError.onDevice("Apple's model declined this one. Try rewording it, or pick another model.")
        case .contextSizeExceeded: return AskLLMError.tooLongForApple
        case .unsupportedLanguageOrLocale:
            return AskLLMError.onDevice("Apple's model doesn't support this language yet. Pick another model.")
        case .rateLimited: return AskLLMError.onDevice("Apple's model is busy. Try again in a moment.")
        default: return AskLLMError.onDevice("Something went wrong inside Apple's model. Try again.")
        }
    }
}

// MARK: - Fitting

/// Makes a conversation fit Apple's small limit. Tool results are shortened first, then
/// the oldest messages go. The newest message is never cut: if that alone is too long,
/// the person is told.
struct AppleFit: Equatable {
    var messages: [AskChatMessage]
    var shortenedResults = false
    var droppedMessages = false

    static let cutMark = "\n[Shortened to fit]"

    var note: String? {
        switch (shortenedResults, droppedMessages) {
        case (true, true): return "Search results were shortened and earlier messages left out to fit Apple's model."
        case (true, false): return "Search results were shortened to fit Apple's model."
        case (false, true): return "Earlier messages were left out to fit Apple's model."
        case (false, false): return nil
        }
    }

    static func fit(
        _ messages: [AskChatMessage], limit: Int, count: ([AskChatMessage]) async throws -> Int
    ) async throws -> AppleFit {
        var fit = AppleFit(messages: messages)
        var size = try await count(messages)
        guard size > limit else { return fit }

        // Results may take up to 60% before anything else has to go, then more is cut
        // from them only once the old messages are gone.
        for share in [0.6, 0.3] {
            let results = fit.messages.indices.filter { fit.messages[$0].role == .tool }
            if !results.isEmpty {
                // By difference: Apple's model refuses to count a result without its call.
                let rest = fit.messages.filter { $0.role != .tool && $0.toolCalls.isEmpty }
                let used = size - (try await count(rest))
                let allowed = Int(Double(limit) * share)
                if used > allowed, size > limit {
                    let characters = results.map { fit.messages[$0].text.count }
                    let cap = Self.cap(characters, total: characters.reduce(0, +) * allowed / used)
                    for i in results where fit.messages[i].text.count > cap {
                        fit.messages[i] = fit.messages[i].cut(to: cap)
                        fit.shortenedResults = true
                    }
                    size = try await count(fit.messages)
                }
            }
            while size > limit, let last = fit.messages.lastIndex(where: { $0.role == .user }),
                  let first = fit.messages.indices.first(where: { $0 < last && fit.messages[$0].role != .system }) {
                // A question goes with its answer.
                let next = fit.messages.indices.first { $0 > first && fit.messages[$0].role == .user } ?? last
                fit.messages.removeSubrange(first..<next)
                fit.droppedMessages = true
                size = try await count(fit.messages)
            }
            if size <= limit { return fit }
        }
        throw AskLLMError.tooLongForApple
    }

    /// The longest any one result may be so that all of them add up to `total`.
    /// Short ones keep their full length.
    static func cap(_ lengths: [Int], total: Int) -> Int {
        var left = total
        let sorted = lengths.sorted()
        for (i, length) in sorted.enumerated() {
            let share = left / (sorted.count - i)
            if length > share { return max(0, share) }
            left -= length
        }
        return sorted.last ?? 0
    }
}

private extension AskChatMessage {
    func cut(to characters: Int) -> AskChatMessage {
        AskChatMessage(role: role, text: text.prefix(characters) + AppleFit.cutMark, attachments: attachments,
                       toolCalls: toolCalls, toolCallID: toolCallID, toolName: toolName)
    }
}

// MARK: - Tools

/// Thrown out of a tool to stop the model there. Ask runs the tool itself, so the
/// person sees it happen, and hands the result back in the next round.
private struct StopForTool: Error {}

private final class RequestedTool: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [AskToolCall] = []
    var calls: [AskToolCall] { lock.withLock { stored } }
    func add(_ call: AskToolCall) { lock.withLock { stored.append(call) } }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

private struct AppleTool: Tool {
    let name: String
    let description: String
    let parameters: GenerationSchema
    let request: RequestedTool

    init?(_ tool: MCPToolDefinition, request: RequestedTool) {
        guard let schema = AppleToolSchema.make(tool.inputSchemaJSON, name: tool.name) else { return nil }
        name = tool.name
        description = String(tool.description.prefix(AppleToolSchema.descriptionLimit))
        parameters = schema
        self.request = request
    }

    func call(arguments: GeneratedContent) async throws -> String {
        request.add(AskToolCall(id: "apple_\(UUID().uuidString.prefix(8))", name: name, argumentsJSON: arguments.jsonString))
        throw StopForTool()
    }
}

/// Turns a tool's JSON Schema into Apple's kind. Anything unusual becomes plain text.
enum AppleToolSchema {
    /// Long descriptions eat into a limit this small.
    static let descriptionLimit = 300

    static func make(_ json: Data, name: String) -> GenerationSchema? {
        let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] ?? [:]
        return try? GenerationSchema(root: object(root, name: "\(name)_arguments"), dependencies: [])
    }

    private static func object(_ schema: [String: Any], name: String) -> DynamicGenerationSchema {
        let properties = schema["properties"] as? [String: Any] ?? [:]
        let required = Set(schema["required"] as? [String] ?? [])
        return DynamicGenerationSchema(name: name, properties: properties.keys.sorted().map { key in
            let value = properties[key] as? [String: Any] ?? [:]
            return .init(name: key, description: (value["description"] as? String).map { String($0.prefix(descriptionLimit)) },
                         schema: node(value, name: "\(name)_\(key)"), isOptional: !required.contains(key))
        })
    }

    private static func node(_ schema: [String: Any], name: String) -> DynamicGenerationSchema {
        if let choices = schema["enum"] as? [String], !choices.isEmpty {
            return DynamicGenerationSchema(name: name, anyOf: choices)
        }
        // "string or null" is how some servers write an optional value.
        if let options = (schema["anyOf"] ?? schema["oneOf"]) as? [[String: Any]],
           let first = options.first(where: { $0["type"] as? String != "null" }) {
            return node(first, name: name)
        }
        let type = schema["type"] as? String ?? (schema["type"] as? [String])?.first { $0 != "null" }
        switch type {
        case "integer": return DynamicGenerationSchema(type: Int.self)
        case "number": return DynamicGenerationSchema(type: Double.self)
        case "boolean": return DynamicGenerationSchema(type: Bool.self)
        case "array": return DynamicGenerationSchema(arrayOf: node(schema["items"] as? [String: Any] ?? [:], name: "\(name)_item"))
        case "object" where schema["properties"] != nil: return object(schema, name: name)
        default: return DynamicGenerationSchema(type: String.self)
        }
    }
}
