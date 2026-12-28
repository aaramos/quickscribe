import XCTest
@testable import QuickScribeCore

final class AskGroundingTests: XCTestCase {
    // MARK: - Addresses

    func testNormalizeIgnoresSchemeWWWFragmentAndTrailingPunctuation() {
        XCTAssertEqual(AskGrounding.normalize("https://www.APNews.com/article/Abc/"), "apnews.com/article/Abc")
        XCTAssertEqual(AskGrounding.normalize("http://apnews.com/article/Abc#top"), "apnews.com/article/Abc")
        XCTAssertEqual(AskGrounding.normalize("https://apnews.com/article/Abc)."), "apnews.com/article/Abc")
        XCTAssertEqual(AskGrounding.normalize("https://en.wikipedia.org/wiki/Mercury_(planet)"), "en.wikipedia.org/wiki/Mercury_(planet)")
        XCTAssertEqual(AskGrounding.normalize("https://a.com/x?id=1&b=2"), "a.com/x?id=1&b=2")
    }

    func testURLsAreFoundInsideEscapedJSONAndMarkdown() {
        let text = #"{"markdown":"See [story](https:\/\/apnews.com\/article\/one) and\nhttps://example.org/two."}"#
        XCTAssertEqual(AskGrounding.urls(in: text), ["apnews.com/article/one", "example.org/two"])
    }

    // MARK: - Reading tool results

