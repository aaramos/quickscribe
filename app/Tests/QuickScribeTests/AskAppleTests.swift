import AppKit
import SwiftUI
import XCTest
@testable import QuickScribe
@testable import QuickScribeCore

/// Apple's model as an Ask choice, with a stand-in for the model itself.
@MainActor
final class AskAppleTests: XCTestCase {
    private final class FakeApple: AppleAnswering, @unchecked Sendable {
        struct Turn { let messages: [AskChatMessage]; let tools: [String]; let allowsToolCalls: Bool; let rewriting: Bool }
        private let lock = NSLock()
        private var replies: [Result<AskStreamResult, AskLLMError>]
        private var seen: [Turn] = []
        var turns: [Turn] { lock.withLock { seen } }
        let seesImages = true
        init(_ replies: [Result<AskStreamResult, AskLLMError>]) { self.replies = replies }
        func problem() -> String? { nil }
        func turn(messages: [AskChatMessage], tools: [MCPToolDefinition], allowsToolCalls: Bool, rewriting: Bool,
                  firstSignalTimeout: TimeInterval, onEvent: @escaping @Sendable (AskStreamEvent) -> Void) async throws -> AskStreamResult {
            let reply = lock.withLock {
                seen.append(Turn(messages: messages, tools: tools.map(\.name), allowsToolCalls: allowsToolCalls, rewriting: rewriting))
                return replies.isEmpty ? .failure(.emptyReply) : replies.removeFirst()
            }
            let result = try reply.get()
            if !result.content.isEmpty { onEvent(.contentDelta(result.content)) }
            return result
        }
    }

    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "qs-ask-apple-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func controller(_ settings: AskSettings, apple: FakeApple, endpoint: EndpointSettings? = nil) -> AskController {
        let store = AskSettingsStore(defaults: defaults, secrets: MemoryProfileSecrets())
        store.save(settings)
        let endpoints = endpoint.map { value in
            let s = EndpointSettingsStore(defaults: defaults, secrets: MemorySecrets.Store(nil))
            s.save(value)
            return s
        }
        return AskController(store: store, endpointStore: endpoints, client: AskLLMClient(apple: apple))
    }

    private func finish(_ controller: AskController) async throws {
        for _ in 0..<200 {
            switch controller.model.state {
            case .done, .error, .pill(.doneMinimized): return
            default: try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        XCTFail("never finished: \(controller.model.state)")
    }

    // MARK: Which model answers

    func testAppleAnswersOnlyForSomeoneWithNoServer() {
        XCTAssertEqual(AskSettings().activeServer, .apple)
        XCTAssertFalse(AskSettings().enabled, "Ask stays off until it is turned on")
        let studio = AskServerProfile(name: "Studio", address: "http://127.0.0.1:1234/v1", defaultModel: "m")
        XCTAssertEqual(AskSettings(servers: [studio]).activeServer, studio, "an existing server keeps its place")
        XCTAssertTrue(AskServerProfile.apple.isConfigured)
        XCTAssertNil(AskServerProfile.apple.addressProblem)
        XCTAssertFalse(AskServerProfile.apple.isCloud)
    }

    func testAddingAServerLaterDoesNotMoveQuestionsToIt() {
        let c = controller(AskSettings(), apple: FakeApple([]))
        var s = c.settings
        s.enabled = true
        c.updateSettings(s)
        s = c.settings
        s.servers.append(AskServerProfile(name: "Cloud", address: "https://api.example.com/v1", defaultModel: "big"))
        c.updateSettings(s)
        XCTAssertTrue(c.usesApple)
        // The same when a server is set up for dictation.
        let synced = c.store.syncWithConfiguredEndpoint(EndpointSettings(address: "http://127.0.0.1:1234/v1", cleanupModel: "x"))
        XCTAssertEqual(synced.servers.count, 2)
        XCTAssertEqual(synced.activeServer, .apple)
        XCTAssertEqual(synced.effectiveModel, AskServerProfile.apple.defaultModel)
    }

    func testSwitchingBetweenAppleAndAServer() {
        let studio = AskServerProfile(name: "Studio", address: "http://127.0.0.1:1234/v1", defaultModel: "qwen")
        let c = controller(AskSettings(enabled: true, servers: [studio], activeServerID: studio.id, activeModel: "qwen",
                                       defaultThinking: .medium, mcpServers: []), apple: FakeApple([]))
        XCTAssertTrue(c.offersThinking)
        c.selectServer(AskServerProfile.apple.id)
        XCTAssertTrue(c.usesApple)
        XCTAssertFalse(c.offersThinking)
        XCTAssertFalse(c.offersTools)
        XCTAssertTrue(c.isCurrentModelVisionCapable)
        XCTAssertEqual(c.activeServerDisplayName, "Apple (on this Mac)")
        XCTAssertEqual(c.settings.servers, [studio], "Apple is never saved as a server")
        c.selectServer(studio.id)
        XCTAssertEqual(c.activeModelName, "qwen")
        XCTAssertEqual(c.model.activeThinking, .medium)
    }

    // MARK: Asking

    func testASpokenQuestionIsPolishedAndAnsweredByApple() async throws {
        let apple = FakeApple([.success(.init(content: "What is the capital of Australia?")),
                               .success(.init(content: "Canberra."))])
        let c = controller(AskSettings(enabled: true, mcpServers: []), apple: apple)
        c.handleSpokenRequest(transcript: "um what's the capital of australia", isReview: false)
        try await finish(c)
        XCTAssertEqual(apple.turns.map(\.rewriting), [true, false])
        XCTAssertEqual(c.model.turns.last?.response, "Canberra.")
        XCTAssertEqual(c.model.turns.last?.serverName, AskServerProfile.apple.name)
    }

    func testAToolRunsBetweenRoundsAndTheNoteReachesTheAnswer() async throws {
        let call = AskToolCall(id: "1", name: AskLocalContextFormatter.timeToolName, argumentsJSON: "{}")
        let apple = FakeApple([.success(.init(content: "", toolCalls: [call])),
                               .success(.init(content: "It is noon.", note: "Search results were shortened to fit Apple's model."))])
        let c = controller(AskSettings(enabled: true, mcpServers: [], shareTimeAndLocation: true, customLocation: "Oslo"), apple: apple)
        c.sendTypedFollowUp("What time is it?")
        try await finish(c)
        XCTAssertEqual(apple.turns.count, 2)
        XCTAssertEqual(apple.turns[1].messages.last?.role, .tool)
        XCTAssertEqual(c.model.turns.last?.toolActivities.count, 1)
        XCTAssertEqual(c.model.turns.last?.note, "Search results were shortened to fit Apple's model.")
    }

    func testAnAppleProblemIsSaidPlainlyAndKeepsTheQuestion() async throws {
        let c = controller(AskSettings(enabled: true, mcpServers: []), apple: FakeApple([.failure(.tooLongForApple)]))
        c.sendTypedFollowUp("Summarize this book")
        try await finish(c)
        guard case .error(let error) = c.model.state else { return XCTFail("\(c.model.state)") }
        XCTAssertEqual(error.title, "Too long for Apple's model")
        XCTAssertTrue(error.detail.contains("larger model"))
        XCTAssertEqual(error.savedPrompt, "Summarize this book")
    }

    // MARK: Fitting

    /// Counts a character as a token, and like Apple's own counter refuses a result
    /// that comes without its call.
    private func size(_ m: [AskChatMessage]) throws -> Int {
        let called = Set(m.flatMap(\.toolCalls).map(\.id))
        guard m.allSatisfy({ $0.role != .tool || called.contains($0.toolCallID ?? "") }) else { throw AskLLMError.invalidReply }
        return m.reduce(0) { $0 + $1.text.count }
    }
    private func result(_ id: String, _ n: Int, _ c: Character = "x") -> AskChatMessage {
        AskChatMessage(role: .tool, text: String(repeating: c, count: n), toolCallID: id, toolName: "web")
    }
    private func message(_ role: AskChatMessage.Role, _ n: Int, _ c: Character = "x") -> AskChatMessage {
        AskChatMessage(role: role, text: String(repeating: c, count: n))
    }

    func testWhatFitsIsLeftAlone() async throws {
        let m = [message(.system, 10), message(.user, 10)]
        let fit = try await AppleFit.fit(m, limit: 100) { try self.size($0) }
        XCTAssertEqual(fit.messages, m)
        XCTAssertNil(fit.note)
    }

    func testLongResultsAreCutBeforeOldMessagesGo() async throws {
        let m = [message(.system, 50), message(.user, 50), message(.assistant, 50), message(.user, 50, "q"),
                 AskChatMessage(role: .assistant, text: "", toolCalls: ["1", "2"].map { AskToolCall(id: $0, name: "web", argumentsJSON: "{}") }),
                 result("1", 5_000), result("2", 100, "s")]
        let fit = try await AppleFit.fit(m, limit: 1_000) { try self.size($0) }
        XCTAssertLessThanOrEqual(try size(fit.messages), 1_000)
        XCTAssertEqual(fit.messages.count, 7)
        XCTAssertEqual(fit.messages.last, m.last, "a short result is not cut for a long one")
        XCTAssertTrue(fit.messages[5].text.hasSuffix(AppleFit.cutMark))
        XCTAssertEqual(fit.note, "Search results were shortened to fit Apple's model.")
    }

    func testOldestMessagesGoAsPairsAndTheNewestStays() async throws {
        let m = [message(.system, 50), message(.user, 300, "a"), message(.assistant, 300, "b"),
                 message(.user, 300, "c"), message(.assistant, 300, "d"), message(.user, 100, "q")]
        let fit = try await AppleFit.fit(m, limit: 800) { try self.size($0) }
        XCTAssertEqual(fit.messages, [m[0], m[3], m[4], m[5]])
        XCTAssertEqual(fit.note, "Earlier messages were left out to fit Apple's model.")
    }

    func testAQuestionThatIsTooLongByItselfIsRefusedNotCut() async {
        do {
            _ = try await AppleFit.fit([message(.system, 50), message(.user, 5_000)], limit: 1_000) { try self.size($0) }
            XCTFail("should not fit")
        } catch { XCTAssertEqual(error as? AskLLMError, .tooLongForApple) }
    }

    func testToolSchemasFromRealServersConvert() {
        for json in [#"{"type":"object","properties":{}}"#, "not json",
                     #"{"type":"object","required":["query"],"properties":{"query":{"type":"string","description":"q"},"days":{"anyOf":[{"type":"integer"},{"type":"null"}]},"vertical":{"type":"string","enum":["news","organic"]},"tags":{"type":"array","items":{"type":"string"}},"near":{"type":"object","properties":{"lat":{"type":"number"}}},"deep":{"type":["boolean","null"]}}}"#] {
            XCTAssertNotNil(AppleToolSchema.make(Data(json.utf8), name: "Web_Router__web_search"), json)
        }
    }

    // MARK: How it looks

    /// Set QS_ASK_SHOTS to a folder to look at the window and the settings.
    func testTheAnswerAndSettingsRender() async throws {
        let c = controller(AskSettings(enabled: true, mcpServers: []),
                           apple: FakeApple([.success(.init(content: "The sky is blue because air scatters blue light more than red.",
                                                            note: "Earlier messages were left out to fit Apple's model."))]))
        c.sendTypedFollowUp("Why is the sky blue?")
        try await finish(c)
        c.expand()
        let views: [(String, NSView, NSSize)] = [
            ("answer", NSHostingView(rootView: AskPaneRootView(controller: c, onRequestFocus: {}, onBeginDrag: {})), NSSize(width: 560, height: 420)),
            ("settings", NSHostingView(rootView: AskSettingsView(controller: c)), NSSize(width: 720, height: 1_250)),
        ]
        for (name, view, size) in views {
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            if let folder = ProcessInfo.processInfo.environment["QS_ASK_SHOTS"] {
                try rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
            }
        }
    }
}
