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

    func testParsesGFMTable() {
        let md = """
        Comparison:

        | Mode | Speed |
        | --- | --- |
        | Quick Ask | Fast |
        | Review Ask | Editable |
        """
        let blocks = MarkdownBlockParser.parse(md)
        XCTAssertEqual(blocks, [
            .prose("Comparison:"),
            .table(headers: ["Mode", "Speed"], rows: [["Quick Ask", "Fast"], ["Review Ask", "Editable"]]),
        ])
    }
}
