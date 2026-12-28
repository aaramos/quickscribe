import Foundation

/// GFM column alignment for Markdown tables.
public enum MarkdownTableAlignment: Equatable, Sendable {
    case leading
    case center
    case trailing
}

/// Zero-dependency streaming Markdown block parser for prose, fenced code blocks,
/// GFM tables, blockquotes, and thematic breaks.
public enum MarkdownBlock: Equatable, Sendable {
    case prose(String)
    case codeBlock(language: String?, code: String, isClosed: Bool)
    case table(headers: [String], alignments: [MarkdownTableAlignment], rows: [[String]])
    case blockquote(String)
    case thematicBreak
    /// Pictures, video or audio that stood on lines of their own.
    case media([AskMediaItem])
}

public enum MarkdownBlockParser {
    public static func parse(_ markdown: String) -> [MarkdownBlock] {
        guard !markdown.isEmpty else { return [] }
        let lines = markdown.components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var proseLines: [String] = []

        func flushProse() {
            let joined = proseLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(.prose(AskMedia.inlinePicturesAsLinks(joined)))
            }
            proseLines.removeAll()
        }

        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code block (``` or ````)
            if let fenceInfo = parseFenceOpen(trimmed) {
                flushProse()
                let fenceMarker = fenceInfo.marker
                let lang = fenceInfo.language
                var codeLines: [String] = []
                var closed = false
                i += 1
                while i < lines.count {
                    let candidate = lines[i].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(fenceMarker) && candidate.dropFirst(fenceMarker.count).allSatisfy(\.isWhitespace) {
                        closed = true
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(language: lang, code: codeLines.joined(separator: "\n"), isClosed: closed))
                continue
            }

            // GFM pipe table (header row + separator row)
            if i + 1 < lines.count,
               let headers = parseTableRow(lines[i]),
               let alignments = isTableSeparator(lines[i + 1], columnCount: headers.count) {
                flushProse()
                var rows: [[String]] = []
                i += 2
                while i < lines.count, let row = parseTableRow(lines[i]) {
                    rows.append(normalizeRow(row, columnCount: headers.count))
                    i += 1
                }
                blocks.append(.table(headers: headers, alignments: alignments, rows: rows))
                continue
            }

            // Blockquote (consecutive lines starting with `>`)
            if isBlockquoteLine(line) {
                flushProse()
                var quoteLines: [String] = []
                while i < lines.count, let stripped = stripBlockquotePrefix(lines[i]) {
                    quoteLines.append(stripped)
                    i += 1
                }
                let joined = quoteLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    blocks.append(.blockquote(joined))
                }
                continue
            }

            // Thematic break (`---`, `***`, `___`, 3+ matching chars with optional spaces)
            if isThematicBreak(trimmed) {
                flushProse()
                blocks.append(.thematicBreak)
                i += 1
                continue
            }

            // A line that is nothing but a picture, a video or audio.
            if let items = AskMedia.items(onLine: line) {
                let onlyBlankSince = proseLines.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
                if onlyBlankSince, case .media(let earlier)? = blocks.last,
                   (earlier + items).allSatisfy({ $0.kind == .image }) {
                    // Pictures on neighbouring lines sit side by side.
                    proseLines.removeAll()
                    blocks[blocks.count - 1] = .media(earlier + items)
                } else {
                    flushProse()
                    blocks.append(.media(items))
                }
                i += 1
                continue
            }

            proseLines.append(line)
            i += 1
        }
        flushProse()
        return blocks
    }

    /// Strips common inline Markdown syntax so column sizing and TSV export use readable text.
    public static func visibleText(_ markdown: String) -> String {
        var s = markdown
        // Replace inline links [label](url) -> label (handling simple balanced parens in URLs not needed here beyond non-`()`/`]`).
        s = replaceRegex(in: s, pattern: #"\[([^\]]+)\]\((?:[^()\s]|\([^()\s]*\))+\)"#, template: "$1")
        // Strip bold/italic markers.
        s = s.replacingOccurrences(of: "***", with: "")
        s = s.replacingOccurrences(of: "**", with: "")
        s = s.replacingOccurrences(of: "__", with: "")
        // Strip inline code backticks.
        s = s.replacingOccurrences(of: "`", with: "")
        // Strip single emphasis asterisks/underscores only when used as emphasis wrappers (preserve word_snake_case).
        s = replaceRegex(in: s, pattern: #"(?<!\w)\*([^\s*][^*]*?)\*(?!\w)"#, template: "$1")
        s = replaceRegex(in: s, pattern: #"(?<!\w)_([^\s_][^_]*?)_(?!\w)"#, template: "$1")
        // Unescape backslash-escaped markdown punctuation.
        s = replaceRegex(in: s, pattern: #"\\([\\`*_{}\[\]()#+\-.!|])"#, template: "$1")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Converts table headers and rows into tab-separated plain text for pasting into spreadsheets.
    public static func tableTSV(headers: [String], rows: [[String]]) -> String {
        func cleanCell(_ raw: String) -> String {
            visibleText(raw)
                .replacingOccurrences(of: "\t", with: " ")
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
        }
        var lines: [String] = []
        lines.append(headers.map(cleanCell).joined(separator: "\t"))
        for row in rows {
            let normalized = normalizeRow(row, columnCount: headers.count)
            lines.append(normalized.map(cleanCell).joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }

    /// Repairs unclosed inline tokens on the active trailing line while streaming so raw markers don't flash.
    public static func sanitizeStreamingInline(_ line: String) -> String {
        var s = line

        // Trim incomplete markdown link tail like `[Label](https://exa` or `[Label](`
        if let incompleteLink = s.range(of: #"\[([^\]]+)\]\([^)\n]*$"#, options: .regularExpression) {
            let tail = String(s[incompleteLink])
            if let closeBracket = tail.range(of: "](") {
                let label = String(tail[tail.index(after: tail.startIndex)..<closeBracket.lowerBound])
                s.replaceSubrange(incompleteLink, with: label)
            }
        } else if let trailingOpenBracket = s.range(of: #"\[[^\]\n]+$"#, options: .regularExpression),
                  !s[trailingOpenBracket].contains("]") {
            // Leave short bracketed text as-is only if it looks like a real bracketed note? Better: strip lone trailing `[`.
            // Actually keep `[label` visible without showing an unclosed link URL.
            let _ = trailingOpenBracket
        }

        // Balance inline code backticks (`).
        let backtickCount = countUnescaped(character: "`", in: s)
        if backtickCount % 2 == 1 {
            s.append("`")
        }

        // Balance strong emphasis (**). Ignore backtick-enclosed spans by scanning outside code.
        let boldCount = countUnescapedDoubleStarOutsideCode(in: s)
        if boldCount % 2 == 1 {
            s.append("**")
        }

        return s
    }

    // MARK: - Private helpers

    private static func parseFenceOpen(_ trimmed: String) -> (marker: String, language: String?)? {
        guard trimmed.hasPrefix("```") else { return nil }
        let tickCount = trimmed.prefix(while: { $0 == "`" }).count
        guard tickCount >= 3 else { return nil }
        let marker = String(repeating: "`", count: tickCount)
        let rest = trimmed.dropFirst(tickCount).trimmingCharacters(in: .whitespaces)
        return (marker, rest.isEmpty ? nil : rest)
    }

    private static func parseTableRow(_ line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return nil }

        let chars = Array(trimmed)
        var rawCells: [String] = []
        var current = ""
        var i = 0
        var activeBacktickCount = 0

        while i < chars.count {
            let ch = chars[i]
            if ch == "\\" && activeBacktickCount == 0 && i + 1 < chars.count && chars[i + 1] == "|" {
                current.append("|")
                i += 2
                continue
            }
            if ch == "`" {
                var run = 0
                while i + run < chars.count && chars[i + run] == "`" {
                    run += 1
                }
                if activeBacktickCount == 0 {
                    activeBacktickCount = run
                } else if run == activeBacktickCount {
                    activeBacktickCount = 0
                }
                for _ in 0..<run { current.append("`") }
                i += run
                continue
            }
            if ch == "|" && activeBacktickCount == 0 {
                rawCells.append(current)
                current = ""
                i += 1
                continue
            }
            current.append(ch)
            i += 1
        }
        rawCells.append(current)

        // Strip empty leading/trailing elements produced by outer pipe borders (`| a | b |`).
        if trimmed.hasPrefix("|"), !rawCells.isEmpty, rawCells.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            rawCells.removeFirst()
        }
        if endsWithUnescapedPipe(trimmed), !rawCells.isEmpty, rawCells.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            rawCells.removeLast()
        }

        let cells = rawCells.map { $0.trimmingCharacters(in: .whitespaces) }
        return cells.count >= 2 ? cells : nil
    }

    private static func endsWithUnescapedPipe(_ s: String) -> Bool {
        guard s.hasSuffix("|") else { return false }
        var backslashes = 0
        var idx = s.index(before: s.endIndex)
        while idx > s.startIndex {
            idx = s.index(before: idx)
            if s[idx] == "\\" {
                backslashes += 1
            } else {
                break
            }
        }
        return backslashes % 2 == 0
    }

    private static func isTableSeparator(_ line: String, columnCount: Int) -> [MarkdownTableAlignment]? {
        guard let cells = parseTableRow(line), cells.count == columnCount else { return nil }
        var alignments: [MarkdownTableAlignment] = []
        alignments.reserveCapacity(columnCount)
        for cell in cells {
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let hasLeadingColon = trimmed.hasPrefix(":")
            let hasTrailingColon = trimmed.hasSuffix(":")
            let inner = trimmed
                .dropFirst(hasLeadingColon ? 1 : 0)
                .dropLast(hasTrailingColon ? 1 : 0)
            guard !inner.isEmpty && inner.allSatisfy({ $0 == "-" }) else { return nil }
            if hasLeadingColon && hasTrailingColon {
                alignments.append(.center)
            } else if hasTrailingColon {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return alignments
    }

    private static func normalizeRow(_ row: [String], columnCount: Int) -> [String] {
        if row.count == columnCount { return row }
        if row.count < columnCount {
            return row + Array(repeating: "", count: columnCount - row.count)
        }
        return Array(row.prefix(columnCount))
    }

    private static func isBlockquoteLine(_ line: String) -> Bool {
        stripBlockquotePrefix(line) != nil
    }

    private static func stripBlockquotePrefix(_ line: String) -> String? {
        var idx = line.startIndex
        var leadingSpaces = 0
        while idx < line.endIndex && line[idx] == " " && leadingSpaces < 3 {
            idx = line.index(after: idx)
            leadingSpaces += 1
        }
        guard idx < line.endIndex && line[idx] == ">" else { return nil }
        idx = line.index(after: idx)
        if idx < line.endIndex && line[idx] == " " {
            idx = line.index(after: idx)
        }
        return String(line[idx...])
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        guard let marker = trimmed.first, marker == "-" || marker == "*" || marker == "_" else { return false }
        var count = 0
        for ch in trimmed {
            if ch == marker {
                count += 1
            } else if ch != " " && ch != "\t" {
                return false
            }
        }
        return count >= 3
    }

    private static func replaceRegex(in string: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return string }
        let range = NSRange(string.startIndex..., in: string)
        return regex.stringByReplacingMatches(in: string, range: range, withTemplate: template)
    }

    private static func countUnescaped(character: Character, in s: String) -> Int {
        var count = 0
        var escaped = false
        for ch in s {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == character {
                count += 1
            }
        }
        return count
    }

    private static func countUnescapedDoubleStarOutsideCode(in s: String) -> Int {
        let chars = Array(s)
        var i = 0
        var inCode = false
        var count = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\\" && !inCode {
                i += 2
                continue
            }
            if ch == "`" {
                inCode.toggle()
                i += 1
                continue
            }
            if !inCode && ch == "*" && i + 1 < chars.count && chars[i + 1] == "*" {
                count += 1
                i += 2
                continue
            }
            i += 1
        }
        return count
    }
}
