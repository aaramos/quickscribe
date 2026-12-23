import XCTest
@testable import QuickScribeCore

final class MarkdownBlockParserTests: XCTestCase {
    func testParsesProseAndClosedCodeBlockWithoutFences() {
        let md = """
        Here is your script:

        ```zsh
        #!/bin/zsh
        echo "hi"
        ```

        Done.
        """
        let blocks = MarkdownBlockParser.parse(md)
        XCTAssertEqual(blocks, [
            .prose("Here is your script:"),
            .codeBlock(language: "zsh", code: "#!/bin/zsh\necho \"hi\"", isClosed: true),
            .prose("Done."),
        ])
    }

    func testParsesStreamingUnclosedCodeBlock() {
        let md = "Working:\n```swift\nlet x = 1"
        let blocks = MarkdownBlockParser.parse(md)
        XCTAssertEqual(blocks, [
            .prose("Working:"),
            .codeBlock(language: "swift", code: "let x = 1", isClosed: false),
        ])
    }

    func testParsesGFMTableWithAlignments() {
        let md = """
        Comparison:

        | Mode | Speed | Score |
        | :--- | :---: | ---: |
        | Quick Ask | Fast | 98 |
        | Review Ask | Editable | 95 |
        """
        let blocks = MarkdownBlockParser.parse(md)
        XCTAssertEqual(blocks, [
            .prose("Comparison:"),
            .table(
                headers: ["Mode", "Speed", "Score"],
                alignments: [.leading, .center, .trailing],
                rows: [["Quick Ask", "Fast", "98"], ["Review Ask", "Editable", "95"]]
            ),
        ])
    }

    func testParsesTableWithShortSeparatorsEscapedPipesAndBacktickPipes() {
        let md = """
        | Key | Pattern | Note |
        |-|-|-|
        | OR | `a|b` | escaped \\| pipe |
        | Short | x |
        """
        let blocks = MarkdownBlockParser.parse(md)
        XCTAssertEqual(blocks, [
            .table(
                headers: ["Key", "Pattern", "Note"],
                alignments: [.leading, .leading, .leading],
                rows: [
                    ["OR", "`a|b`", "escaped | pipe"],
                    ["Short", "x", ""],
                ]
            ),
        ])
    }

    func testParsesBlockquotesAndThematicBreaks() {
        let md = """
        Intro line.

        > First quoted line
        > Second quoted line

        ---

        After rule.
        """
        let blocks = MarkdownBlockParser.parse(md)
        XCTAssertEqual(blocks, [
            .prose("Intro line."),
            .blockquote("First quoted line\nSecond quoted line"),
            .thematicBreak,
            .prose("After rule."),
        ])
    }

    func testVisibleTextAndTableTSV() {
        let headers = ["#", "Model", "Note"]
        let rows = [
            ["**1**", "**[FLUX.2 Klein 4B](https://bfl.ai/models/flux-2-klein)** — Jan. 2026", "Uses `BF16` weights"],
        ]
        XCTAssertEqual(
            MarkdownBlockParser.visibleText("**[FLUX.2 Klein 4B](https://bfl.ai/models/flux-2-klein)** — Jan. 2026"),
            "FLUX.2 Klein 4B — Jan. 2026"
        )
        XCTAssertEqual(
            MarkdownBlockParser.tableTSV(headers: headers, rows: rows),
            "#\tModel\tNote\n1\tFLUX.2 Klein 4B — Jan. 2026\tUses BF16 weights"
        )
    }

    func testSanitizeStreamingInlineClosesDanglingTokens() {
        XCTAssertEqual(
            MarkdownBlockParser.sanitizeStreamingInline("Checking **[FLUX.2](https://bfl.ai/mod"),
            "Checking **FLUX.2**"
        )
        XCTAssertEqual(
            MarkdownBlockParser.sanitizeStreamingInline("Run `swift test"),
            "Run `swift test`"
        )
        XCTAssertEqual(
            MarkdownBlockParser.sanitizeStreamingInline("Already **bold** and `code`"),
            "Already **bold** and `code`"
        )
    }

    func testToolActivitySummaryDeduplicatesAndCounts() {
        let activities = [
            AskToolActivity(toolName: "web_crawl", displayLabel: "Crawling: huggingface.co", isRunning: false, isError: true),
            AskToolActivity(toolName: "web_crawl", displayLabel: "Crawling: huggingface.co", isRunning: false, isError: true),
            AskToolActivity(toolName: "web_scrape", displayLabel: "Reading: huggingface.co", isRunning: false, isError: false),
            AskToolActivity(toolName: "web_scrape", displayLabel: "Reading: huggingface.co", isRunning: false, isError: false),
            AskToolActivity(toolName: "web_search", displayLabel: "Searching: \"FLUX.2\"", isRunning: false, isError: false),
        ]
        let summary = AskToolActivitySummary(activities: activities)
        XCTAssertEqual(summary.totalCount, 5)
        XCTAssertEqual(summary.runningCount, 0)
        XCTAssertEqual(summary.succeededCount, 3)
        XCTAssertEqual(summary.failedCount, 2)
        XCTAssertEqual(summary.collapsedHeadline, "Used 3 web sources")
        XCTAssertEqual(summary.groups.count, 3)
        XCTAssertEqual(summary.groups[0].count, 2)
        XCTAssertEqual(summary.groups[0].isError, true)
        XCTAssertEqual(summary.groups[1].count, 2)
        XCTAssertEqual(summary.groups[2].count, 1)
    }

    func testToolActivitySummaryRunningHeadline() {
        let activities = [
            AskToolActivity(toolName: "web_search", displayLabel: "Searching: \"models\"", isRunning: false, isError: false),
            AskToolActivity(toolName: "web_scrape", displayLabel: "Reading: huggingface.co", isRunning: true, isError: false),
        ]
        let summary = AskToolActivitySummary(activities: activities)
        XCTAssertEqual(summary.runningCount, 1)
        XCTAssertEqual(summary.collapsedHeadline, "Reading: huggingface.co · 1 of 2")
    }
}
