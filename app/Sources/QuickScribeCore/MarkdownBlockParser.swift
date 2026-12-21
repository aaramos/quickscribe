import Foundation

/// Zero-dependency streaming Markdown block parser for prose, fenced code blocks, and GFM tables.
public enum MarkdownBlock: Equatable, Sendable {
    case prose(String)
    case codeBlock(language: String?, code: String, isClosed: Bool)
    case table(headers: [String], rows: [[String]])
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
                blocks.append(.prose(joined))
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
               isTableSeparator(lines[i + 1], columnCount: headers.count) {
                flushProse()
                var rows: [[String]] = []
                i += 2
                while i < lines.count, let row = parseTableRow(lines[i]) {
                    rows.append(row)
                    i += 1
                }
                blocks.append(.table(headers: headers, rows: rows))
                continue
            }

            proseLines.append(line)
            i += 1
        }
        flushProse()
        return blocks
    }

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
        var inner = trimmed
        if inner.hasPrefix("|") { inner.removeFirst() }
        if inner.hasSuffix("|") { inner.removeLast() }
        let cells = inner.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return cells.count >= 2 ? cells : nil
    }

    private static func isTableSeparator(_ line: String, columnCount: Int) -> Bool {
        guard let cells = parseTableRow(line), cells.count == columnCount else { return false }
        return cells.allSatisfy { cell in
            let stripped = cell.replacingOccurrences(of: ":", with: "")
            return stripped.count >= 3 && stripped.allSatisfy { $0 == "-" }
        }
    }
}