    func testSearchResultsBecomeSources() {
        let json = #"""
        {"results":[
          {"title":"Chip bill heads to Trump","url":"https://apnews.com/article/chips","content":"The president said he would sign it.","published_date":"2026-12-27"},
          {"title":"Storm warning","url":"https://example.org/storm","content":"Fourteen states."}
        ],"served_by":"searxng"}
        """#
        let evidence = AskGrounding.evidence(toolName: "web_search", argumentsJSON: #"{"query":"news"}"#, resultText: json)
        XCTAssertEqual(evidence.sources.count, 2)
        XCTAssertEqual(evidence.sources[0].kind, .result)
        XCTAssertEqual(evidence.sources[0].title, "Chip bill heads to Trump")
        XCTAssertEqual(evidence.sources[0].excerpt, "The president said he would sign it.")
        XCTAssertEqual(evidence.sources[0].published, "2026-12-27")
        XCTAssertEqual(evidence.seenURLs, ["apnews.com/article/chips", "example.org/storm"])
    }

    func testScrapedPageIsAPageAndItsLinksAreSeen() {
        let json = ##"{"url":"https://apnews.com/","title":"AP News","markdown":"# Top\n[Chip bill](https://apnews.com/article/chips)\nMore text."}"##
        let evidence = AskGrounding.evidence(toolName: "web_scrape", argumentsJSON: #"{"url":"https://apnews.com/"}"#, resultText: json)
        XCTAssertEqual(evidence.sources.count, 1)
        XCTAssertEqual(evidence.sources[0].kind, .page)
        XCTAssertTrue(evidence.sources[0].excerpt.contains("Chip bill"))
        XCTAssertTrue(evidence.seenURLs.contains("apnews.com/article/chips"))
        XCTAssertTrue(evidence.seenURLs.contains("apnews.com"))
    }

    /// A long result is cut at the size limit, so it stops being valid JSON.
    func testCutOffJSONStillYieldsSources() {
        let search = #"{"results":[{"title":"One","url":"https:\/\/a.com\/1","content":"First body."},{"title":"Two","url":"https://b.com/2","content":"Second bo"# + "\n…[truncated]"
        let found = AskGrounding.evidence(toolName: "web_search", argumentsJSON: "{}", resultText: search)
        XCTAssertEqual(found.sources.map(\.url), ["https://a.com/1", "https://b.com/2"])
        XCTAssertEqual(found.sources.map(\.title), ["One", "Two"])
        XCTAssertEqual(found.sources[0].excerpt, "First body.")
        XCTAssertTrue(found.sources[1].excerpt.hasPrefix("Second bo"))

        let page = #"{"url":"https://c.com/page","title":"Page","markdown":"Line one\nLine two and it goes on"# + "\n…[truncated]"
        let read = AskGrounding.evidence(toolName: "web_scrape", argumentsJSON: #"{"url":"https://c.com/page"}"#, resultText: page)
        XCTAssertEqual(read.sources.count, 1)
        XCTAssertEqual(read.sources[0].kind, .page)
        XCTAssertEqual(read.sources[0].title, "Page")
        XCTAssertTrue(read.sources[0].excerpt.hasPrefix("Line one Line two"))
    }

    func testPlainTextFromAPageReaderIsCreditedToTheAskedPage() {
        let evidence = AskGrounding.evidence(
            toolName: "web_scrape", argumentsJSON: #"{"url":"https://d.com/x"}"#, resultText: "Just the article text."
        )
        XCTAssertEqual(evidence.sources, [AskSource(url: "https://d.com/x", excerpt: "Just the article text.", kind: .page)])
        XCTAssertTrue(evidence.seenURLs.contains("d.com/x"))
    }

    func testAPageReadBeatsASearchResultForTheSameAddress() {
        let merged = AskGrounding.merged([
            AskSource(url: "https://a.com/1/", title: "Title", excerpt: "snippet", kind: .result),
            AskSource(url: "https://www.a.com/1", excerpt: "the whole page", kind: .page),
        ])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].kind, .page)
        XCTAssertEqual(merged[0].excerpt, "the whole page")
        XCTAssertEqual(merged[0].title, "Title")
    }

    // MARK: - The link check

    func testUnsourcedLinksAreRemovedAndSourcedOnesKept() {
        let allowed: Set<String> = ["apnews.com/article/chips", "en.wikipedia.org/wiki/Mercury_(planet)"]
        let answer = """
        Trump said he would sign it ([AP](https://apnews.com/article/chips)).
        A second report ([AP](https://apnews.com/article/made-up-slug-123)) disagrees.
        See https://example.org/invented. Also **https://example.org/bold**
        Planet: [Mercury](https://en.wikipedia.org/wiki/Mercury_(planet)) and <https://nowhere.test/x>
        """
        let check = AskGrounding.checkLinks(in: answer, allowed: allowed)
        XCTAssertEqual(check.removed, 4)
        XCTAssertEqual(check.text, """
        Trump said he would sign it ([AP](https://apnews.com/article/chips)).
        A second report (AP) disagrees.
        See (link removed). Also **(link removed)**
        Planet: [Mercury](https://en.wikipedia.org/wiki/Mercury_(planet)) and (link removed)
        """)
    }

    func testCodeIsLeftAloneAndFrontPageOfAReadSiteIsAllowed() {
        let allowed: Set<String> = ["apnews.com/article/chips"]
        let answer = """
        Run `curl https://api.invented.test/v1` or:
        ```bash
        curl https://api.invented.test/v2
        ```
        From [AP](https://apnews.com/) and [Reuters](https://www.reuters.com/).
        """
        let check = AskGrounding.checkLinks(in: answer, allowed: allowed)
        XCTAssertEqual(check.removed, 1)
        XCTAssertTrue(check.text.contains("`curl https://api.invented.test/v1`"))
        XCTAssertTrue(check.text.contains("curl https://api.invented.test/v2"))
        XCTAssertTrue(check.text.contains("[AP](https://apnews.com/) and Reuters."))
    }

    func testAnswerWithOnlySourcedLinksIsUnchanged() {
        let answer = "Read [this](https://a.com/1) and ![pic](https://a.com/p.png)."
        let check = AskGrounding.checkLinks(in: answer, allowed: ["a.com/1", "a.com/p.png"])
        XCTAssertEqual(check, AskGrounding.LinkCheck(text: answer, removed: 0))
    }

    // MARK: - The source list between turns

    func testLedgerListsEarlierSourcesOldestFirst() throws {
        let block = try XCTUnwrap(AskGrounding.ledgerBlock(turns: [
            [AskSource(url: "https://a.com/1", title: "One", excerpt: "first excerpt", published: "2026-12-27", kind: .result)],
            [],
            [AskSource(url: "https://b.com/2", title: "Two", excerpt: "second excerpt", kind: .page)],
        ]))
        let first = try XCTUnwrap(block.range(of: "From the answer to request 1:"))
        let third = try XCTUnwrap(block.range(of: "From the answer to request 3:"))
        XCTAssertLessThan(first.lowerBound, third.lowerBound)
        XCTAssertFalse(block.contains("request 2"))
        XCTAssertTrue(block.contains("- One — https://a.com/1 (search result only, dated 2026-12-27)\n  first excerpt"))
        XCTAssertTrue(block.contains("- Two — https://b.com/2 (page read)\n  second excerpt"))
    }

    func testLedgerIsNilWithoutSourcesAndDropsOldExcerptsFirstWhenFull() throws {
        XCTAssertNil(AskGrounding.ledgerBlock(turns: [[], []]))

        let long = String(repeating: "x", count: 80)
        let block = try XCTUnwrap(AskGrounding.ledgerBlock(turns: [
            [AskSource(url: "https://old.com/1", title: "Old", excerpt: long + "OLD", kind: .page)],
            [AskSource(url: "https://new.com/2", title: "New", excerpt: long + "NEW", kind: .page)],
        ], budget: 100))
        XCTAssertTrue(block.contains("NEW"))
        XCTAssertFalse(block.contains("OLD"))
        // The address stays even when its excerpt no longer fits.
        XCTAssertTrue(block.contains("https://old.com/1"))
    }

    // MARK: - In the conversation

    private func conversation(firstAnswer: String) -> AskConversationState {
        var sm = AskConversationState(activeThinking: .low)
        sm.beginPolish()
        sm.polishSucceeded(kind: .quick, raw: "news", polished: "Summarize today's news", serverName: "Mac", modelName: "m")
        sm.receiveFirstAnswerToken()
        sm.appendAnswerDelta(firstAnswer)
        return sm
    }

    func testTurnRemembersEvidenceAndRemovesInventedLinksWithANote() {
        var sm = conversation(firstAnswer: "Real: [AP](https://apnews.com/article/chips). Fake: [AP](https://apnews.com/article/invented).")
        sm.recordToolEvidence(AskGrounding.evidence(
            toolName: "web_search", argumentsJSON: "{}",
            resultText: #"{"results":[{"title":"Chips","url":"https://apnews.com/article/chips","content":"He will sign."}]}"#
        ))
        let note = sm.removeUnsourcedLinks()
        XCTAssertEqual(note, AskGrounding.removedLinksNote(1))
        XCTAssertEqual(sm.turns[0].response, "Real: [AP](https://apnews.com/article/chips). Fake: AP.")
        XCTAssertEqual(sm.turns[0].sources.map(\.url), ["https://apnews.com/article/chips"])
    }

    func testLinksAreNotCheckedWhenNoToolReturnedAnAddress() {
        var sm = conversation(firstAnswer: "See [the docs](https://developer.apple.com/documentation/swift).")
        XCTAssertNil(sm.removeUnsourcedLinks())
        XCTAssertTrue(sm.turns[0].response.contains("https://developer.apple.com/documentation/swift"))
    }

    func testAddressThePersonGaveIsAllowed() {
        var sm = AskConversationState(activeThinking: .low)
        sm.beginPolish()
        sm.polishSucceeded(kind: .quick, raw: "x", polished: "Compare https://mine.example/post with the news",
                           serverName: "Mac", modelName: "m")
        sm.receiveFirstAnswerToken()
        sm.appendAnswerDelta("Your post (https://mine.example/post) and [made up](https://other.example/zzz).")
        sm.recordToolEvidence(AskToolEvidence(seenURLs: ["apnews.com/article/chips"]))
        XCTAssertNotNil(sm.removeUnsourcedLinks())
        XCTAssertEqual(sm.turns[0].response, "Your post (https://mine.example/post) and made up.")
    }

    func testEarlierSourcesLeaveOutTheCurrentTurn() {
        var sm = conversation(firstAnswer: "Answer one.")
        sm.recordToolEvidence(AskToolEvidence(
            sources: [AskSource(url: "https://a.com/1", title: "One", kind: .page)], seenURLs: ["a.com/1"]
        ))
        sm.finishStream()
        XCTAssertEqual(sm.earlierSources(), [])

        sm.sendTurn(prompt: "Was that true?", raw: "was that true", attachments: [], wasEnhanced: false,
                    serverName: "Mac", modelName: "m")
        XCTAssertEqual(sm.earlierSources().count, 1)
        XCTAssertEqual(sm.earlierSources()[0].map(\.url), ["https://a.com/1"])
        // A later turn that calls no tool is still checked against what earlier turns read.
        sm.appendAnswerDelta("Yes: [one](https://a.com/1), [two](https://a.com/invented).")
        XCTAssertEqual(sm.removeUnsourcedLinks(), AskGrounding.removedLinksNote(1))
        XCTAssertEqual(sm.turns[1].response, "Yes: [one](https://a.com/1), two.")
    }

    func testLookupTemperatureReachesTheRequest() throws {
        func body(_ temperature: Double?) throws -> [String: Any] {
            let data = try AskLLMClient.chatPayload(
                model: "m", messages: [AskChatMessage(role: .user, text: "Hi")], thinking: .low,
                includeThinkingFields: true, temperature: temperature
            )
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        XCTAssertEqual(try body(AskGrounding.lookupTemperature)["temperature"] as? Double, 0.3)
        XCTAssertNil(try body(nil)["temperature"])
    }

    // MARK: - Prompt text

    func testRulesSayWhatTheConversationReviewFoundMissing() {
        let rules = AskGrounding.accuracyRules
        XCTAssertTrue(rules.contains("only if it appears in a tool result"))
        XCTAssertTrue(rules.contains("A search snippet or headline is not the article"))
        XCTAssertTrue(rules.contains("Never build, shorten or guess an address"))
        XCTAssertTrue(rules.contains("never from memory"))
        XCTAssertFalse(AskGrounding.finalRoundNudge.contains("gathered enough"))
        XCTAssertTrue(AskGrounding.finalRoundNudge.contains("could not find or verify"))
    }
}
