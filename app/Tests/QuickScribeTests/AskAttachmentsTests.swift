import XCTest
@testable import QuickScribeCore

final class AskAttachmentsTests: XCTestCase {
    private func tempFile(name: String, data: Data) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func testAcceptsSupportedImageAndTextFiles() throws {
        let pngURL = try tempFile(name: "error-dialog.png", data: Data([0x89, 0x50, 0x4E, 0x47]))
        let mdURL = try tempFile(name: "notes.md", data: Data("# Hello".utf8))
        let img = AskAttachment.fromFile(url: pngURL)
        let doc = AskAttachment.fromFile(url: mdURL)

        XCTAssertTrue(img.isImage)
        XCTAssertFalse(img.isRejected)
        XCTAssertTrue(doc.isText)
        XCTAssertFalse(doc.isRejected)
        XCTAssertEqual(AskAttachment.filenameSummary(for: [img, doc]), "error-dialog.png (image), notes.md (text)")
    }

    func testRejectsPDFOverSizeAndMaxCount() throws {
        let pdfURL = try tempFile(name: "spec.pdf", data: Data("%PDF".utf8))
        let pdf = AskAttachment.fromFile(url: pdfURL)
        XCTAssertTrue(pdf.isRejected)
        XCTAssertEqual(pdf.rejectionReason, "Not supported yet")

        let bigImage = AskAttachment.fromImageData(Data(count: AskAttachment.maxImageBytes + 1))
        XCTAssertTrue(bigImage.isRejected)
        XCTAssertEqual(bigImage.rejectionReason, "Over 10 MB image limit")

        let bigTextURL = try tempFile(name: "huge.log", data: Data(repeating: 65, count: AskAttachment.maxTextBytes + 1))
        let bigText = AskAttachment.fromFile(url: bigTextURL)
        XCTAssertTrue(bigText.isRejected)
        XCTAssertEqual(bigText.rejectionReason, "Over 200 KB text limit")

        let eleventh = AskAttachment.fromImageData(Data([1, 2, 3]), existingValidCount: 10)
        XCTAssertTrue(eleventh.isRejected)
        XCTAssertEqual(eleventh.rejectionReason, "Maximum 10 attachments per message")
    }

    func testBuildUserContentTextOnlyVsMultimodal() {
        let textFile = AskAttachment(filename: "build.log", byteCount: 10, payload: .text(content: "error line 1"))
        let textOnly = AskAttachment.buildUserContent(prompt: "Explain", attachments: [textFile])
        guard let str = textOnly as? String else { return XCTFail("text-only should stay a plain String") }
        XCTAssertTrue(str.contains("Explain"))
        XCTAssertTrue(str.contains("File: build.log"))
        XCTAssertTrue(str.contains("error line 1"))

        let imgFile = AskAttachment(filename: "shot.png", byteCount: 4, payload: .image(mimeType: "image/png", data: Data([1, 2, 3, 4])))
        let multimodal = AskAttachment.buildUserContent(prompt: "What is this?", attachments: [textFile, imgFile])
        guard let parts = multimodal as? [[String: Any]] else { return XCTFail("images require multimodal content array") }
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts[0]["type"] as? String, "text")
        XCTAssertEqual(parts[1]["type"] as? String, "image_url")
        let urlObj = parts[1]["image_url"] as? [String: String]
        XCTAssertTrue(urlObj?["url"]?.hasPrefix("data:image/png;base64,") ?? false)
    }

    func testAutoVisionDetectionAndManualOverride() {
        let vlm = ModelEntry(id: "qwen-vl", modelType: "vlm")
        let llm = ModelEntry(id: "qwen-text", modelType: "llm")
        let unknown = ModelEntry(id: "custom-model", modelType: nil)

        XCTAssertTrue(vlm.isVisionCapable())
        XCTAssertFalse(llm.isVisionCapable())
        XCTAssertFalse(unknown.isVisionCapable())
        XCTAssertTrue(unknown.isVisionCapable(override: true))
        XCTAssertFalse(vlm.isVisionCapable(override: false))
    }
}
