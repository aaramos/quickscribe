import Foundation

/// One page or search result a tool handed back during an Ask turn.
public struct AskSource: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        /// The page itself was read.
        case page
        /// Only a search result (title and snippet) was seen.
        case result
    }

    public var url: String
    public var title: String
    public var excerpt: String
    public var published: String?
    public var kind: Kind

    public init(url: String, title: String = "", excerpt: String = "", published: String? = nil, kind: Kind) {
        self.url = url
        self.title = title
        self.excerpt = excerpt
        self.published = published
        self.kind = kind
    }
}

/// What one tool result contributes: sources worth remembering, and every address it showed.
public struct AskToolEvidence: Equatable, Sendable {
    public var sources: [AskSource]
    /// Normalized (see `AskGrounding.normalize`).
    public var seenURLs: Set<String>

    public init(sources: [AskSource] = [], seenURLs: Set<String> = []) {
        self.sources = sources
        self.seenURLs = seenURLs
    }

    public var isEmpty: Bool { sources.isEmpty && seenURLs.isEmpty }
}

/// Keeps Ask's answers tied to what its tools returned: the rules the model is given,
/// the list of sources carried from turn to turn, and the check that removes links
/// no tool ever showed.
public enum AskGrounding {
    // MARK: - Prompt text

    /// Said whenever any tool is on.
    public static let toolGuidance = """
    You have tools available (such as current time, user location, weather, and web search/scrape when enabled). Use them whenever live facts, local weather, forecasts, alerts, times, or source links are needed.
    """

    /// Said when a tool can look things up, or when earlier turns did.
    public static let accuracyRules = """
    Accuracy rules for anything you look up:
    - State a number, score, price, date, quote, or who said or decided something only if it appears in a tool result or in the sources listed below. If it is not there, say you could not find it. Never fill a gap from memory or by guessing.
    - A search snippet or headline is not the article. Before reporting what someone said, decided or did, read the page with the scrape tool. If you could not read it, say the detail comes from a headline only.
    - Link only to addresses copied exactly from a tool result. Never build, shorten or guess an address. With no address for a claim, name the outlet without a link. Links that no tool returned are removed from your answer.
    - Put quotation marks only around words copied exactly from a tool result.
    - For events that may still be going on (a game in progress, a casualty count, a vote), give the time of the report instead of a final outcome.
    - What you know without looking it up may be used, but say it is from memory when it sits beside looked-up facts.
    - When asked to check an earlier answer, check each claim against the sources or by reading pages again, never from memory, and say which claims no source supports.
    """

    /// Added on the last round, when no more tool calls are allowed.
    public static let finalRoundNudge = """
    Tool calling is now finished: do not output any <tool_call> tags or request further tools. Write the final answer now from what the tools returned. Leave out anything the results do not support, and say briefly what you could not find or verify.
    """

    public static let fallbackSynthesisRequest = """
    Please write your final answer in plain Markdown using only the information gathered above. Say briefly what you could not find or verify.
    """

    /// Sampling temperature for turns that can look things up.
    public static let lookupTemperature = 0.3

    public static func removedLinksNote(_ count: Int) -> String {
        count == 1
            ? "1 link was removed: no page or search result read for this chat contained it."
            : "\(count) links were removed: no page or search result read for this chat contained them."
    }

    // MARK: - Addresses

    /// An http(s) address, allowing one level of brackets inside it (as in Wikipedia titles).
    private static let urlCore = #"https?://(?:[^\s"'<>\\()\[\]`]|\([^\s"'<>\\()]*\))+"#

    private static let urlRegex = try! NSRegularExpression(pattern: urlCore, options: [.caseInsensitive])

    /// Inline code, a Markdown link or picture, an address in angle brackets, or a bare address.
    private static let linkRegex = try! NSRegularExpression(
        pattern: "(`[^`\\n]*`)"
            + #"|(!?)\[((?:[^\[\]]|\[[^\[\]]*\])*)\]\(\s*<?("# + urlCore + #")>?(?:\s+"[^"]*")?\s*\)"#
            + "|<(" + urlCore + ")>"
            + "|(" + urlCore + ")",
        options: [.caseInsensitive]
    )

