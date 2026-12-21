import XCTest
@testable import QuickScribe
@testable import QuickScribeCore

final class AskSettingsAndTailscaleTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var secrets: MemoryProfileSecrets!

    override func setUp() {
        suite = "qs-ask-settings-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        secrets = MemoryProfileSecrets()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
    }

    func testAskModeDefaultsOffWithLowThinking() {
        let store = AskSettingsStore(defaults: defaults, secrets: secrets)
        let s = store.load()
        XCTAssertFalse(s.enabled, "Ask mode ships opt-in and off by default")
        XCTAssertEqual(s.defaultThinking, .low)
        XCTAssertEqual(s.quickChord, .ctrlOption)
        XCTAssertEqual(s.reviewChord, .ctrlOptionShift)
        XCTAssertEqual(s.pillCorner, .topRight)
        XCTAssertTrue(s.servers.isEmpty)
    }

    func testTailscaleAddressesAreTrustedAndFakeHostsRejected() {
        let trusted = [
            "100.64.0.1", "100.100.100.100", "100.127.255.254",
            "mac-studio.tail1234.ts.net", "studio.ts.net",
            "127.0.0.1", "localhost", "192.168.1.50", "mini.local",
        ]
        for host in trusted {
            XCTAssertTrue(EndpointSettings.isLocal(host: host), "expected trusted: \(host)")
            let profile = AskServerProfile(name: "Test", address: "http://\(host):8000/v1")
            XCTAssertNil(profile.addressProblem, "plain HTTP allowed on private/Tailscale host: \(host)")
            XCTAssertTrue(profile.isLocalOrTailscale)
            XCTAssertFalse(profile.isCloud)
        }

        let untrusted = [
            "100.63.255.255", "100.128.0.1", "ts.net.evil.com",
            "mac.ts.net.attacker.com", "api.openai.com", ".ts.net",
        ]
        for host in untrusted {
            XCTAssertFalse(EndpointSettings.isLocal(host: host), "must NOT be local: \(host)")
        }

        let cloudHTTP = AskServerProfile(name: "Cloud", address: "http://api.example.com/v1")
        XCTAssertNotNil(cloudHTTP.addressProblem, "public cloud plain HTTP must be refused")

        let cloudHTTPS = AskServerProfile(name: "Cloud", address: "https://api.example.com/v1")
        XCTAssertNil(cloudHTTPS.addressProblem)
        XCTAssertTrue(cloudHTTPS.isCloud)
    }

    func testMultipleServerProfilesAndKeychainIsolation() throws {
        let store = AskSettingsStore(defaults: defaults, secrets: secrets)
        let mac = AskServerProfile(name: "This Mac", address: "http://127.0.0.1:8000/v1", defaultModel: "local-fast")
        let studio = AskServerProfile(name: "Mac Studio", address: "http://mac-studio.ts.net:8000/v1", defaultModel: "qwen-27b", defaultThinking: .medium)
        let cloud = AskServerProfile(name: "Cloud", address: "https://api.example.com/v1", defaultModel: "gpt-mini")

        var settings = AskSettings(enabled: true, servers: [mac, studio, cloud], activeServerID: studio.id, activeModel: "qwen-27b")
        store.save(settings)

        try store.setAPIKey("sk-studio-secret", for: studio.id)
        try store.setAPIKey("sk-cloud-secret", for: cloud.id)

        let loaded = store.load()
        XCTAssertEqual(loaded.servers.count, 3)
        XCTAssertEqual(loaded.activeServer?.name, "Mac Studio")
        XCTAssertEqual(loaded.effectiveThinking, .medium)
        XCTAssertEqual(store.apiKey(for: studio.id), "sk-studio-secret")
        XCTAssertEqual(store.apiKey(for: cloud.id), "sk-cloud-secret")
        XCTAssertNil(store.apiKey(for: mac.id))

        let dumped = defaults.dictionaryRepresentation().description
        XCTAssertFalse(dumped.contains("sk-studio-secret"))
        XCTAssertFalse(dumped.contains("sk-cloud-secret"))

        try store.deleteAPIKey(for: cloud.id)
        XCTAssertNil(store.apiKey(for: cloud.id))

        settings.activeServerID = cloud.id
        settings.activeModel = ""
        store.save(settings)
        XCTAssertEqual(store.load().effectiveModel, "gpt-mini")
        XCTAssertEqual(store.load().effectiveThinking, .low)
    }

    func testSeedFromExistingEndpointRunsOnlyWhenEmpty() {
        let store = AskSettingsStore(defaults: defaults, secrets: secrets)
        let endpoint = EndpointSettings(address: "http://192.168.1.20:1234/v1", cleanupModel: "tidy-model")
        let seeded = store.seedFromEndpointIfNeeded(endpoint)
        XCTAssertEqual(seeded.servers.count, 1)
        XCTAssertEqual(seeded.servers[0].address, endpoint.address)
        XCTAssertEqual(seeded.effectiveModel, "tidy-model")
        XCTAssertFalse(seeded.enabled, "seeding must NOT auto-enable Ask mode")

        let second = store.seedFromEndpointIfNeeded(EndpointSettings(address: "http://10.0.0.2:9000/v1"))
        XCTAssertEqual(second.servers.count, 1, "does not duplicate when servers already exist")
    }

    func testThinkingLevelStepsAndPayloads() {
        XCTAssertEqual(ThinkingLevel.off.enableThinking, false)
        XCTAssertNil(ThinkingLevel.off.reasoningEffort)
        XCTAssertEqual(ThinkingLevel.low.enableThinking, true)
        XCTAssertEqual(ThinkingLevel.low.reasoningEffort, "low")
        XCTAssertEqual(ThinkingLevel.low.next(), .medium)
        XCTAssertEqual(ThinkingLevel.max.next(), .max)
        XCTAssertEqual(ThinkingLevel.low.previous(), .off)
        XCTAssertEqual(ThinkingLevel.off.previous(), .off)
    }

    func testSafeModifierChordsNeverCollideWithDictate() {
        for chord in ModifierChord.allCases {
            XCTAssertFalse(chord.needsControl && chord.needsCommand, "\(chord) must never use Dictate's ⌃⌘")
            XCTAssertTrue(chord.plainLabel.contains(chord.label), "\(chord) plainLabel must include symbol")
        }
        XCTAssertEqual(ModifierChord.ctrlOption.plainLabel, "Control + Option (⌃⌥)")
        XCTAssertEqual(ModifierChord.ctrlOptionShift.plainLabel, "Control + Option + Shift (⌃⌥⇧)")
    }

    func testAllDictationPromptsIncludingRewriteAreEditableAndResettable() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("prompts.json")
        let library = PromptLibrary(fileURL: url)
        let ids = ["polish", "concise", "active_voice", FactoryPrompts.promptEnhancerID, FactoryPrompts.rewriteID]
        XCTAssertEqual(PromptLibrary.labels.map(\.id), ids)
        for id in ids {
            try library.save(id, text: "Custom \(id) prompt.")
            XCTAssertEqual(PromptLibrary(fileURL: url).prompt(id, route: .apple), "Custom \(id) prompt.")
            XCTAssertEqual(PromptLibrary(fileURL: url).prompt(id, route: .service), "Custom \(id) prompt.")
            try library.reset(id)
            XCTAssertEqual(PromptLibrary(fileURL: url).entry(id)?.custom, false)
        }
    }

    func testSyncWithConfiguredEndpointLinksUpdatesAndPreservesAddedServers() {
        let store = AskSettingsStore(defaults: defaults, secrets: secrets)
        // Start with an empty Ask server list and a configured main Inference server.
        let initialEndpoint = EndpointSettings(address: "http://127.0.0.1:1234/v1", cleanupModel: "local-qwen")
        let synced1 = store.syncWithConfiguredEndpoint(initialEndpoint)
        XCTAssertEqual(synced1.servers.count, 1)
        XCTAssertTrue(synced1.servers[0].isLinkedToInferenceServer)
        XCTAssertEqual(synced1.servers[0].name, "Configured Inference Server")
        XCTAssertEqual(synced1.activeServerID, synced1.servers[0].id)
        XCTAssertEqual(synced1.effectiveModel, "local-qwen")

        // User adds two extra servers (Mac Studio + Cloud).
        var updated = synced1
        let studio = AskServerProfile(name: "Mac Studio", address: "http://mac-studio.ts.net:8000/v1", defaultModel: "qwen-27b")
        let cloud = AskServerProfile(name: "Cloud", address: "https://api.example.com/v1", defaultModel: "cloud-model")
        updated.servers.append(contentsOf: [studio, cloud])
        updated.activeServerID = studio.id
        updated.activeModel = "qwen-27b"
        store.save(updated)

        // Main Inference server address changes; linked profile updates in place, added servers untouched.
        let changedEndpoint = EndpointSettings(address: "http://127.0.0.1:9999/v1", cleanupModel: "new-local")
        let synced2 = store.syncWithConfiguredEndpoint(changedEndpoint)
        XCTAssertEqual(synced2.servers.count, 3)
        XCTAssertEqual(synced2.servers[0].address, "http://127.0.0.1:9999/v1")
        XCTAssertTrue(synced2.servers[0].isLinkedToInferenceServer)
        XCTAssertEqual(synced2.servers[1].name, "Mac Studio")
        XCTAssertEqual(synced2.servers[2].name, "Cloud")
        XCTAssertEqual(synced2.activeServerID, studio.id, "must preserve user's chosen active server")
    }

    func testLegacySeededServerUpgradesToLinkedProfileWithoutDuplicating() {
        let store = AskSettingsStore(defaults: defaults, secrets: secrets)
        let legacy = AskServerProfile(name: "Local Server", address: "http://127.0.0.1:1234/v1", defaultModel: "qwen")
        store.save(AskSettings(enabled: true, servers: [legacy], activeServerID: legacy.id, activeModel: "qwen"))

        let synced = store.syncWithConfiguredEndpoint(EndpointSettings(address: "http://127.0.0.1:1234/v1", cleanupModel: "qwen"))
        XCTAssertEqual(synced.servers.count, 1)
        XCTAssertEqual(synced.servers[0].id, legacy.id)
        XCTAssertTrue(synced.servers[0].isLinkedToInferenceServer)
    }

    @MainActor
    func testLinkedServerInheritsEndpointAPIKeyWithoutLeakingToAddedServers() throws {
        let askStore = AskSettingsStore(defaults: defaults, secrets: secrets)
        let endpointSecrets = MemorySecrets.Store("sk-main-inference-key")
        let endpointStore = EndpointSettingsStore(defaults: defaults, secrets: endpointSecrets)
        endpointStore.save(EndpointSettings(address: "http://127.0.0.1:1234/v1", cleanupModel: "local-model"))

        let controller = AskController(store: askStore, endpointStore: endpointStore)
        controller.ensureDefaultServerSynced()
        let linked = try XCTUnwrap(controller.activeServer)
        XCTAssertTrue(linked.isLinkedToInferenceServer)
        XCTAssertEqual(controller.resolvedAPIKey(for: linked), "sk-main-inference-key")

        let cloud = AskServerProfile(name: "Cloud", address: "https://api.example.com/v1", defaultModel: "cloud-model")
        var s = controller.settings
        s.servers.append(cloud)
        controller.updateSettings(s)
        XCTAssertNil(controller.resolvedAPIKey(for: cloud), "default Inference server key must NEVER leak to added cloud servers")

        try askStore.setAPIKey("sk-cloud-only", for: cloud.id)
        XCTAssertEqual(controller.resolvedAPIKey(for: cloud), "sk-cloud-only")
    }

    @MainActor
    func testQuickAskDefaultsToConfiguredServerAndAutoPicksFirstChatModel() async throws {
        let service = try FakeService()
        try service.start()
        defer { service.stop() }
        service.queue(service.text(#"""
        {"data":[{"id":"whisper-stt","model_type":"audio_stt"},{"id":"qwen-chat","model_type":"llm"}]}
        """#), forPath: "/v1/models")
        service.queue(service.text("data: {\"choices\":[{\"delta\":{\"content\":\"What is the capital?\"}}]}\n\ndata: [DONE]\n\n", contentType: "text/event-stream"), forPath: "/v1/chat/completions")
        service.queue(service.text("data: {\"choices\":[{\"delta\":{\"content\":\"Canberra.\"}}]}\n\ndata: [DONE]\n\n", contentType: "text/event-stream"), forPath: "/v1/chat/completions")

        let askStore = AskSettingsStore(defaults: defaults, secrets: secrets)
        let endpointStore = EndpointSettingsStore(defaults: defaults, secrets: MemorySecrets.Store("sk-ep"))
        // Configure Inference server WITHOUT a cleanup model selected (Apple Native for cleanup).
        endpointStore.save(EndpointSettings(address: service.baseURL, cleanupModel: "", useCustomCleanup: false))

        let controller = AskController(store: askStore, endpointStore: endpointStore)
        controller.handleSpokenRequest(transcript: "uh what is the capital", isReview: false)

        let deadline = Date().addingTimeInterval(3)
        while controller.model.state != .done && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(controller.model.state, .done)
        XCTAssertEqual(controller.activeModelName, "qwen-chat")
        XCTAssertEqual(controller.model.turns.last?.response, "Canberra.")
        XCTAssertEqual(controller.activeServer?.isLinkedToInferenceServer, true)
    }
}
