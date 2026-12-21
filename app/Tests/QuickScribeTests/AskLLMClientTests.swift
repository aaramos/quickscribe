import XCTest
@testable import QuickScribeCore

final class AskLLMClientTests: XCTestCase {
    private var service: FakeService!
    private var profile: AskServerProfile!
    private var client: AskLLMClient!

    override func setUpWithError() throws {
        service = try FakeService()
        try service.start()
        profile = AskServerProfile(name: "Local Test", address: service.baseURL, defaultModel: "test-model")
        client = AskLLMClient()
    }

    override func tearDown() {
        service.stop()
        service = nil
    }

    private func sse(_ chunks: [String], finish: String = "stop") -> String {
        var lines = chunks
        lines.append(#"{"choices":[{"delta":{},"finish_reason":"\#(finish)"}]}"#)
        return lines.map { "data: \($0)\n\n" }.joined() + "data: [DONE]\n\n"
    }

    func testReasoningStreamParserHandlesSplitThinkTags() {
        var parser = ReasoningStreamParser()
        var thinking = ""
        var visible = ""
        for chunk in ["<thi", "nk>let me ", "think</th", "ink>Hello ", "world!"] {
            for part in parser.consume(contentDelta: chunk) {
                if part.isThinking { thinking += part.text } else { visible += part.text }
            }
        }
        for part in parser.flush() {
            if part.isThinking { thinking += part.text } else { visible += part.text }
        }
        XCTAssertEqual(thinking, "let me think")
        XCTAssertEqual(visible, "Hello world!")
    }

    func testStreamChatEmitsThinkingAndVisibleSeparately() async throws {
        let body = sse([
            #"{"choices":[{"delta":{"reasoning_content":"Step 1"}}]}"#,
            #"{"choices":[{"delta":{"content":"<think>Step 2</think>Canberra"}}]}"#,
        ])
        service.queue(service.text(body, contentType: "text/event-stream"), forPath: "/v1/chat/completions")

        final class Collector: @unchecked Sendable {
            let lock = NSLock()
            var thinking = ""
            var content = ""
            func addThinking(_ s: String) { lock.lock(); thinking += s; lock.unlock() }
            func addContent(_ s: String) { lock.lock(); content += s; lock.unlock() }
        }
        let collector = Collector()
        let out = try await client.streamChat(
            profile: profile,
            apiKey: "sk-test",
            model: "test-model",
            messages: [AskChatMessage(role: .user, text: "Capital of Australia?")],
            thinking: .high,
            firstSignalTimeout: 2
        ) { event in
            switch event {
            case .thinkingDelta(let s): collector.addThinking(s)
            case .contentDelta(let s): collector.addContent(s)
            case .finished: break
            }
        }

        XCTAssertEqual(out, "Canberra")
        XCTAssertEqual(collector.thinking, "Step 1Step 2")
        XCTAssertEqual(collector.content, "Canberra")

        let req = try XCTUnwrap(service.lastRequest)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        XCTAssertEqual(json["reasoning_effort"] as? String, "high")
        XCTAssertEqual((json["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool, true)
    }

    func testHTTP400RetriesOnceWithoutThinkingFields() async throws {
        service.queue(service.text(#"{"error":"unknown field reasoning_effort"}"#, status: 400), forPath: "/v1/chat/completions")
        service.queue(service.text(sse([#"{"choices":[{"delta":{"content":"ok"}}]}"#]), contentType: "text/event-stream"), forPath: "/v1/chat/completions")

        let out = try await client.streamChat(
            profile: profile, apiKey: nil, model: "test-model",
            messages: [AskChatMessage(role: .user, text: "hi")],
            thinking: .low, firstSignalTimeout: 2, onEvent: { _ in }
        )
        XCTAssertEqual(out, "ok")
        XCTAssertEqual(service.received.count, 2)
        let second = try XCTUnwrap(JSONSerialization.jsonObject(with: service.received[1].body) as? [String: Any])
        XCTAssertNil(second["reasoning_effort"])
        XCTAssertNil(second["chat_template_kwargs"])
    }

    func testContextOverflowIsClassifiedPlainly() async {
        service.queue(service.text(#"{"error":{"message":"maximum context length exceeded"}}"#, status: 400), forPath: "/v1/chat/completions")
        await XCTAssertThrowsErrorAsync(
            try await self.client.streamChat(
                profile: self.profile, apiKey: nil, model: "test-model",
                messages: [AskChatMessage(role: .user, text: "huge")],
                thinking: .low, firstSignalTimeout: 2, onEvent: { _ in }
            )
        ) { err in
            guard case .contextLengthExceeded = err as? AskLLMError else {
                return XCTFail("expected contextLengthExceeded, got \(err)")
            }
        }
        XCTAssertEqual(service.received.count, 1, "context overflow must NOT retry")
    }

    func testUnauthorizedMapsPlainly() async {
        service.queue(service.text("{}", status: 401), forPath: "/v1/chat/completions")
        await XCTAssertThrowsErrorAsync(
            try await self.client.streamChat(
                profile: self.profile, apiKey: "bad", model: "test-model",
                messages: [AskChatMessage(role: .user, text: "hi")],
                thinking: .low, firstSignalTimeout: 2, onEvent: { _ in }
            )
        ) { err in
            XCTAssertEqual(err as? AskLLMError, .unauthorized)
        }
    }

    func testInitialTimeoutFiresWhenServerStalls() async {
        service.queue(service.text(sse([#"{"choices":[{"delta":{"content":"late"}}]}"#]), delay: 2.0), forPath: "/v1/chat/completions")
        await XCTAssertThrowsErrorAsync(
            try await self.client.streamChat(
                profile: self.profile, apiKey: nil, model: "test-model",
                messages: [AskChatMessage(role: .user, text: "hi")],
                thinking: .low, firstSignalTimeout: 0.25, onEvent: { _ in }
            )
        ) { err in
            XCTAssertEqual(err as? AskLLMError, .timedOut)
        }
    }

    func testMidStreamDropReportsStreamInterrupted() async {
        service.queue(FakeService.Rule(
            contentType: "text/event-stream",
            body: Data("data: {\"choices\":[{\"delta\":{\"content\":\"half\"}}]}\n\n".utf8),
            cutShort: true
        ), forPath: "/v1/chat/completions")
        await XCTAssertThrowsErrorAsync(
            try await self.client.streamChat(
                profile: self.profile, apiKey: nil, model: "test-model",
                messages: [AskChatMessage(role: .user, text: "hi")],
                thinking: .low, firstSignalTimeout: 2, onEvent: { _ in }
            )
        ) { err in
            guard case .streamInterrupted = err as? AskLLMError else {
                return XCTFail("expected streamInterrupted, got \(err)")
            }
        }
    }

    func testPolishIncludesAttachmentFilenamesAndBoundedPreviousTurn() async throws {
        service.queue(service.text(sse([#"{"choices":[{"delta":{"content":"Cleaned prompt"}}]}"#]), contentType: "text/event-stream"), forPath: "/v1/chat/completions")
        let hugeResponse = String(repeating: "a", count: 3000)
        let out = try await client.polishPrompt(
            profile: profile, apiKey: nil, model: "test-model",
            rawTranscript: "um explain this error",
            systemPrompt: AskPrompts.quickPolish,
            attachmentNames: "error-dialog.png (image), build-log.txt (text)",
            previousTurn: (prompt: "build failed", response: hugeResponse),
            timeout: 2
        )
        XCTAssertEqual(out, "Cleaned prompt")
        let req = try XCTUnwrap(service.lastRequest)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        let msgs = try XCTUnwrap(json["messages"] as? [[String: String]])
        let userContent = try XCTUnwrap(msgs.last?["content"])
        XCTAssertTrue(userContent.contains("error-dialog.png (image)"))
        XCTAssertTrue(userContent.contains("build-log.txt (text)"))
        XCTAssertTrue(userContent.contains("Previous turn:"))
        XCTAssertLessThan(userContent.count, 1900, "previous response must be capped for polish speed")
        XCTAssertEqual((json["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool, false)
    }

    func testTestProfileReportsCountsAndVision() async {
        service.queue(service.text(#"""
        {"data":[
          {"id":"whisper","model_type":"audio_stt"},
          {"id":"qwen-vlm","model_type":"vlm"},
          {"id":"qwen-llm","model_type":"llm"}
        ]}
        """#), forPath: "/v1/models")
        let res = await client.testProfile(profile: profile, apiKey: nil, timeout: 2)
        XCTAssertTrue(res.ok)
        XCTAssertEqual(res.modelCount, 2)
        XCTAssertEqual(res.visionCount, 1)
        XCTAssertNotNil(res.latencyMs)
    }

    func testStreamCapturesOpenAIUsageChunkWithEmptyChoices() async throws {
        let body = sse([
            #"{"choices":[{"delta":{"content":"Hello there"}}]}"#,
            #"{"choices":[],"usage":{"prompt_tokens":42,"completion_tokens":18,"total_tokens":60,"completion_tokens_details":{"reasoning_tokens":5},"prompt_tokens_details":{"cached_tokens":12}}}"#,
        ])
        service.queue(service.text(body, contentType: "text/event-stream"), forPath: "/v1/chat/completions")

        let result = try await client.streamChatTurn(
            profile: profile,
            apiKey: "sk-test",
            model: "test-model",
            messages: [AskChatMessage(role: .user, text: "Hi")],
            thinking: .low,
            firstSignalTimeout: 2,
            onEvent: { _ in }
        )

        XCTAssertEqual(result.content, "Hello there")
        let telemetry = try XCTUnwrap(result.telemetry)
        XCTAssertEqual(telemetry.promptTokens, 42)
        XCTAssertEqual(telemetry.completionTokens, 18)
        XCTAssertEqual(telemetry.totalTokens, 60)
        XCTAssertEqual(telemetry.reasoningTokens, 5)
        XCTAssertEqual(telemetry.cachedPromptTokens, 12)
        XCTAssertFalse(telemetry.isEstimated)
        XCTAssertTrue(telemetry.summaryLine.contains("18 tokens"))
        XCTAssertTrue(telemetry.detailTooltip.contains("Prompt: 42 tokens"))
        XCTAssertTrue(telemetry.detailTooltip.contains("Thinking: 5 tokens"))
        XCTAssertTrue(telemetry.detailTooltip.contains("Cached prompt: 12 tokens"))

        let req = try XCTUnwrap(service.lastRequest)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        XCTAssertEqual((json["stream_options"] as? [String: Any])?["include_usage"] as? Bool, true)
    }

    func testStreamCapturesServerTimingsWhenProvided() async throws {
        let body = sse([
            #"{"choices":[{"delta":{"content":"Fast reply"}}]}"#,
            #"{"choices":[],"timings":{"predicted_per_second":84.6,"predicted_n":24,"prompt_n":15}}"#,
        ])
        service.queue(service.text(body, contentType: "text/event-stream"), forPath: "/v1/chat/completions")

        let result = try await client.streamChatTurn(
            profile: profile,
            apiKey: nil,
            model: "test-model",
            messages: [AskChatMessage(role: .user, text: "Hi")],
            thinking: .off,
            firstSignalTimeout: 2,
            onEvent: { _ in }
        )

        let telemetry = try XCTUnwrap(result.telemetry)
        XCTAssertEqual(telemetry.serverTokensPerSecond ?? 0, 84.6, accuracy: 0.01)
        XCTAssertEqual(telemetry.completionTokens, 24)
        XCTAssertEqual(telemetry.promptTokens, 15)
        XCTAssertEqual(telemetry.totalTokens, 39)
        XCTAssertFalse(telemetry.isEstimated)
        XCTAssertTrue(telemetry.summaryLine.contains("84.6 tok/s"))
        XCTAssertTrue(telemetry.summaryLine.contains("24 tokens"))
    }

    func testStreamFallsBackToEstimatedTokensWhenUsageOmitted() async throws {
        let body = sse([
            #"{"choices":[{"delta":{"content":"Sixteen chars ok"}}]}"#,
        ])
        service.queue(service.text(body, contentType: "text/event-stream"), forPath: "/v1/chat/completions")

        let result = try await client.streamChatTurn(
            profile: profile,
            apiKey: nil,
            model: "test-model",
            messages: [AskChatMessage(role: .user, text: "Hi")],
            thinking: .low,
            firstSignalTimeout: 2,
            onEvent: { _ in }
        )

        let telemetry = try XCTUnwrap(result.telemetry)
        XCTAssertNil(telemetry.completionTokens)
        XCTAssertTrue(telemetry.isEstimated)
        XCTAssertEqual(telemetry.effectiveCompletionTokens, 4)
        XCTAssertTrue(telemetry.summaryLine.contains("~4 tokens"))
        XCTAssertTrue(telemetry.detailTooltip.contains("(estimated)"))
    }

    func testHTTP400RetriesWithoutStreamOptionsAsWell() async throws {
        service.queue(service.text(#"{"error":"unknown field stream_options"}"#, status: 400), forPath: "/v1/chat/completions")
        service.queue(service.text(sse([#"{"choices":[{"delta":{"content":"ok"}}]}"#]), contentType: "text/event-stream"), forPath: "/v1/chat/completions")

        let result = try await client.streamChatTurn(
            profile: profile,
            apiKey: nil,
            model: "test-model",
            messages: [AskChatMessage(role: .user, text: "hi")],
            thinking: .low,
            firstSignalTimeout: 2,
            onEvent: { _ in }
        )
        XCTAssertEqual(result.content, "ok")
        XCTAssertEqual(service.received.count, 2)
        let second = try XCTUnwrap(JSONSerialization.jsonObject(with: service.received[1].body) as? [String: Any])
        XCTAssertNil(second["stream_options"])
        XCTAssertNil(second["reasoning_effort"])
        XCTAssertNil(second["chat_template_kwargs"])
    }

    func testTelemetrySummaryFormattingAndMultiRoundMerge() {
        let r1 = AskResponseTelemetry(
            promptTokens: 50,
            completionTokens: 20,
            totalTokens: 70,
            timeToFirstTokenSeconds: 0.42,
            generationDurationSeconds: 0.5,
            totalDurationSeconds: 0.92,
            serverTokensPerSecond: 40.0
        )
        let r2 = AskResponseTelemetry(
            promptTokens: 120,
            completionTokens: 60,
            totalTokens: 180,
            reasoningTokens: 10,
            timeToFirstTokenSeconds: 0.30,
            generationDurationSeconds: 1.0,
            totalDurationSeconds: 1.30,
            serverTokensPerSecond: 60.0
        )

        let merged = AskResponseTelemetry.merged(rounds: [r1, r2], wallClockSeconds: 4.5)!
        XCTAssertEqual(merged.promptTokens, 170)
        XCTAssertEqual(merged.completionTokens, 80)
        XCTAssertEqual(merged.totalTokens, 250)
        XCTAssertEqual(merged.reasoningTokens, 10)
        XCTAssertEqual(merged.timeToFirstTokenSeconds ?? 0, 0.42, accuracy: 0.001)
        XCTAssertEqual(merged.generationDurationSeconds, 1.5, accuracy: 0.001)
        XCTAssertEqual(merged.totalDurationSeconds, 4.5, accuracy: 0.001)
        XCTAssertEqual(merged.tokensPerSecond ?? 0, 80.0 / 1.5, accuracy: 0.05)
        XCTAssertEqual(AskResponseTelemetry.formatDuration(0.42), "420 ms")
        XCTAssertEqual(AskResponseTelemetry.formatDuration(4.5), "4.5s")
        XCTAssertEqual(AskResponseTelemetry.formatDuration(72), "1m 12s")
        XCTAssertEqual(merged.summaryLine, "53.3 tok/s · 80 tokens · 4.5s · 420 ms first token")
    }

    func testInlineQwenXMLToolCallIsParsedAndNeverLeakedToVisibleContent() async throws {
        // Split across awkward chunk boundaries, matching the exact Qwen4 XML emitted in production.
        let body = sse([
            #"{"choices":[{"delta":{"content":"<tool_"}}]}"#,
            #"{"choices":[{"delta":{"content":"call>\n<function=web_search>\n<parameter=query>\n"}}]}"#,
            #"{"choices":[{"delta":{"content":"senate ndaa vote December 20 2026\n</parameter>\n<parameter=vertical>\nnews\n</parameter>\n"}}]}"#,
            #"{"choices":[{"delta":{"content":"<parameter=days>\n3\n</parameter>\n</function>\n</tool_call>"}}]}"#,
        ])
        service.queue(service.text(body, contentType: "text/event-stream"), forPath: "/v1/chat/completions")

        final class Collector: @unchecked Sendable {
            let lock = NSLock()
            var visible = ""
            func append(_ s: String) { lock.lock(); visible += s; lock.unlock() }
        }
        let collector = Collector()
        let result = try await client.streamChatTurn(
            profile: profile,
            apiKey: nil,
            model: "qwen",
            messages: [AskChatMessage(role: .user, text: "News?")],
            thinking: .low,
            firstSignalTimeout: 2
        ) { event in
            if case .contentDelta(let s) = event { collector.append(s) }
        }

        XCTAssertEqual(result.content, "")
        XCTAssertFalse(collector.visible.contains("tool_call"))
        XCTAssertFalse(collector.visible.contains("function="))
        XCTAssertEqual(result.toolCalls.count, 1)
        XCTAssertEqual(result.toolCalls[0].name, "web_search")
        let args = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.toolCalls[0].argumentsJSON.utf8)) as? [String: Any])
        XCTAssertEqual(args["query"] as? String, "senate ndaa vote December 20 2026")
        XCTAssertEqual(args["vertical"] as? String, "news")
        XCTAssertEqual(args["days"] as? Int, 3)
    }

    func testInlineJSONToolCallBlockIsParsedCleanly() {
        var parser = InlineToolCallStreamParser()
        let visible = parser.consume("Checking now.<tool_call>{\"name\":\"weather_current\",\"arguments\":{\"location\":\"San Francisco, CA\"}}</tool_call>")
        let flushed = parser.flush()
        XCTAssertEqual(visible + flushed.visible, "Checking now.")
        XCTAssertEqual(flushed.toolCalls.count, 1)
        XCTAssertEqual(flushed.toolCalls[0].name, "weather_current")
        let args = try? JSONSerialization.jsonObject(with: Data(flushed.toolCalls[0].argumentsJSON.utf8)) as? [String: Any]
        XCTAssertEqual(args?["location"] as? String, "San Francisco, CA")
    }
}