    /// The form two addresses are compared in: no scheme, no "www.", no fragment,
    /// no trailing slash or sentence punctuation, host in lower case.
    public static func normalize(_ url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = s.last {
            if ".,;:!?'\"*".contains(last) {
                s.removeLast()
            } else if last == ")", s.filter({ $0 == "(" }).count < s.filter({ $0 == ")" }).count {
                s.removeLast()
            } else {
                break
            }
        }
        if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
        for scheme in ["https://", "http://"] where s.lowercased().hasPrefix(scheme) {
            s = String(s.dropFirst(scheme.count))
            break
        }
        let hostEnd = s.firstIndex(where: { $0 == "/" || $0 == "?" }) ?? s.endIndex
        var host = s[..<hostEnd].lowercased()
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        var rest = String(s[hostEnd...])
        while rest.hasSuffix("/") { rest.removeLast() }
        return host + rest
    }

    private static func host(ofNormalized url: String) -> String {
        String(url[..<(url.firstIndex(where: { $0 == "/" || $0 == "?" }) ?? url.endIndex)])
    }

    /// Every address in a piece of text, normalized.
    public static func urls(in text: String) -> Set<String> {
        let cleaned = text.replacingOccurrences(of: "\\/", with: "/")
        let ns = cleaned as NSString
        var found = Set<String>()
        for match in urlRegex.matches(in: cleaned, range: NSRange(location: 0, length: ns.length)) {
            let normalized = normalize(ns.substring(with: match.range))
            if !normalized.isEmpty { found.insert(normalized) }
        }
        return found
    }

    // MARK: - Reading a tool result

    private static let bodyKeys = ["markdown", "main_text", "content", "snippet", "description", "summary", "text"]
    static let pageExcerptChars = 1_500
    static let resultExcerptChars = 300
    static let maxSourcesPerResult = 40

