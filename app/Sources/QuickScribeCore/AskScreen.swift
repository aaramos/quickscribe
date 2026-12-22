import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// What goes with a picture of the screen, kept only in memory with its chat.
public struct AskScreenInfo: Equatable, Sendable {
    /// The words in the picture, read on this Mac. Models without vision get these instead.
    /// Nil while they are still being read: the first time takes macOS a while.
    public let text: String?
    /// A small copy to show, so the full picture isn't decoded on every redraw.
    public let thumbnail: Data
    /// The screens after the first, when a window was scrolled.
    public let more: [Data]

    public init(text: String?, thumbnail: Data, more: [Data] = []) {
        self.more = more
        self.text = text
        self.thumbnail = thumbnail
    }
}

public enum AskScreen {
    /// Long enough for a full screen of small text, short enough for a small model.
    static let maxTextCharacters = 16_000
    /// What fits Apple's model with room for a chat and an answer.
    static let maxAppleTextCharacters = 8_000
    /// Twenty full screens of words.
    static let maxScrolledTextCharacters = 60_000
    /// A model takes seconds over each picture, and the words cover the rest.
    static let maxScrolledPictures = 8
    static let maxScrolledPixels = 1_280
    public static let appleCutNote = "That was too long for Apple's model, so it got only the parts that best match your question. A larger model can take it all."
    /// Vision models scale larger pictures down themselves.
    static let maxPixels = 2_048
    public static let textOnlyNote = "This model can't see pictures, so it got only the words on screen."

    /// Turns a picture of the screen into an attachment. Nothing is written to disk.
    public static func attachment(_ image: CGImage, more: [Data] = [], name: String, existingValidCount: Int) async -> AskAttachment {
        let pixels = more.isEmpty ? maxPixels : maxScrolledPixels
        let picture = jpeg(image, maxPixels: pixels, quality: 0.9)
        let thumbnail = jpeg(image, maxPixels: 360, quality: 0.8)
        guard let picture, let thumbnail else {
            return AskAttachment(filename: name, byteCount: 0, payload: .rejected(reason: "The picture could not be read"))
        }
        let base = AskAttachment.fromImageData(picture, filename: name, mimeType: "image/jpeg", existingValidCount: existingValidCount)
        return AskAttachment(filename: name, byteCount: base.byteCount, payload: base.payload,
                             screen: AskScreenInfo(text: nil, thumbnail: thumbnail, more: more.prefix(maxScrolledPictures - 1).compactMap {
                                 decode($0).flatMap { jpeg($0, maxPixels: pixels, quality: 0.85) }
                             }))
    }

    /// The words of a window that was scrolled, joined without repeats.
    public static func readText(_ image: CGImage, more: [Data]) async -> String {
        guard !more.isEmpty else { return await readText(image) }
        var screens = [await readLines(image)]
        for data in more {
            guard !Task.isCancelled, let next = decode(data) else { break }
            screens.append(await readLines(next))
        }
        return cut(ScreenWords.join(screens), to: maxScrolledTextCharacters)
    }

