import AppKit
import XCTest
@testable import QuickScribe
@testable import QuickScribeCore

/// Scrolls a real window of the test's own: a fixed header and sidebar beside a long page.
@MainActor
final class ScrollCaptureTests: XCTestCase {
    final class TestWindow: ScrollingWindow, @unchecked Sendable {
        let window: NSWindow
        let scroll: NSScrollView
        let lamp = NSView(frame: NSRect(x: 860, y: 560, width: 30, height: 30))
        let visibleHeight: Double
        var flickers = false, stuck = false, endless = false
        var stopAfter = Int.max
        private var scrolls = 0, pictures = 0

        @MainActor init(lines: [String]) {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
            root.wantsLayer = true
            func label(_ text: String, _ frame: NSRect) {
                let l = NSTextField(labelWithString: text)
                l.font = .systemFont(ofSize: 14)
                l.textColor = .black
                l.frame = frame
                root.addSubview(l)
            }
            label("Riverside Reader File Edit", NSRect(x: 20, y: 565, width: 400, height: 22))
            for (i, name) in ["Inbox", "Drafts", "Archive", "Receipts"].enumerated() {
                label(name, NSRect(x: 20, y: 480 - i * 110, width: 140, height: 22))
            }
            scroll = NSScrollView(frame: NSRect(x: 180, y: 0, width: 720, height: 550))
            scroll.hasVerticalScroller = false
            let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 720, height: 550))
            text.font = .systemFont(ofSize: 15)
            text.textColor = .black
            text.backgroundColor = .white
            text.string = lines.joined(separator: "\n")
            text.isVerticallyResizable = true
            text.layoutManager?.ensureLayout(for: text.textContainer!)
            text.sizeToFit()
            scroll.documentView = text
            root.addSubview(scroll)
            lamp.wantsLayer = true
            root.addSubview(lamp)
            window.contentView = root
            visibleHeight = 550
        }
        @MainActor var position: Double {
            get { scroll.contentView.bounds.minY }
            set {
                let most = max(0, scroll.documentView!.frame.height - scroll.contentView.bounds.height)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: min(most, max(0, newValue))))
            }
        }
        var stopRequested: Bool { scrolls > stopAfter }
        func scroll(by points: Double) async {
            scrolls += 1
            guard !stuck else { return }
            await MainActor.run { position = endless && points < 0 ? position : position + points }
        }
        func picture(small: Bool) async throws -> CGImage {
            try await MainActor.run {
                pictures += 1
                let view = window.contentView!
                let scale = small ? 1 : 2
                let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 900 * scale, pixelsHigh: 600 * scale, bitsPerSample: 8,
                                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                rep.size = view.bounds.size
                view.cacheDisplay(in: view.bounds, to: rep)
                let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
                if flickers {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = context
                    (pictures % 2 == 0 ? NSColor.red : .blue).setFill()
                    NSRect(x: 40, y: 20, width: 100, height: 60).fill()
                    context.flushGraphics()
                    NSGraphicsContext.restoreGraphicsState()
                }
                return try XCTUnwrap(rep.cgImage)
            }
        }
    }

    static func page(_ count: Int) -> [String] {
        let words = ["maple", "harbor", "violet", "copper", "meadow", "lantern", "orchard", "granite", "ribbon", "thunder", "walnut"]
        return (1...count).map { "Clause \($0): the \(words[$0 % 11]) \(words[($0 / 11 + 3) % 11]) agreement renews on day \($0 * 7)" }
    }
    private func run(_ w: TestWindow) async throws -> ScrolledPictures { try await ScrollCapture.run(w, settle: .milliseconds(1)) }
    private func clauses(_ text: String) -> [Int] {
        text.matches(of: #/Clause (\d+):/#).compactMap { Int($0.1) }
    }

    func testTheWholePageIsReadOnceInOrderAndPutBack() async throws {
        let w = TestWindow(lines: Self.page(150))
        w.position = 1_234
        let r = try await run(w)
        XCTAssertEqual(r.ending, .bottom)
        XCTAssertGreaterThan(r.more.count, 4)
        XCTAssertEqual(w.position, 1_234, accuracy: 2, "left where the person had it")
        let text = await AskScreen.readText(r.first, more: r.more)
        XCTAssertEqual(clauses(text), Array(1...150), "every line once, in order")
        for fixed in ["Inbox", "Receipts", "Riverside Reader"] {
            XCTAssertEqual(text.components(separatedBy: fixed).count, 2, "\(fixed) is said once")
        }
    }

    func testAPageAtTheTopGoesBackToTheTop() async throws {
        let w = TestWindow(lines: Self.page(80))
        _ = try await run(w)
        XCTAssertEqual(w.position, 0)
    }

    func testAWindowThatDoesNotScrollGivesOnePicture() async throws {
        for stuck in [true, false] {
            let w = TestWindow(lines: Self.page(stuck ? 150 : 5))
            w.stuck = stuck
            let r = try await run(w)
            XCTAssertEqual(r.ending, .didNotScroll)
            XCTAssertTrue(r.more.isEmpty)
        }
    }

    func testSomethingAnimatingIsNotScrolling() async throws {
        let still = TestWindow(lines: Self.page(5))
        still.flickers = true
        let one = try await run(still)
        XCTAssertEqual(one.ending, .didNotScroll)
        let long = TestWindow(lines: Self.page(90))
        long.flickers = true
        let r = try await run(long)
        XCTAssertEqual(r.ending, .bottom)
        let text = await AskScreen.readText(r.first, more: r.more)
        XCTAssertEqual(clauses(text), Array(1...90))
    }

    func testAnEndlessPageStops() async throws {
        let w = TestWindow(lines: Self.page(700))
        let r = try await run(w)
        XCTAssertEqual(r.ending, .limit)
        XCTAssertEqual(r.more.count + 1, ScrollCapture.maxScreens)
        let shot = ScreenShot.scrolled(r, name: "Safari: Feed")
        XCTAssertEqual(shot.name, "Safari: Feed · 20 screens")
        XCTAssertEqual(shot.note, "Stopped after 20 screens. There may be more below.")
    }

    func testEscapeKeepsWhatThereIsAndPutsThePageBack() async throws {
        let w = TestWindow(lines: Self.page(150))
        w.stopAfter = 3
        let r = try await run(w)
        XCTAssertEqual(r.ending, .stopped)
        XCTAssertGreaterThan(r.more.count, 0)
        XCTAssertLessThan(r.more.count, 4)
        XCTAssertEqual(w.position, 0)
    }

    func testRepeatedLinesInATableAreKept() {
        // Rows of the same word, joined by the numbers beside them.
        func screen(_ from: Int) -> [ScreenLine] {
            (0..<10).flatMap { i in [ScreenLine(text: "Row \(from + i)", x: 0.1, y: 0.05 + Double(i) * 0.1), ScreenLine(text: "Yes", x: 0.6, y: 0.05 + Double(i) * 0.1)] }
        }
        let text = ScreenWords.join([screen(1), screen(8)])
        XCTAssertEqual(text.components(separatedBy: "Row ").count - 1, 17)
        for i in 1...17 { XCTAssertTrue(text.contains("Row \(i)"), "\(i)") }
        XCTAssertEqual(text.components(separatedBy: "Yes").count - 1, 17)
    }

    func testScreensThatShareNothingAreBothKept() {
        let a = [ScreenLine(text: "one", x: 0.1, y: 0.5)], b = [ScreenLine(text: "two", x: 0.1, y: 0.5)]
        XCTAssertEqual(ScreenWords.join([a, b]), "one\ntwo")
        XCTAssertEqual(ScreenWords.join([]), "")
    }

    // MARK: Too long for a small model

    func testTheAnswerIsFoundFarDownALongPage() {
        var lines = Self.page(220)
        lines[208] = "Clause 209: pets are allowed up to 35 pounds with a $250 fee"
        let text = lines.joined(separator: "\n")
        XCTAssertGreaterThan(text.count, 8_000)
        for question in ["What is the pet policy?", "Can I bring my dog?"] {
            let picked = Passages.pick(text, for: question, limit: 8_000)
            XCTAssertLessThanOrEqual(picked.count, 8_000)
            XCTAssertTrue(picked.contains("35 pounds"), question)
            XCTAssertTrue(picked.hasPrefix("Clause 1:"), "the start says what it is")
            XCTAssertTrue(picked.contains(Passages.gap))
            XCTAssertEqual(clauses(picked), clauses(picked).sorted(), "in the page's own order")
        }
    }

    func testAShortPageIsSentWhole() {
        XCTAssertEqual(Passages.pick("a\nb", for: "q", limit: 100), "a\nb")
        let one = String(repeating: "x", count: 5_000)
        XCTAssertLessThanOrEqual(Passages.pick(one, for: "", limit: 1_000).count, 1_000)
    }

    // MARK: What is sent

    func testModelsGetTheWordsAndNotTooManyPictures() async throws {
        let w = TestWindow(lines: Self.page(400))
        let r = try await run(w)
        let item = await AskScreen.attachment(r.first, more: r.more, name: "Safari: Lease · \(r.more.count + 1) screens", existingValidCount: 0)
            .withWords(String(repeating: "word ", count: 3_000))
        let message = AskChatMessage(role: .user, text: "q", attachments: [item])
        let server = AskScreen.withWordsForScrolled([message])[0]
        let parts = try XCTUnwrap(AskAttachment.buildUserContent(prompt: "q", attachments: server.attachments) as? [[String: Any]])
        XCTAssertEqual(parts.filter { $0["type"] as? String == "image_url" }.count, AskScreen.maxScrolledPictures)
        XCTAssertGreaterThan((parts.first?["text"] as? String ?? "").count, 15_000, "all the words")
        XCTAssertTrue(AskScreen.isCutForApple(item))
        let words = AskAttachment.buildUserContent(prompt: "q", attachments: AskScreen.wordsOnly([message])[0].attachments)
        XCTAssertTrue(words is String, "no pictures for a model without vision")
        // A single picture still goes alone.
        let single = AskChatMessage(role: .user, text: "q", attachments: [await AskScreen.attachment(r.first, name: "A", existingValidCount: 0).withWords("w")])
        XCTAssertEqual(AskScreen.withWordsForScrolled([single]), [single])
    }
}
