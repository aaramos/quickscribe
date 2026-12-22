import XCTest
@testable import QuickScribe
@testable import QuickScribeCore

final class MCPClientTests: XCTestCase {
    private var service: FakeService!
    private var suite: String!
    private var defaults: UserDefaults!
    private var secrets: MemoryProfileSecrets!

    override func setUpWithError() throws {
        service = try FakeService()
        try service.start()
        suite = "qs-mcp-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        secrets = MemoryProfileSecrets()
    }

    override func tearDown() {
        service.stop()
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
    }

    func testInitializeAndListToolsOverSSEWithSessionAndAuth() async throws {
        let initSSE = """
        data: {"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-03-26","capabilities":{},"serverInfo":{"name":"firecrawl_router_mcp"}}}

        """
        let listSSE = """
        data: {"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"web_search","description":"Search the web","inputSchema":{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}},{"name":"web_scrape","description":"Read a URL","inputSchema":{"type":"object","properties":{"url":{"type":"string"}}}}]}}

        """
        service.queue(service.text(initSSE, contentType: "text/event-stream", headers: ["Mcp-Session-Id": "sess-123"]), forPath: "/mcp")
        service.queue(service.text(listSSE, contentType: "text/event-stream"), forPath: "/mcp")

        let profile = MCPServerProfile(name: "Web Router", address: "\(service.baseURL.replacingOccurrences(of: "/v1", with: ""))/mcp")
        let client = MCPClient()
        let tools = try await client.listTools(profile: profile, apiKey: "wsk-test-token", timeout: 2)

        XCTAssertEqual(tools.map(\.name), ["web_search", "web_scrape"])
        XCTAssertEqual(service.received.count, 2)
        XCTAssertEqual(service.received[0].headers["authorization"], "Bearer wsk-test-token")
        XCTAssertEqual(service.received[0].headers["x-router-client"], "QuickScribe")
        XCTAssertEqual(service.received[1].headers["mcp-session-id"], "sess-123")
    }

    func testCallToolReturnsTextAndTruncatesHugeOutput() async throws {
        let initJSON = #"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-03-26","capabilities":{}}}"#
        let callJSON = #"{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"Result from web"}],"isError":false}}"#
        service.queue(service.text(initJSON), forPath: "/mcp")
        service.queue(service.text(callJSON), forPath: "/mcp")

        let profile = MCPServerProfile(name: "Web Router", address: "\(service.baseURL.replacingOccurrences(of: "/v1", with: ""))/mcp")
        let result = try await MCPClient().callTool(
            profile: profile,
            apiKey: nil,
            name: "web_search",
            argumentsJSON: #"{"query":"QuickScribe"}"#,
            timeout: 2
        )
        XCTAssertEqual(result.text, "Result from web")
        XCTAssertFalse(result.isError)

        let huge = String(repeating: "x", count: MCPClient.maxToolOutputChars + 500)
        let truncated = MCPClient.truncate(huge)
        XCTAssertTrue(truncated.hasSuffix("[truncated]"))
        XCTAssertLessThan(truncated.count, huge.count)
    }

    func testUnauthorizedAndAddressRules() async {
        service.queue(service.text("{}", status: 401), forPath: "/mcp")
        let local = MCPServerProfile(name: "Web Router", address: "\(service.baseURL.replacingOccurrences(of: "/v1", with: ""))/mcp")
        await XCTAssertThrowsErrorAsync(try await MCPClient().listTools(profile: local, apiKey: "bad", timeout: 2)) { err in
            XCTAssertEqual(err as? MCPError, .unauthorized)
        }

        let publicHTTP = MCPServerProfile(name: "Cloud MCP", address: "http://mcp.example.com/mcp")
        XCTAssertNotNil(publicHTTP.addressProblem)

        let tailscaleHTTPS = MCPServerProfile(name: "Tailscale Router", address: MCPServerProfile.defaultWebRouterTailscaleURL)
        XCTAssertNil(tailscaleHTTPS.addressProblem)
        XCTAssertTrue(tailscaleHTTPS.isLocalOrTailscale)
    }