    static func decode(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    private static func cut(_ text: String, to limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "\n[The rest was cut.]" : text
    }

    public static func readText(_ image: CGImage) async -> String {
        cut(await readLines(image).map(\.text).joined(separator: "\n"), to: maxTextCharacters)
    }

    static func readLines(_ image: CGImage) async -> [ScreenLine] {
        // Clear areas count as black, which hides dark words on them.
        guard let image = flat(image, maxPixels: max(image.width, image.height)) else { return [] }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        guard let found = try? await request.perform(on: image) else { return [] }
        return found.compactMap { line in
            guard let text = line.topCandidates(1).first?.string else { return nil }
            let box = line.boundingBox.cgRect
            return ScreenLine(text: text, x: box.minX, y: 1 - box.midY)
        }
    }

    /// Apple's model sees pictures but makes up small print, so it gets the words too.
    /// Checked on a busy screen: wrong on every question from the picture, right with the words.
    public static func withWordsForApple(_ messages: [AskChatMessage]) -> [AskChatMessage] {
        // One picture is enough for it: the words are what it answers from.
        let question = messages.last { $0.role == .user }?.text ?? ""
        return withWords(messages, { text in
            guard text.count > maxAppleTextCharacters else { return text }
            return "(Only parts of it are here. \(Passages.gap) marks what was left out.)\n"
                + Passages.pick(text, for: question, limit: maxAppleTextCharacters)
        }) { _ in true }
    }

    /// Scrolled windows go with their words, which cover the screens left out as pictures.
    public static func withWordsForScrolled(_ messages: [AskChatMessage]) -> [AskChatMessage] {
        withWords(messages, { $0 }) { !$0.more.isEmpty }
    }

    public static func isCutForApple(_ item: AskAttachment) -> Bool { (item.screen?.text ?? "").count > maxAppleTextCharacters }

    private static func withWords(_ messages: [AskChatMessage], _ fit: (String) -> String, where wanted: (AskScreenInfo) -> Bool) -> [AskChatMessage] {
        replacing(messages) { item in
            if let screen = item.screen, !wanted(screen) { return [item] }
            guard item.isImage, let text = item.screen?.text, !text.isEmpty else { return [item] }
            let words = "(Words read from this picture. Trust them over the picture for names, numbers and quotes.)\n"
                + fit(text)
            return [item, AskAttachment(filename: item.filename, byteCount: words.utf8.count, payload: .text(content: words))]
        }
    }

    private static func replacing(_ messages: [AskChatMessage], _ change: (AskAttachment) -> [AskAttachment]) -> [AskChatMessage] {
        messages.map { message in
            guard message.attachments.contains(where: { $0.screen != nil }) else { return message }
            return AskChatMessage(role: message.role, text: message.text, attachments: message.attachments.flatMap(change),
                                  toolCalls: message.toolCalls, toolCallID: message.toolCallID, toolName: message.toolName)
        }
    }

    /// The picture on white, no longer than `maxPixels` on its long side.
    static func flat(_ image: CGImage, maxPixels: Int) -> CGImage? {
        let scale = min(1, Double(maxPixels) / Double(max(image.width, image.height, 1)))
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    static func jpeg(_ image: CGImage, maxPixels: Int, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let small = flat(image, maxPixels: maxPixels),
              let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, small, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }

    /// For a model without vision: screen pictures become their words. Other pictures are left alone.
    public static func wordsOnly(_ messages: [AskChatMessage]) -> [AskChatMessage] {
        replacing(messages) { [$0.asWords] }
    }
}

extension AskAttachment {
    var asWords: AskAttachment {
        guard isImage, let screen else { return self }
        let text = screen.text ?? ""
        let words = text.isEmpty
            ? "(A picture of the screen with no readable words.)"
            : "(Words read from a picture of the screen. The layout, photos and charts are missing.)\n" + text
        return AskAttachment(id: id, filename: filename, byteCount: words.utf8.count, payload: .text(content: words))
    }

    /// Whether a model without vision has nothing to go on. Not known until the words are read.
    public var needsVision: Bool { isImage && (screen == nil || screen?.text == "") }

    public func withWords(_ text: String) -> AskAttachment {
        guard let screen else { return self }
        return AskAttachment(id: id, filename: filename, byteCount: byteCount, payload: payload,
                             screen: AskScreenInfo(text: text, thumbnail: screen.thumbnail, more: screen.more))
    }
}

extension AskServerProfile {
    /// True only when questions never leave this computer. A Tailscale or home network
    /// address is another machine, even though the app calls it local elsewhere.
    public var isThisMac: Bool {
        if isApple { return true }
        let host = EndpointSettings(address: address).hostName.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return host == "localhost" || host == "::1" || EndpointSettings.ipv4Octets(host)?.first == 127
    }
}
