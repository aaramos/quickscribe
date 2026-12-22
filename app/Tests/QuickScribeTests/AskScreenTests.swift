import AppKit
import SwiftUI
import XCTest
@testable import QuickScribe
@testable import QuickScribeCore

/// Asking about the screen, with stand-ins for macOS's picker and the model.
@MainActor
final class AskScreenTests: XCTestCase {
    private final class FakePicker: ScreenPicking {
        var result: Result<ScreenShot?, ScreenPickError> = .success(nil)
        var picked: [ScreenChoice] = []
        var hold = false
        func pick(_ choice: ScreenChoice, aroundPicture: @escaping (Bool) -> Void) async throws -> ScreenShot? {
            picked.append(choice)
            while hold { try await Task.sleep(for: .milliseconds(5)) }
            let shot = try result.get()
            if shot != nil { aroundPicture(true); aroundPicture(false) }
            return shot
        }
    }
    private final class FakeApple: AppleAnswering, @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [[AskChatMessage]] = []
        var turns: [[AskChatMessage]] { lock.withLock { seen } }
        let seesImages: Bool
        init(seesImages: Bool) { self.seesImages = seesImages }
        func problem() -> String? { nil }
        func turn(messages: [AskChatMessage], tools: [MCPToolDefinition], allowsToolCalls: Bool, rewriting: Bool,
                  firstSignalTimeout: TimeInterval, onEvent: @escaping @Sendable (AskStreamEvent) -> Void) async throws -> AskStreamResult {
            lock.withLock { seen.append(messages) }
            onEvent(.contentDelta("You owe $142."))
            return AskStreamResult(content: "You owe $142.")
        }
    }

    private var suite = ""
    private var defaults: UserDefaults!
    private let picker = FakePicker()

    override func setUp() async throws {
        suite = "qs-ask-screen-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func controller(sees: Bool = true, servers: [AskServerProfile] = []) -> (AskController, FakeApple) {
        let store = AskSettingsStore(defaults: defaults, secrets: MemoryProfileSecrets())
        store.save(AskSettings(enabled: true, servers: servers, mcpServers: []))
        let apple = FakeApple(seesImages: sees)
        return (AskController(store: store, client: AskLLMClient(apple: apple), screenPicker: picker), apple)
    }

    private func image(_ lines: [String], width: Int = 900, height: Int = 500) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (i, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 40, y: height - 80 - i * 60), withAttributes: [.font: NSFont.systemFont(ofSize: 34), .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.current = nil
        return try XCTUnwrap(context.makeImage())
    }

    private func add(_ c: AskController, _ choice: ScreenChoice = .window, _ lines: [String] = ["Amount due: $142"]) async throws {
        picker.result = .success(ScreenShot(image: try image(lines), name: "Preview: bill.pdf"))
        c.addScreen(choice)
        try await settle(c)
    }
    /// The first read on a Mac that has never done one can take half a minute.
    private func words(_ c: AskController) async throws -> String {
        for _ in 0..<6_000 {
            if let text = c.model.pendingAttachments.first?.screen?.text { return text }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("the words were never read")
        return ""
    }
    private func settle(_ c: AskController) async throws {
        for _ in 0..<1_000 where c.isAddingScreen { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(c.isAddingScreen)
    }
    private func answer(_ c: AskController, _ question: String) async throws {
        c.sendTypedFollowUp(question)
        for _ in 0..<6_000 where c.model.state != .done { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(c.model.state, .done)
    }

    // MARK: Adding

    func testAPictureWaitsInTheOpenWindowAndNothingIsSent() async throws {
        let (c, apple) = controller()
        var hidden: [Bool] = [], focused = 0
        c.onHideForPicture = { hidden.append($0) }
        c.onFocusRequested = { focused += 1 }
        try await add(c)
        XCTAssertEqual(picker.picked, [.window])
        XCTAssertEqual(c.model.state, .done, "the window opens so the picture can be seen")
        let item = try XCTUnwrap(c.model.pendingAttachments.first)
        XCTAssertEqual(item.filename, "Preview: bill.pdf")
        XCTAssertTrue(item.isImage)
        let text = try await words(c)
        XCTAssertTrue(text.contains("142"), "the words are read on this Mac")
        XCTAssertNotNil(NSImage(data: try XCTUnwrap(item.screen).thumbnail))
        XCTAssertEqual(hidden, [true, false])
        XCTAssertEqual(focused, 1)
        XCTAssertTrue(apple.turns.isEmpty)
        c.removeAttachment(item.id)
        XCTAssertTrue(c.model.pendingAttachments.isEmpty)
    }

    func testPickingNothingChangesNothing() async throws {
        let (c, _) = controller()
        c.addScreen(.entireScreen)
        try await settle(c)
        XCTAssertEqual(picker.picked, [.entireScreen])
        XCTAssertEqual(c.model.state, .hidden)
        XCTAssertNil(c.screenProblem)
    }

    func testAFailureIsSaidInTheWindow() async throws {
        let (c, _) = controller()
        picker.result = .failure(.notAllowed)
        c.addScreen(.window)
        try await settle(c)
        XCTAssertEqual(c.model.state, .done)
        XCTAssertEqual(c.screenProblem, ScreenPickError.notAllowed.message)
        c.close()
        XCTAssertNil(c.screenProblem)
    }

    func testAPickerLeftOpenDoesNotBlockTheNextTry() async throws {
        let (c, _) = controller()
        picker.hold = true
        c.addScreen(.window)
        c.addScreen(.entireScreen)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(picker.picked, [.window, .entireScreen])
        picker.hold = false
        try await settle(c)
    }

    // MARK: Not kept

    func testAPicturePickedForAClosedChatIsDropped() async throws {
        let (c, _) = controller()
        try await answer(c, "Hello")
        picker.hold = true
        picker.result = .success(ScreenShot(image: try image(["Private"]), name: "Mail"))
        c.addScreen(.window)
        try await Task.sleep(for: .milliseconds(20))
        c.close()
        picker.hold = false
        try await settle(c)
        XCTAssertEqual(c.model.state, .hidden)
        XCTAssertTrue(c.model.pendingAttachments.isEmpty)
    }

    func testClosingForgetsThePicture() async throws {
        let (c, _) = controller()
        try await add(c)
        try await answer(c, "What do I owe?")
        try await add(c)
        c.close()
        XCTAssertTrue(c.model.turns.isEmpty)
        XCTAssertTrue(c.model.pendingAttachments.isEmpty)
    }

    func testCancellingAReviewDoesNotLeaveItsPictureForTheNextQuestion() {
        var m = AskConversationState()
        let item = AskAttachment(filename: "Mail", byteCount: 1, payload: .image(mimeType: "image/jpeg", data: Data([1])))
        m.pendingAttachments = [item]
        m.state = .confirming(ConfirmDraft(originalTranscript: "a", enhancedPrompt: "a", attachments: [item]))
        m.handleEscape(paneHasFocus: true)
        XCTAssertTrue(m.pendingAttachments.isEmpty)
    }

    // MARK: What each model gets

    func testAVisionModelGetsThePictureAndFollowUpsKeepIt() async throws {
        let (c, apple) = controller()
        try await add(c)
        try await answer(c, "What do I owe?")
        try await answer(c, "Why?")
        XCTAssertEqual(apple.turns.count, 2)
        for turn in apple.turns {
            let sent = turn.flatMap(\.attachments)
            XCTAssertEqual(sent.filter(\.isImage).count, 1)
            XCTAssertTrue(sent.contains { if case .text(let t) = $0.payload { return t.contains("142") }; return false },
                          "Apple's model makes up small print unless it gets the words too")
        }
        XCTAssertNil(c.model.turns.last?.note)
    }

    func testATextOnlyModelGetsTheWordsAndSaysSo() async throws {
        let (c, apple) = controller(sees: false)
        try await add(c)
        XCTAssertFalse(c.imageBlockedByNonVisionModel)
        XCTAssertEqual(c.screenDestination, "Words only. Stays on this Mac")
        try await answer(c, "What do I owe?")
        let sent = try XCTUnwrap(apple.turns.first?.last?.attachments.first)
        guard case .text(let words) = sent.payload else { return XCTFail("a picture was sent") }
        XCTAssertTrue(words.contains("142"))
        XCTAssertTrue(words.contains("missing"))
        XCTAssertEqual(c.model.turns.last?.note, AskScreen.textOnlyNote)
        XCTAssertTrue(c.model.turns.last?.attachments.first?.isImage == true, "the picture is still there for a model that can see")
    }

    func testAPictureWithNoWordsNeedsAVisionModel() async throws {
        let (c, _) = controller(sees: false)
        try await add(c, .window, [])
        XCTAssertFalse(c.imageBlockedByNonVisionModel, "not known yet")
        let text = try await words(c)
        XCTAssertEqual(text, "")
        XCTAssertTrue(c.imageBlockedByNonVisionModel)
    }

    func testLongScreensAreCutToFitApplesModel() throws {
        let item = AskAttachment(filename: "Entire screen", byteCount: 1, payload: .image(mimeType: "image/jpeg", data: Data([1])),
                                 screen: AskScreenInfo(text: String(repeating: "x", count: 15_000), thumbnail: Data()))
        let sent = AskScreen.withWordsForApple([AskChatMessage(role: .user, text: "q", attachments: [item])])
        guard case .text(let words)? = sent.first?.attachments.last?.payload else { return XCTFail("no words") }
        XCTAssertLessThan(words.count, 8_300)
        XCTAssertTrue(words.contains("Only parts of it are here"))
    }

    func testOrdinaryPicturesAreNotTurnedIntoWords() {
        let photo = AskAttachment(filename: "a.png", byteCount: 1, payload: .image(mimeType: "image/png", data: Data([1])))
        let m = [AskChatMessage(role: .user, text: "q", attachments: [photo])]
        XCTAssertEqual(AskScreen.wordsOnly(m), m)
        XCTAssertTrue(photo.needsVision)
    }

    // MARK: Where it goes

    func testOnlyThisMacCountsAsStayingHere() {
        func here(_ address: String) -> Bool { AskServerProfile(name: "S", address: address, defaultModel: "m").isThisMac }
        XCTAssertTrue(AskServerProfile.apple.isThisMac)
        for a in ["http://localhost:1234/v1", "http://127.0.0.1:1234/v1", "http://[::1]:1234/v1"] { XCTAssertTrue(here(a), a) }
        for a in ["http://192.168.1.20:1234/v1", "https://your-host.ts.net/v1", "http://studio.local:1234/v1", "https://127.example.com/v1", ""] {
            XCTAssertFalse(here(a), a)
        }
    }

    func testSwitchingToAnotherMachineSaysEarlierPicturesGoToo() async throws {
        let studio = AskServerProfile(name: "Studio", address: "http://192.168.1.20:1234/v1", defaultModel: "m")
        let (c, _) = controller(servers: [studio])
        c.selectServer(AskServerProfile.apple.id)
        try await add(c)
        XCTAssertEqual(c.screenDestination, "Stays on this Mac")
        try await answer(c, "What do I owe?")
        XCTAssertNil(c.earlierScreenNotice)
        c.selectServer(studio.id)
        XCTAssertTrue(c.screenDestination.hasSuffix("Will be sent to Studio"))
        XCTAssertEqual(c.earlierScreenNotice, "Follow-ups also send the screen picture above to Studio.")
    }

    // MARK: The picture

    func testLargePicturesAreMadeSmaller() throws {
        let big = try image(["Hi"], width: 6_016, height: 3_384)
        let data = try XCTUnwrap(AskScreen.jpeg(big, maxPixels: AskScreen.maxPixels, quality: 0.9))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual(rep.pixelsWide, 2_048)
        XCTAssertLessThan(data.count, AskAttachment.maxImageBytes)
        let small = try XCTUnwrap(AskScreen.jpeg(image(["Hi"]), maxPixels: 2_048, quality: 0.9).flatMap(NSBitmapImageRep.init(data:)))
        XCTAssertEqual(small.pixelsWide, 900, "never made larger")
    }

    func testDarkWordsOnAClearBackgroundAreRead() async throws {
        let solid = try image(["Amount due: $142"])
        let context = try XCTUnwrap(CGContext(data: nil, width: 900, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setBlendMode(.normal)
        context.clip(to: CGRect(x: 0, y: 0, width: 900, height: 500), mask: try XCTUnwrap(Self.inkMask(solid)))
        context.setFillColor(.black)
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 500))
        let text = await AskScreen.readText(try XCTUnwrap(context.makeImage()))
        XCTAssertTrue(text.contains("142"), text)
    }
    /// Opaque where the picture is dark.
    private static func inkMask(_ image: CGImage) -> CGImage? {
        let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        c?.setFillColor(gray: 1, alpha: 1)
        c?.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        c?.setBlendMode(.difference)
        c?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return c?.makeImage()
    }

    func testWindowNames() {
        XCTAssertEqual(SystemScreenPicker.name(app: "Preview", title: "bill.pdf"), "Preview: bill.pdf")
        XCTAssertEqual(SystemScreenPicker.name(app: "Notes", title: "Notes"), "Notes")
        XCTAssertEqual(SystemScreenPicker.name(app: "Mail", title: ""), "Mail")
        XCTAssertEqual(SystemScreenPicker.name(app: nil, title: nil), "Window")
        XCTAssertLessThan(SystemScreenPicker.name(app: "A", title: String(repeating: "x", count: 500)).count, 70)
    }

    // MARK: How it looks

    /// Set QS_ASK_SHOTS to a folder to look at the windows.
    func testTheWindowsRender() async throws {
        let (c, _) = controller()
        try await add(c)
        try render(c, "screen-ready")
        try await answer(c, "What do I owe?")
        try render(c, "screen-answered")
        let (review, _) = controller(sees: false)
        try await add(review)
        let draft = ConfirmDraft(originalTranscript: "what do I owe", enhancedPrompt: "What do I owe?", attachments: review.model.pendingAttachments)
        try shot(NSHostingView(rootView: AskConfirmSheetView(controller: review, draft: draft)), "screen-review")
        let (failed, _) = controller()
        picker.result = .failure(.notAllowed)
        failed.addScreen(.window)
        try await settle(failed)
        try render(failed, "screen-problem")
    }
    private func render(_ c: AskController, _ name: String) throws {
        try shot(NSHostingView(rootView: AskPaneRootView(controller: c, onRequestFocus: {}, onBeginDrag: {})), name)
    }
    private func shot(_ view: NSView, _ name: String) throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 440), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        if let folder = ProcessInfo.processInfo.environment["QS_ASK_SHOTS"] {
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
    }
}