    func testDefaultSettingsIncludeWebRouterAndIsolateTokenInKeychain() throws {
        let store = AskSettingsStore(defaults: defaults, secrets: secrets)
        // Simulate upgrading an older AskSettings JSON without mcpServers/mcpToolsEnabled.
        let legacyJSON = #"{"enabled":true,"defaultThinking":"low","servers":[]}"#
        defaults.set(Data(legacyJSON.utf8), forKey: "ask.settings.v1")

        let loaded = store.load()
        XCTAssertEqual(loaded.mcpServers.count, 2)
        XCTAssertEqual(loaded.mcpServers[0].name, "Web Router")
        XCTAssertEqual(loaded.mcpServers[0].address, MCPServerProfile.defaultWebRouterLocalURL)
        XCTAssertEqual(loaded.mcpServers[1].name, "Weather")
        XCTAssertEqual(loaded.mcpServers[1].address, MCPServerProfile.defaultWeatherMCPLocalURL)
        XCTAssertTrue(loaded.mcpToolsEnabled)
        XCTAssertFalse(loaded.shareTimeAndLocation)
        XCTAssertEqual(loaded.mcpServers.map(\.enabled), [false, false])
        XCTAssertTrue(loaded.didSeedDefaultWeatherMCP)

        // Removing Weather must persist and NOT re-seed on subsequent loads.
        var updated = loaded
        updated.mcpServers.removeAll { $0.id == MCPServerProfile.defaultWeatherMCPID }
        store.save(updated)
        XCTAssertEqual(store.load().mcpServers.map(\.name), ["Web Router"])

        try store.setMCPToken("wsk-secret-value", for: loaded.mcpServers[0].id)
        XCTAssertEqual(store.mcpToken(for: loaded.mcpServers[0].id), "wsk-secret-value")
        XCTAssertFalse(defaults.dictionaryRepresentation().description.contains("wsk-secret-value"))
    }