    /// What a tool result showed. `resultText` is what the model was given, so it may be
    /// JSON that was cut off part-way.
    public static func evidence(toolName: String, argumentsJSON: String, resultText: String) -> AskToolEvidence {
        let seen = urls(in: resultText)
        let readsPages = toolName.lowercased().contains("scrape") || toolName.lowercased().contains("crawl")
        var sources: [AskSource] = []

        if let json = try? JSONSerialization.jsonObject(with: Data(resultText.utf8), options: [.fragmentsAllowed]) {
            collect(from: json, readsPages: readsPages, into: &sources)
        } else {
            sources = scanCutJSON(resultText, readsPages: readsPages)
        }

        if sources.isEmpty, readsPages,
           let args = try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8)) as? [String: Any],
           let asked = args["url"] as? String, asked.lowercased().hasPrefix("http") {
            let body = resultText.trimmingCharacters(in: .whitespacesAndNewlines)
            // Plain text back from a page reader: the page is what was asked for.
            if !body.isEmpty, !body.hasPrefix("{") {
                sources.append(AskSource(url: asked, excerpt: clip(body, to: pageExcerptChars), kind: .page))
            }
        }

        var seenWithSources = seen
        for source in sources { seenWithSources.insert(normalize(source.url)) }
        return AskToolEvidence(sources: Array(merged(sources).prefix(maxSourcesPerResult)), seenURLs: seenWithSources)
    }

    private static func collect(from json: Any, readsPages: Bool, into sources: inout [AskSource]) {
        if let dict = json as? [String: Any] {
            if let url = dict["url"] as? String, url.lowercased().hasPrefix("http") {
                let isPage = readsPages || dict["markdown"] != nil
                let body = bodyKeys.lazy.compactMap { dict[$0] as? String }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
                sources.append(AskSource(
                    url: url,
                    title: (dict["title"] as? String) ?? "",
                    excerpt: clip(body, to: isPage ? pageExcerptChars : resultExcerptChars),
                    published: (dict["published_date"] as? String) ?? (dict["date"] as? String),
                    kind: isPage ? .page : .result
                ))
            }
            for key in dict.keys.sorted() {
                if let child = dict[key], child is [String: Any] || child is [Any] {
                    collect(from: child, readsPages: readsPages, into: &sources)
                }
            }
        } else if let list = json as? [Any] {
            for item in list { collect(from: item, readsPages: readsPages, into: &sources) }
        }
    }

    private static let jsonString = #""((?:[^"\\]|\\.)*)"#
    private static let urlKeyRegex = try! NSRegularExpression(pattern: #""url"\s*:\s*"# + jsonString + "\"")
    private static let titleKeyRegex = try! NSRegularExpression(pattern: #""title"\s*:\s*"# + jsonString + "\"")
    private static let bodyKeyRegex = try! NSRegularExpression(
        pattern: "\"(?:" + bodyKeys.joined(separator: "|") + #")"\s*:\s*"# + jsonString
    )

    /// Best effort over JSON that no longer parses because the result was cut at the size limit.
    private static func scanCutJSON(_ text: String, readsPages: Bool) -> [AskSource] {
        let ns = text as NSString
        let matches = urlKeyRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var sources: [AskSource] = []
        for (i, match) in matches.enumerated() {
            let url = unescape(ns.substring(with: match.range(at: 1)))
            guard url.lowercased().hasPrefix("http") else { continue }
            let beforeStart = i == 0 ? 0 : NSMaxRange(matches[i - 1].range)
            let before = NSRange(location: beforeStart, length: match.range.location - beforeStart)
            let afterEnd = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
            let after = NSRange(location: NSMaxRange(match.range), length: afterEnd - NSMaxRange(match.range))

            let titleMatch = titleKeyRegex.matches(in: text, range: before).last
                ?? titleKeyRegex.firstMatch(in: text, range: after)
            let title = titleMatch.map { unescape(ns.substring(with: $0.range(at: 1))) } ?? ""
            let body = bodyKeyRegex.matches(in: text, range: after)
                .map { unescape(ns.substring(with: $0.range(at: 1))) }
                .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
            let isPage = readsPages
            sources.append(AskSource(
                url: url, title: title,
                excerpt: clip(body, to: isPage ? pageExcerptChars : resultExcerptChars),
                kind: isPage ? .page : .result
            ))
        }
        return sources
    }

    private static func unescape(_ raw: String) -> String {
        if let value = try? JSONSerialization.jsonObject(with: Data("\"\(raw)\"".utf8), options: [.fragmentsAllowed]) as? String {
            return value
        }
        return raw
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\t", with: " ")
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    private static func clip(_ text: String, to limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }

    /// One entry per address: a page that was read wins over a search result for it.
    public static func merged(_ sources: [AskSource]) -> [AskSource] {
        var order: [String] = []
        var byURL: [String: AskSource] = [:]
        for source in sources {
            let key = normalize(source.url)
            guard !key.isEmpty else { continue }
            guard let have = byURL[key] else {
                order.append(key)
                byURL[key] = source
                continue
            }
            var best = (source.kind == .page && have.kind != .page) || (source.kind == have.kind && source.excerpt.count > have.excerpt.count) ? source : have
            if best.title.isEmpty { best.title = have.title.isEmpty ? source.title : have.title }
            if best.published == nil { best.published = have.published ?? source.published }
            byURL[key] = best
        }
        return order.compactMap { byURL[$0] }
    }

    // MARK: - The source list carried between turns

    public static let ledgerBudgetChars = 10_000
    static let ledgerMaxEntries = 60

    /// The sources earlier turns read, for the system prompt. `turns` is oldest first and
    /// holds only finished turns. The newest turns keep their excerpts when space runs out.
    public static func ledgerBlock(turns: [[AskSource]], budget: Int = ledgerBudgetChars) -> String? {
        guard turns.contains(where: { !$0.isEmpty }) else { return nil }
        var remaining = budget
        var entriesLeft = ledgerMaxEntries
        var sections: [String] = []
        for (index, sources) in turns.enumerated().reversed() where !sources.isEmpty {
            var lines: [String] = []
            // Pages first: they carry the most.
            for source in sources.sorted(by: { $0.kind == .page && $1.kind != .page }) {
                guard entriesLeft > 0 else { break }
                entriesLeft -= 1
                var line = "- " + (source.title.isEmpty ? "" : "\(source.title) — ") + source.url
                line += source.kind == .page ? " (page read" : " (search result only"
                if let published = source.published, !published.isEmpty { line += ", dated \(published)" }
                line += ")"
                if !source.excerpt.isEmpty, remaining - source.excerpt.count > 0 {
                    line += "\n  \(source.excerpt)"
                    remaining -= source.excerpt.count
                }
                lines.append(line)
            }
            if !lines.isEmpty {
                sections.append("From the answer to request \(index + 1):\n" + lines.joined(separator: "\n"))
            }
        }
        guard !sections.isEmpty else { return nil }
        return "Sources your tools returned earlier in this conversation (excerpts are cut short; read a page again for more):\n\n"
            + sections.reversed().joined(separator: "\n\n")
    }

    // MARK: - The link check

    public struct LinkCheck: Equatable, Sendable {
        public var text: String
        public var removed: Int
    }

    /// Takes out of `answer` every link whose address is not in `allowed` (normalized
    /// addresses). A Markdown link keeps its words; a bare address is replaced by a short
    /// marker. Code is left alone. The front page of a site that was read is allowed.
    public static func checkLinks(in answer: String, allowed: Set<String>) -> LinkCheck {
        let hosts = Set(allowed.map(host(ofNormalized:)))
        func isAllowed(_ url: String) -> Bool {
            let normalized = normalize(url)
            if allowed.contains(normalized) { return true }
            return normalized == host(ofNormalized: normalized) && hosts.contains(normalized)
        }

        var removed = 0
        var inFence = false
        var out: [String] = []
        for line in answer.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                out.append(line)
                continue
            }
            if inFence || !line.lowercased().contains("http") {
                out.append(line)
                continue
            }
            let ns = line as NSString
            var rebuilt = ""
            var cursor = 0
            for match in linkRegex.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                rebuilt += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                cursor = NSMaxRange(match.range)
                let whole = ns.substring(with: match.range)
                func group(_ n: Int) -> String? {
                    let r = match.range(at: n)
                    return r.location == NSNotFound ? nil : ns.substring(with: r)
                }
                if group(1) != nil {
                    rebuilt += whole
                } else if let url = group(4) {
                    if isAllowed(url) {
                        rebuilt += whole
                    } else {
                        removed += 1
                        let label = (group(3) ?? "").trimmingCharacters(in: .whitespaces)
                        if group(2) == "!" {
                            // A picture from an address nobody supplied: never drawn or fetched.
                            rebuilt += label.isEmpty ? "(picture removed)" : "(picture removed: \(label))"
                        } else {
                            rebuilt += label.isEmpty || label.lowercased().hasPrefix("http") ? "(link removed)" : label
                        }
                    }
                } else if let url = group(5) ?? group(6) {
                    if isAllowed(url) {
                        rebuilt += whole
                    } else {
                        removed += 1
                        // Keep the sentence punctuation the address had swallowed.
                        let kept = normalizeTail(of: url)
                        rebuilt += "(link removed)" + kept
                    }
                }
            }
            rebuilt += ns.substring(from: cursor)
            out.append(rebuilt)
        }
        return LinkCheck(text: removed == 0 ? answer : out.joined(separator: "\n"), removed: removed)
    }

    /// The sentence punctuation at the end of a bare address, which is not part of it.
    private static func normalizeTail(of url: String) -> String {
        var tail = ""
        var s = url
        while let last = s.last, ".,;:!?*".contains(last) {
            tail = String(last) + tail
            s.removeLast()
        }
        return tail
    }
}
