import Foundation

// Pictures, video and audio in an Ask answer. The model shows one by putting its address on
// a line of its own; the answer view draws it there. This file decides what a line is and
// how it may be loaded. Nothing here touches the network.

public enum AskMediaKind: String, Equatable, Sendable {
    case image
    /// A video file a player can open directly.
    case video
    case audio
    /// A video on a site that only plays inside its own web player.
    case youtube
    case vimeo
}

public struct AskMediaItem: Equatable, Sendable, Identifiable {
    public var kind: AskMediaKind
    /// The address as the answer gave it.
    public var url: String
    /// What the answer called it: a picture's description or a link's words. May be empty.
    public var title: String

    public var id: String { kind.rawValue + "|" + url }

    public init(kind: AskMediaKind, url: String, title: String = "") {
        self.kind = kind
        self.url = url
        self.title = title
    }

    public var host: String {
        guard let host = URLComponents(string: url)?.host else { return "" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The page of the site's own player, for a video that only plays there.
    public var embedURL: URL? {
        guard let id = AskMedia.embedID(for: self) else { return nil }
        switch kind {
        case .youtube: return URL(string: "https://www.youtube-nocookie.com/embed/\(id)?autoplay=1&playsinline=1")
        // No autoplay: Vimeo's player refuses to start by itself in an embedded view, and
        // shows an error in place of the video. The person presses its own play button.
        case .vimeo: return URL(string: "https://player.vimeo.com/video/\(id)?dnt=1")
        default: return nil
        }
    }
}

public enum AskMedia {
    /// Added to the system prompt, so the model knows the answer window can show these.
    public static let guidance = """
    ## Pictures, video and audio
    The answer window can show a picture and play video or audio. To show one, put it on a line of its own: a picture as ![short description](address), a video or audio file or a YouTube or Vimeo page as [title](address). Use only an address a tool result gave you or the person gave you, copied exactly. Never make one up, and never guess at an address from a pattern. Show one only when it helps the answer, and say in words what it is, since it may fail to load.
    """

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "tif", "avif"]
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "m3u8"]
    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "caf"]

    /// What kind of media an address is, judged from the address alone, or nil for an
    /// ordinary page. Only http and https addresses count.
    public static func kind(ofAddress address: String) -> AskMediaKind? {
        guard let parts = URLComponents(string: address),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let rawHost = parts.host?.lowercased(), !rawHost.isEmpty else { return nil }
        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        let path = parts.path

        if host == "youtu.be" || host == "youtube.com" || host == "m.youtube.com" || host == "youtube-nocookie.com" {
            return youtubeID(host: host, path: path, query: parts.queryItems) == nil ? nil : .youtube
        }
        if host == "vimeo.com" || host == "player.vimeo.com" {
            return vimeoID(path: path) == nil ? nil : .vimeo
        }

        let ext = (path as NSString).pathExtension.lowercased()
        if imageExtensions.contains(ext) { return .image }
        if videoExtensions.contains(ext) { return .video }
        if audioExtensions.contains(ext) { return .audio }
        return nil
    }

    static func embedID(for item: AskMediaItem) -> String? {
        guard let parts = URLComponents(string: item.url), let rawHost = parts.host?.lowercased() else { return nil }
        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        switch item.kind {
        case .youtube: return youtubeID(host: host, path: parts.path, query: parts.queryItems)
        case .vimeo: return vimeoID(path: parts.path)
        default: return nil
        }
    }

    private static func youtubeID(host: String, path: String, query: [URLQueryItem]?) -> String? {
        let pieces = path.split(separator: "/").map(String.init)
        var candidate: String?
        if host == "youtu.be" {
            candidate = pieces.first
        } else if pieces.first == "watch" {
            candidate = query?.first { $0.name == "v" }?.value
        } else if let first = pieces.first, ["embed", "shorts", "live", "v"].contains(first), pieces.count >= 2 {
            candidate = pieces[1]
        }
        guard let id = candidate, (6...20).contains(id.count),
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return id
    }

    private static func vimeoID(path: String) -> String? {
        let pieces = path.split(separator: "/").map(String.init)
        let candidate = pieces.first == "video" ? pieces.dropFirst().first : pieces.first
        guard let id = candidate, (4...14).contains(id.count), id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return id
    }

    // MARK: - Finding media lines in an answer

    private static let address = #"(https?://(?:[^\s"'<>\\()\[\]`]|\([^\s"'<>\\()]*\))+)"#
    private static let imageRegex = try! NSRegularExpression(pattern: #"!\[([^\]\n]*)\]\(\s*<?"# + address + #">?(?:\s+"[^"\n]*")?\s*\)"#)
    private static let linkOnlyRegex = try! NSRegularExpression(
        pattern: #"^\[([^\]\n]*)\]\(\s*<?"# + address + #">?(?:\s+"[^"\n]*")?\s*\)$"#)
    private static let bareOnlyRegex = try! NSRegularExpression(pattern: "^<?" + address + ">?$")
    private static let listMarkerRegex = try! NSRegularExpression(pattern: #"^(?:[-*+]|\d{1,3}[.)])\s+"#)

    /// The media a line shows, when the line is nothing but media: one or more pictures, or
    /// one link or bare address to a video or audio. A list marker in front is allowed, so a
    /// list of clips still plays. A line with other words in it is prose and returns nil.
    public static func items(onLine line: String) -> [AskMediaItem]? {
        var text = line.trimmingCharacters(in: .whitespaces)
        guard text.contains("http") else { return nil }
        let whole = NSRange(location: 0, length: (text as NSString).length)
        if let marker = listMarkerRegex.firstMatch(in: text, range: whole) {
            text = (text as NSString).substring(from: NSMaxRange(marker.range)).trimmingCharacters(in: .whitespaces)
        }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)

        // Pictures: the whole line is picture marks, with only spaces between them.
        let pictures = imageRegex.matches(in: text, range: range)
        if !pictures.isEmpty {
            var cursor = 0
            var found: [AskMediaItem] = []
            for match in pictures {
                let gap = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                guard gap.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                cursor = NSMaxRange(match.range)
                let url = ns.substring(with: match.range(at: 2))
                // A picture mark shows a picture whatever its address ends in; a video or
                // audio address written as one plays as what it is.
                let kind = kind(ofAddress: url).flatMap { $0 == .image ? nil : $0 } ?? .image
                found.append(AskMediaItem(kind: kind, url: url, title: ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)))
            }
            guard ns.substring(from: cursor).trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return found
        }

        if let match = linkOnlyRegex.firstMatch(in: text, range: range) {
            let url = ns.substring(with: match.range(at: 2))
            guard let kind = kind(ofAddress: url) else { return nil }
            return [AskMediaItem(kind: kind, url: url, title: ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces))]
        }
        if let match = bareOnlyRegex.firstMatch(in: text, range: range) {
            let url = ns.substring(with: match.range(at: 1))
            guard let kind = kind(ofAddress: url) else { return nil }
            return [AskMediaItem(kind: kind, url: url)]
        }
        return nil
    }

    /// A picture mark inside a sentence cannot be drawn there, so it becomes an ordinary link.
    public static func inlinePicturesAsLinks(_ text: String) -> String {
        guard text.contains("![") else { return text }
        let ns = text as NSString
        var out = ""
        var cursor = 0
        for match in imageRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            cursor = NSMaxRange(match.range)
            let label = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            out += "[\(label.isEmpty ? "picture" : label)](\(ns.substring(with: match.range(at: 2))))"
        }
        return out + ns.substring(from: cursor)
    }

    // MARK: - Whether to load without being asked

    public enum Loading: Equatable, Sendable {
        /// Fetch as the answer appears.
        case automatic
        /// Show a button; fetch only when the person presses it.
        case onRequest
        /// Show a button that also says no tool or person supplied this address.
        case onRequestUnsourced
    }

    /// A picture from an address a tool returned or the person gave loads by itself. Video and
    /// audio wait for a press, and so does anything from an address nobody supplied, since the
    /// model may have made it up and loading it tells that site this Mac asked.
    public static func loading(for item: AskMediaItem, isSourced: Bool) -> Loading {
        guard isSourced else { return .onRequestUnsourced }
        return item.kind == .image ? .automatic : .onRequest
    }

    /// Whether an address is one of `allowed` (normalized addresses tools returned or the
    /// person gave). Unlike a link in the text, a site's front page being read does not
    /// vouch for a file on it.
    public static func isSourced(_ address: String, allowed: Set<String>) -> Bool {
        allowed.contains(AskGrounding.normalize(address))
    }
}
