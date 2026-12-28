import XCTest
@testable import QuickScribeCore

final class AskMediaTests: XCTestCase {
    // MARK: - What an address is

    func testKindsFromAddresses() {
        XCTAssertEqual(AskMedia.kind(ofAddress: "https://example.com/a/photo.JPG?w=800"), .image)
        XCTAssertEqual(AskMedia.kind(ofAddress: "https://cdn.example.com/clip.mp4"), .video)
        XCTAssertEqual(AskMedia.kind(ofAddress: "https://example.com/live/master.m3u8"), .video)
        XCTAssertEqual(AskMedia.kind(ofAddress: "https://example.com/show/ep12.mp3#t=30"), .audio)
        XCTAssertEqual(AskMedia.kind(ofAddress: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42"), .youtube)
        XCTAssertEqual(AskMedia.kind(ofAddress: "https://youtu.be/dQw4w9WgXcQ"), .youtube)
        XCTAssertEqual(AskMedia.kind(ofAddress: "https://www.youtube.com/shorts/abcDEF12345"), .youtube)
        XCTAssertEqual(AskMedia.kind(ofAddress: "https://vimeo.com/76979871"), .vimeo)
    }

    func testOrdinaryPagesAndOddSchemesAreNotMedia() {
        for address in ["https://example.com/article", "https://www.youtube.com/@channel", "https://www.youtube.com/watch?list=PL1",
                        "https://vimeo.com/about", "file:///Users/me/secret.png", "javascript:alert(1)//x.png", "ftp://example.com/a.mp3",
                        "data:image/png;base64,AAAA", "example.com/photo.png"] {
            XCTAssertNil(AskMedia.kind(ofAddress: address), address)
        }
    }

    func testPlayerAddressesCarryOnlyTheCleanedID() {
        let youtube = AskMediaItem(kind: .youtube, url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=x")
        XCTAssertEqual(youtube.embedURL?.absoluteString, "https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ?autoplay=1&playsinline=1")
        XCTAssertEqual(AskMediaItem(kind: .vimeo, url: "https://vimeo.com/76979871").embedURL?.absoluteString,
                       "https://player.vimeo.com/video/76979871?dnt=1")
        XCTAssertNil(AskMedia.kind(ofAddress: "https://youtu.be/abc\"><script>"), "nothing but letters, digits, - and _ reaches the player page")
        XCTAssertNil(AskMediaItem(kind: .image, url: "https://example.com/a.png").embedURL)
    }

    // MARK: - Lines

    func testALineOfPicturesIsMedia() {
        let items = AskMedia.items(onLine: "  ![A red fox](https://example.com/fox.jpg) ![](https://example.com/img?id=7)  ")
        XCTAssertEqual(items, [AskMediaItem(kind: .image, url: "https://example.com/fox.jpg", title: "A red fox"),
                               AskMediaItem(kind: .image, url: "https://example.com/img?id=7")])
    }

    func testALinkAloneOnALinePlaysOnlyWhenItIsMedia() {
        XCTAssertEqual(AskMedia.items(onLine: "- [Episode 12](https://example.com/ep12.mp3)"),
                       [AskMediaItem(kind: .audio, url: "https://example.com/ep12.mp3", title: "Episode 12")])
        XCTAssertEqual(AskMedia.items(onLine: "https://youtu.be/dQw4w9WgXcQ"), [AskMediaItem(kind: .youtube, url: "https://youtu.be/dQw4w9WgXcQ")])
        XCTAssertEqual(AskMedia.items(onLine: "2. <https://example.com/talk.mp4>")?.first?.kind, .video)
        XCTAssertNil(AskMedia.items(onLine: "[The article](https://example.com/story)"))
        XCTAssertNil(AskMedia.items(onLine: "https://example.com/story"))
    }

    func testALineWithOtherWordsStaysProse() {
        XCTAssertNil(AskMedia.items(onLine: "Here it is: ![fox](https://example.com/fox.jpg)"))
        XCTAssertNil(AskMedia.items(onLine: "Watch [the talk](https://example.com/talk.mp4) tonight."))
        XCTAssertNil(AskMedia.items(onLine: "![fox](https://example.com/fox.jpg"), "half-written while streaming")
        XCTAssertNil(AskMedia.items(onLine: "![fox](fox.jpg)"), "a relative address cannot be loaded")
    }

    func testAPictureMarkInASentenceBecomesALink() {
        XCTAssertEqual(AskMedia.inlinePicturesAsLinks("See ![the fox](https://example.com/fox.jpg) and ![](https://example.com/b.png)."),
                       "See [the fox](https://example.com/fox.jpg) and [picture](https://example.com/b.png).")
    }

    // MARK: - Blocks

    func testAnswerSplitsIntoProseAndMedia() {
        let answer = """
        The red fox is common in Europe.

        ![Red fox](https://example.com/fox.jpg)

        ![Arctic fox](https://example.com/arctic.jpg)

        A short film:
        [Foxes at dusk](https://vimeo.com/76979871)
        And that is all.
        """
        let blocks = MarkdownBlockParser.parse(answer)
        XCTAssertEqual(blocks.count, 5)
        XCTAssertEqual(blocks[0], .prose("The red fox is common in Europe."))
        guard case .media(let pictures) = blocks[1] else { return XCTFail("\(blocks[1])") }
        XCTAssertEqual(pictures.map(\.title), ["Red fox", "Arctic fox"], "pictures on neighbouring lines sit together")
        XCTAssertEqual(blocks[2], .prose("A short film:"))
        XCTAssertEqual(blocks[3], .media([AskMediaItem(kind: .vimeo, url: "https://vimeo.com/76979871", title: "Foxes at dusk")]))
        XCTAssertEqual(blocks[4], .prose("And that is all."))
    }

    func testMediaInsideCodeIsLeftAsCode() {
        let blocks = MarkdownBlockParser.parse("```\n![x](https://example.com/a.png)\n```")
        XCTAssertEqual(blocks.count, 1)
        guard case .codeBlock = blocks[0] else { return XCTFail("\(blocks[0])") }
    }

    // MARK: - Loading

    func testOnlySourcedPicturesLoadByThemselves() {
        let picture = AskMediaItem(kind: .image, url: "https://example.com/fox.jpg")
        let clip = AskMediaItem(kind: .youtube, url: "https://youtu.be/dQw4w9WgXcQ")
        XCTAssertEqual(AskMedia.loading(for: picture, isSourced: true), .automatic)
        XCTAssertEqual(AskMedia.loading(for: picture, isSourced: false), .onRequestUnsourced)
        XCTAssertEqual(AskMedia.loading(for: clip, isSourced: true), .onRequest)
        XCTAssertEqual(AskMedia.loading(for: clip, isSourced: false), .onRequestUnsourced)
    }

    func testSourcedMeansTheExactAddressNotJustTheSite() {
        let allowed: Set<String> = [AskGrounding.normalize("https://example.com/"), AskGrounding.normalize("https://example.com/fox.jpg")]
        XCTAssertTrue(AskMedia.isSourced("https://www.example.com/fox.jpg", allowed: allowed))
        XCTAssertFalse(AskMedia.isSourced("https://example.com/made-up.jpg", allowed: allowed), "reading a site's front page does not vouch for a file on it")
    }

    func testConversationKnowsWhatToolsAndThePersonSupplied() {
        var state = AskConversationState()
        state.sendTurn(prompt: "show https://example.com/mine.png", raw: "show https://example.com/mine.png", attachments: [],
                       wasEnhanced: false, serverName: "S", modelName: "M")
        state.recordToolEvidence(AskGrounding.evidence(
            toolName: "image_search", argumentsJSON: "{}",
            resultText: #"{"results":[{"title":"Fox","url":"https://example.com/page","image_url":"https://cdn.example.com/fox.jpg"}]}"#))
        XCTAssertTrue(state.isSourcedMedia("https://cdn.example.com/fox.jpg"), "a picture address anywhere in a tool result counts")
        XCTAssertTrue(state.isSourcedMedia("https://example.com/mine.png"))
        XCTAssertFalse(state.isSourcedMedia("https://cdn.example.com/other.jpg"))
    }

    // MARK: - The link check

    func testAMadeUpPictureIsRemovedWhole() {
        let allowed: Set<String> = [AskGrounding.normalize("https://example.com/real.jpg")]
        let answer = "![Real](https://example.com/real.jpg)\n![Invented fox](https://example.com/fake.jpg)\n![](https://example.com/fake2.jpg)"
        let check = AskGrounding.checkLinks(in: answer, allowed: allowed)
        XCTAssertEqual(check.removed, 2)
        XCTAssertEqual(check.text, "![Real](https://example.com/real.jpg)\n(picture removed: Invented fox)\n(picture removed)")
        XCTAssertNil(AskMedia.items(onLine: "(picture removed: Invented fox)"))
    }
}
