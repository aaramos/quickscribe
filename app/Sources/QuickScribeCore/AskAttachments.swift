import Foundation

/// Validated image/text attachments for Ask mode and OpenAI multimodal payload builder.
public struct AskAttachment: Identifiable, Equatable, Sendable {
    public enum Payload: Equatable, Sendable {
        case image(mimeType: String, data: Data)
        case text(content: String)
        case rejected(reason: String)
    }

    public static let maxAttachments = 10
    public static let maxImageBytes = 10 * 1024 * 1024
    public static let maxTextBytes = 200 * 1024

    public static let imageExtensions: [String: String] = [
        "png": "image/png",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "gif": "image/gif",
        "webp": "image/webp",
    ]

    public static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "csv", "json", "yaml", "yml", "xml",
        "html", "htm", "css", "js", "mjs", "cjs", "ts", "tsx", "jsx",
        "py", "swift", "rb", "go", "rs", "java", "kt", "kts",
        "c", "h", "cpp", "cc", "cxx", "hpp",
        "sh", "zsh", "bash", "sql", "toml", "ini", "cfg", "log",
        "diff", "patch", "env", "gitignore",
    ]

    public let id: UUID
    public let filename: String
    public let byteCount: Int
    public let payload: Payload
    /// Set when this is a picture of the screen.
    public let screen: AskScreenInfo?

    public init(id: UUID = UUID(), filename: String, byteCount: Int, payload: Payload, screen: AskScreenInfo? = nil) {
        self.id = id
        self.filename = filename
        self.byteCount = byteCount
        self.payload = payload
        self.screen = screen
    }

    public var isImage: Bool {
        if case .image = payload { return true }
        return false
    }

    public var isText: Bool {
        if case .text = payload { return true }
        return false
    }

    public var isRejected: Bool {
        if case .rejected = payload { return true }
        return false
    }

    public var rejectionReason: String? {
        if case .rejected(let reason) = payload { return reason }
        return nil
    }

    public var formattedSize: String {
        if byteCount < 1024 { return "\(byteCount) B" }
        if byteCount < 1024 * 1024 { return "\(max(1, byteCount / 1024)) KB" }
        return String(format: "%.1f MB", Double(byteCount) / (1024.0 * 1024.0))
    }

    public static func fromFile(url: URL, existingValidCount: Int = 0) -> AskAttachment {
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        guard existingValidCount < maxAttachments else {
            return AskAttachment(filename: name, byteCount: 0, payload: .rejected(reason: "Maximum 10 attachments per message"))
        }
        guard let data = try? Data(contentsOf: url) else {
            return AskAttachment(filename: name, byteCount: 0, payload: .rejected(reason: "Could not read file"))
        }
        if let mime = imageExtensions[ext] {
            if data.count > maxImageBytes {
                return AskAttachment(filename: name, byteCount: data.count, payload: .rejected(reason: "Over 10 MB image limit"))
            }
            return AskAttachment(filename: name, byteCount: data.count, payload: .image(mimeType: mime, data: data))
        }
        if textExtensions.contains(ext) {
            if data.count > maxTextBytes {
                return AskAttachment(filename: name, byteCount: data.count, payload: .rejected(reason: "Over 200 KB text limit"))
            }
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                return AskAttachment(filename: name, byteCount: data.count, payload: .rejected(reason: "Not readable as text"))
            }
            return AskAttachment(filename: name, byteCount: data.count, payload: .text(content: text))
        }
        return AskAttachment(filename: name, byteCount: data.count, payload: .rejected(reason: "Not supported yet"))
    }

    public static func fromImageData(_ data: Data, filename: String = "screenshot.png", mimeType: String = "image/png", existingValidCount: Int = 0) -> AskAttachment {
        guard existingValidCount < maxAttachments else {
            return AskAttachment(filename: filename, byteCount: data.count, payload: .rejected(reason: "Maximum 10 attachments per message"))
        }
        if data.count > maxImageBytes {
            return AskAttachment(filename: filename, byteCount: data.count, payload: .rejected(reason: "Over 10 MB image limit"))
        }
        return AskAttachment(filename: filename, byteCount: data.count, payload: .image(mimeType: mimeType, data: data))
    }

    /// Appends valid text files as labeled fenced blocks; returns a String when no valid images exist,
    /// or an OpenAI multimodal content array when at least one valid image is present.
    public static func buildUserContent(prompt: String, attachments: [AskAttachment]) -> Any {
        var imageParts: [[String: Any]] = []
        for item in attachments {
            guard case .image(let mimeType, let first) = item.payload else { continue }
            for data in [first] + (item.screen?.more ?? []) {
                imageParts.append([
                    "type": "image_url",
                    "image_url": ["url": "data:\(mimeType);base64,\(data.base64EncodedString())"],
                ])
            }
        }

        let combinedText = textContent(prompt: prompt, attachments: attachments)
        if imageParts.isEmpty { return combinedText }

        var parts: [[String: Any]] = []
        if !combinedText.isEmpty {
            parts.append(["type": "text", "text": combinedText])
        }
        parts.append(contentsOf: imageParts)
        return parts
    }

    /// The prompt followed by every text attachment in a fenced block.
    static func textContent(prompt: String, attachments: [AskAttachment]) -> String {
        var sections = prompt.isEmpty ? [] : [prompt]
        for item in attachments {
            guard case .text(let content) = item.payload else { continue }
            let lang = (item.filename as NSString).pathExtension.lowercased()
            let fence = content.contains("```") ? "````" : "```"
            sections.append("File: \(item.filename)\n\(fence)\(lang)\n\(content)\n\(fence)")
        }
        return sections.joined(separator: "\n\n")
    }

    /// Short filename-only metadata passed to the polisher so phrasing like "explain this error"
    /// stays accurate without exposing file contents.
    public static func filenameSummary(for attachments: [AskAttachment]) -> String? {
        let valid = attachments.filter { !$0.isRejected }
        guard !valid.isEmpty else { return nil }
        let items = valid.map { item -> String in
            let kind = item.isImage ? "image" : "text"
            return "\(item.filename) (\(kind))"
        }
        return items.joined(separator: ", ")
    }
}