    @MainActor
    func testAskControllerExecutesStreamedWebSearchToolCallEndToEnd() async throws {
        let hostBase = service.baseURL.replacingOccurrences(of: "/v1", with: "")
        // 1. MCP initialize + tools/list
        service.queue(service.text(#"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-03-26","capabilities":{}}}"#), forPath: "/mcp")
        service.queue(service.text(#"{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"web_search","description":"Search web","inputSchema":{"type":"object","properties":{"query":{"type":"string"}}}}]}}"#), forPath: "/mcp")
        // 2. LLM round 1 emits split streamed tool call delta for web_search
        let round1 = [
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"Web_Router__web_","arguments":"{\"query\":"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"search","arguments":"\"Mac Studio\"}"}}]},"finish_reason":"tool_calls"}]}"#,
            "data: [DONE]",
        ].joined(separator: "\n\n") + "\n\n"
        service.queue(service.text(round1, contentType: "text/event-stream"), forPath: "/v1/chat/completions")
        // 3. MCP initialize + tools/call
        service.queue(service.text(#"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-03-26","capabilities":{}}}"#), forPath: "/mcp")
        service.queue(service.text(#"{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"Mac Studio ships with M4 Max and M3 Ultra (https://apple.com)."}]}}"#), forPath: "/mcp")
        // 4. LLM round 2 streams final grounded answer
        let round2 = "data: {\"choices\":[{\"delta\":{\"content\":\"According to apple.com, Mac Studio uses M4 Max and M3 Ultra.\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
        service.queue(service.text(round2, contentType: "text/event-stream"), forPath: "/v1/chat/completions")

        let llmProfile = AskServerProfile(name: "Local LLM", address: service.baseURL, defaultModel: "qwen")
        let mcpProfile = MCPServerProfile(name: "Web Router", address: "\(hostBase)/mcp", enabled: true)
        let store = AskSettingsStore(defaults: defaults, secrets: secrets)
        store.save(AskSettings(
            enabled: true,
            servers: [llmProfile],
            activeServerID: llmProfile.id,
            activeModel: "qwen",
            mcpServers: [mcpProfile],
            mcpToolsEnabled: true
        ))
        try store.setMCPToken("wsk-live", for: mcpProfile.id)

        let controller = AskController(
            store: store,
            contextProvider: StaticAskContextProvider(
                location: AskLocationInfo(city: "San Francisco", region: "California", country: "United States", timezoneID: "America/Los_Angeles", source: "Test")
            )
        )
        controller.sendTypedFollowUp("What chips does the Mac Studio use?")

        let deadline = Date().addingTimeInterval(4)
        while controller.model.state != .done && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertEqual(controller.model.state, .done)
        XCTAssertEqual(controller.model.turns.last?.response, "According to apple.com, Mac Studio uses M4 Max and M3 Ultra.")
        XCTAssertEqual(controller.model.turns.last?.toolActivities.count, 1)
        XCTAssertEqual(controller.model.turns.last?.toolActivities.first?.displayLabel, "Searching: \"Mac Studio\"")
        XCTAssertEqual(controller.model.turns.last?.toolActivities.first?.isRunning, false)
        XCTAssertEqual(controller.model.turns.last?.toolActivities.first?.isError, false)

        let chatRequests = service.received.filter { $0.path == "/v1/chat/completions" }
        XCTAssertEqual(chatRequests.count, 2)
        let secondBody = try XCTUnwrap(JSONSerialization.jsonObject(with: chatRequests[1].body) as? [String: Any])
        let msgs = try XCTUnwrap(secondBody["messages"] as? [[String: Any]])
        XCTAssertTrue(msgs.contains { ($0["role"] as? String) == "tool" && (($0["content"] as? String)?.contains("apple.com") ?? false) })
    }

    @MainActor
    func testTimeAndLocationToolsAndContextInjection() async throws {
        // Pure helper checks
        let fixed = Date(timeIntervalSince1970: 1_797_829_200)
        let localTimeRes = AskLocalContextFormatter.executeTimeTool(argumentsJSON: "{}", now: fixed, defaultTimeZone: TimeZone(identifier: "America/Los_Angeles")!)
        XCTAssertFalse(localTimeRes.isError)
        XCTAssertTrue(localTimeRes.text.contains("America/Los_Angeles"))

        let tokyoRes = AskLocalContextFormatter.executeTimeTool(argumentsJSON: #"{"timezone":"Asia/Tokyo"}"#, now: fixed)
        XCTAssertFalse(tokyoRes.isError)
        XCTAssertTrue(tokyoRes.text.contains("Asia/Tokyo"))

        let badTZ = AskLocalContextFormatter.executeTimeTool(argumentsJSON: #"{"timezone":"Not/A_Zone"}"#, now: fixed)
        XCTAssertTrue(badTZ.isError)

        let loc = AskLocationInfo(city: "San Francisco", region: "California", country: "United States", timezoneID: "America/Los_Angeles", source: "Test")
        let locRes = AskLocalContextFormatter.formatLocationToolResult(loc)
        XCTAssertFalse(locRes.isError)
        XCTAssertTrue(locRes.text.contains("San Francisco, California, United States"))

        let ctx = AskLocalContextFormatter.systemContextBlock(date: fixed, timeZone: TimeZone(identifier: "America/Los_Angeles")!, location: loc)
        XCTAssertTrue(ctx.contains("Local time:"))
        XCTAssertTrue(ctx.contains("San Francisco"))

        // End-to-end AskController executing local get_current_time + get_my_location
        let round1 = [
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"t1","function":{"name":"get_current_time","arguments":"{\"timezone\":\"PST\"}"}},{"index":1,"id":"t2","function":{"name":"get_my_location","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"#,
            "data: [DONE]",
        ].joined(separator: "\n\n") + "\n\n"
        service.queue(service.text(round1, contentType: "text/event-stream"), forPath: "/v1/chat/completions")
        let round2 = "data: {\"choices\":[{\"delta\":{\"content\":\"You are in San Francisco.\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
        service.queue(service.text(round2, contentType: "text/event-stream"), forPath: "/v1/chat/completions")

        let llmProfile = AskServerProfile(name: "Local LLM", address: service.baseURL, defaultModel: "qwen")
        let store = AskSettingsStore(defaults: defaults, secrets: secrets)
        store.save(AskSettings(
            enabled: true,
            servers: [llmProfile],
            activeServerID: llmProfile.id,
            activeModel: "qwen",
            mcpServers: [],
            mcpToolsEnabled: false,
            shareTimeAndLocation: true
        ))

        let controller = AskController(
            store: store,
            contextProvider: StaticAskContextProvider(location: loc)
        )
        controller.sendTypedFollowUp("Where am I and what time is it?")

        let deadline = Date().addingTimeInterval(4)
        while controller.model.state != .done && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertEqual(controller.model.state, .done)
        XCTAssertEqual(controller.model.turns.last?.response, "You are in San Francisco.")
        XCTAssertEqual(controller.model.turns.last?.toolActivities.count, 2)

        let chatRequests = service.received.filter { $0.path == "/v1/chat/completions" }
        XCTAssertEqual(chatRequests.count, 2)
        let firstBody = try XCTUnwrap(JSONSerialization.jsonObject(with: chatRequests[0].body) as? [String: Any])
        let firstMsgs = try XCTUnwrap(firstBody["messages"] as? [[String: Any]])
        let sysText = try XCTUnwrap(firstMsgs.first(where: { ($0["role"] as? String) == "system" })?["content"] as? String)
        XCTAssertTrue(sysText.contains("Local time:"))
        XCTAssertTrue(sysText.contains("San Francisco"))
    }

    @MainActor
    func testWeatherToolActivityLabels() {
        XCTAssertEqual(AskController.toolActivityLabel(name: "weather_current", argumentsJSON: #"{"location":"Austin, TX"}"#), "Weather in Austin, TX")
        XCTAssertEqual(AskController.toolActivityLabel(name: "weather_forecast", argumentsJSON: #"{"location":"Austin, TX"}"#), "Forecast for Austin, TX")
        XCTAssertEqual(AskController.toolActivityLabel(name: "weather_alerts", argumentsJSON: #"{"location":"Austin, TX"}"#), "Weather alerts: Austin, TX")
        XCTAssertEqual(AskController.toolActivityLabel(name: "get_current_time", argumentsJSON: #"{"timezone":"UTC"}"#), "Checking time (UTC)")
        XCTAssertEqual(AskController.toolActivityLabel(name: "get_my_location", argumentsJSON: "{}"), "Checking your location")
    }

    @MainActor
    func testAskControllerExecutesInlineXMLToolCallWithoutLeakingToAnswer() async throws {
        let hostBase = service.baseURL.replacingOccurrences(of: "/v1", with: "")
        // 1. MCP initialize + tools/list
        service.queue(service.text(#"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-03-26","capabilities":{}}}"#), forPath: "/mcp")
        service.queue(service.text(#"{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"web_search","description":"Search web","inputSchema":{"type":"object","properties":{"query":{"type":"string"}}}}]}}"#), forPath: "/mcp")
        // 2. LLM round 1 emits raw Qwen4 XML tool_call inside delta.content
        let rawXML = "<tool_call>\\n<function=Web_Router__web_search>\\n<parameter=query>\\n119th Congress summary\\n</parameter>\\n<parameter=days>\\n3\\n</parameter>\\n</function>\\n</tool_call>"
        let round1 = "data: {\"choices\":[{\"delta\":{\"content\":\"\(rawXML)\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
        service.queue(service.text(round1, contentType: "text/event-stream"), forPath: "/v1/chat/completions")
        // 3. MCP initialize + tools/call
        service.queue(service.text(#"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-03-26","capabilities":{}}}"#), forPath: "/mcp")
        service.queue(service.text(#"{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"Congress passed the funding extension."}]}}"#), forPath: "/mcp")
        // 4. LLM round 2 streams clean final answer
        let round2 = "data: {\"choices\":[{\"delta\":{\"content\":\"The Senate passed the funding extension.\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
        service.queue(service.text(round2, contentType: "text/event-stream"), forPath: "/v1/chat/completions")

        let llmProfile = AskServerProfile(name: "Local LLM", address: service.baseURL, defaultModel: "qwen")
        let mcpProfile = MCPServerProfile(name: "Web Router", address: "\(hostBase)/mcp", enabled: true)
        let store = AskSettingsStore(defaults: defaults, secrets: secrets)
        store.save(AskSettings(
            enabled: true,
            servers: [llmProfile],
            activeServerID: llmProfile.id,
            activeModel: "qwen",
            mcpServers: [mcpProfile],
            mcpToolsEnabled: true,
            shareTimeAndLocation: false
        ))

        let controller = AskController(
            store: store,
            contextProvider: StaticAskContextProvider(location: nil)
        )
        controller.sendTypedFollowUp("Summarize the 119th Congress.")

        let deadline = Date().addingTimeInterval(4)
        while controller.model.state != .done && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertEqual(controller.model.state, .done)
        let finalAnswer = controller.model.turns.last?.response ?? ""
        XCTAssertEqual(finalAnswer, "The Senate passed the funding extension.")
        XCTAssertFalse(finalAnswer.contains("<tool_call>"))
        XCTAssertEqual(controller.model.turns.last?.toolActivities.first?.displayLabel, "Searching: \"119th Congress summary\"")
    }

    // MARK: - Privacy defaults

    func testFreshSettingsShareNothingAndTrustNoToolServer() {
        let fresh = AskSettingsStore(defaults: defaults, secrets: secrets).load()
        XCTAssertFalse(fresh.shareTimeAndLocation)
        XCTAssertFalse(fresh.mcpServers.contains { $0.enabled })
    }

    func testSettingsFrom230AreTurnedOffOnceAndLaterChoicesStick() throws {
        let store = AskSettingsStore(defaults: defaults, secrets: secrets)
        var router = MCPServerProfile.defaultWebRouter
        router.enabled = true
        var moved = MCPServerProfile.defaultWeatherMCP
        moved.address = "https://weather.example/mcp"
        moved.enabled = true
        let own = MCPServerProfile(name: "Mine", address: "http://127.0.0.1:9000/mcp")
        store.save(AskSettings(enabled: true, mcpServers: [router, moved, own],
                               shareTimeAndLocation: true, privacyDefaultsVersion: 0))

        var loaded = store.load()
        XCTAssertTrue(loaded.enabled)
        XCTAssertFalse(loaded.shareTimeAndLocation)
        // Only the untouched built-in entry goes off; servers the person set up stay on.
        XCTAssertEqual(loaded.mcpServers.map(\.enabled), [false, true, true])

        loaded.shareTimeAndLocation = true
        loaded.mcpServers[0].enabled = true
        store.save(loaded)
        XCTAssertEqual(store.load(), loaded)
    }

    func testTheOldTimeoutDefaultIsRaisedOnceAndChosenTimeoutsStick() {
        let store = AskSettingsStore(defaults: defaults, secrets: secrets)
        XCTAssertEqual(store.load().firstTokenTimeoutSeconds, 180)
        for (saved, expected) in [(20.0, 180.0), (45, 45)] {
            store.save(AskSettings(firstTokenTimeoutSeconds: saved, timeoutDefaultsVersion: 0))
            XCTAssertEqual(store.load().firstTokenTimeoutSeconds, expected)
        }
        // Someone who picks 20 after the change keeps it.
        store.save(AskSettings(firstTokenTimeoutSeconds: 20))
        XCTAssertEqual(store.load().firstTokenTimeoutSeconds, 20)
    }

    @MainActor
    func testLocationIsLookedUpOnlyWithAskAndSharingBothOn() async throws {
        for (enabled, share, expected) in [(false, true, 0), (true, false, 0), (true, true, 1)] {
            let store = AskSettingsStore(defaults: defaults, secrets: secrets)
            store.save(AskSettings(enabled: enabled, shareTimeAndLocation: share))
            let provider = CountingContextProvider()
            let controller = AskController(store: store, contextProvider: provider)
            controller.warmContext()
            try await Task.sleep(nanoseconds: 100_000_000)
            XCTAssertEqual(provider.lookups, expected, "enabled=\(enabled) share=\(share)")
        }
    }

    @MainActor
    func testLocationSummarySaysWhenNothingIsShared() {
        let provider = StaticAskContextProvider(location: nil, statusSummary: "Using approximate location")
        for (enabled, share, expected) in [
            (true, false, "Location sharing is off: nothing is looked up or sent"),
            (false, true, "Ask mode is off: nothing is looked up or sent"),
            (true, true, "Using approximate location"),
        ] {
            let store = AskSettingsStore(defaults: defaults, secrets: secrets)
            store.save(AskSettings(enabled: enabled, shareTimeAndLocation: share))
            XCTAssertEqual(AskController(store: store, contextProvider: provider).currentLocationSummary, expected)
        }
    }

    func testRouterKeepsSameNamedToolsApart() throws {
        func tool(_ name: String, _ s: MCPServerProfile) -> MCPToolDefinition {
            MCPToolDefinition(serverID: s.id, serverName: s.name, name: name, description: "")
        }
        let a = MCPServerProfile(name: "Web Router", address: "http://127.0.0.1:1/mcp")
        let b = MCPServerProfile(name: "Other", address: "http://127.0.0.1:2/mcp")
        let twin = MCPServerProfile(name: "Web Router", address: "http://127.0.0.1:3/mcp")
        var router = MCPToolRouter()
        let names = [a, b, twin].map { router.add(tool("web_search", $0), server: $0).name }
        XCTAssertEqual(names, ["Web_Router__web_search", "Other__web_search", "Web_Router__web_search_2"])
        XCTAssertEqual(names.map { router.route(for: $0)?.server.id }, [a.id, b.id, twin.id])
        XCTAssertEqual(router.route(for: names[2])?.toolName, "web_search")
        XCTAssertNil(router.route(for: "web_search"))

        // A server cannot take over a built-in tool, and names stay within the API's rules.
        XCTAssertNotEqual(router.add(tool("get_my_location", b), server: b).name, "get_my_location")
        let odd = MCPServerProfile(name: String(repeating: "é b", count: 30), address: "http://127.0.0.1:4/mcp")
        let long = router.add(tool(String(repeating: "x.y", count: 40), odd), server: odd).name
        XCTAssertNotNil(long.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression))
    }
}

private final class CountingContextProvider: AskContextProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var lookups: Int { lock.withLock { count } }
    func resolveLocation(customOverride: String) async -> AskLocationInfo? {
        lock.withLock { count += 1 }
        return nil
    }
    func cachedLocation() -> AskLocationInfo? { nil }
    @MainActor func requestMacLocationPermission() {}
    @MainActor var macLocationStatusSummary: String { "" }
}
