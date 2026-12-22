import Foundation
import NaturalLanguage

/// Picks the parts of a long text that bear on a question, for a model too small to hold it all.
enum Passages {
    static let gap = "[…]"
    private static let common: Set<String> = [
        "the", "and", "for", "are", "was", "were", "what", "when", "where", "which", "who", "why", "how", "does", "did", "can", "could",
        "would", "should", "will", "this", "that", "these", "those", "with", "from", "about", "have", "has", "had", "you", "your", "say",
        "says", "tell", "there", "here", "them", "they", "its", "any", "all", "much", "many", "page", "window", "document", "screen", "please",
        "is", "it", "in", "on", "of", "to", "a", "an", "i", "me", "my", "do", "be", "or", "if", "so", "at", "by", "we", "bring", "get",
    ]

    /// The start of the text and its best matches, in their own order, within `limit` characters.
    static func pick(_ text: String, for question: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let blocks = blocks(of: text)
        let wanted = Set(words(question))
        let spread = Dictionary(blocks.flatMap { Set(words($0)) }.map { ($0, 1) }, uniquingKeysWith: +)

        // How well each word of the text matches the question: itself, or a word of like meaning.
        let language = NLLanguageRecognizer.dominantLanguage(for: String(text.prefix(2_000))) ?? .english
        let meanings = NLEmbedding.wordEmbedding(for: language)
        var worth: [String: Double] = [:]
        for word in spread.keys {
            let rarity = log(1 + Double(blocks.count) / Double(spread[word]!))
            if wanted.contains(word) {
                worth[word] = rarity
            } else if let meanings {
                let nearest = wanted.map { meanings.distance(between: word, and: $0) }.min() ?? 2
                if nearest < 0.95 { worth[word] = rarity * (0.95 - nearest) }
            }
        }
        let scores = blocks.map { Set(words($0)).reduce(0) { $0 + (worth[$1] ?? 0) } }

        var chosen: Set<Int> = [], used = 0
        func add(_ i: Int, upTo most: Int) {
            guard !chosen.contains(i), used + blocks[i].count + gap.count + 2 <= most else { return }
            chosen.insert(i)
            used += blocks[i].count + gap.count + 2
        }
        for i in blocks.indices { guard used + blocks[i].count <= limit / 5 else { break }; add(i, upTo: limit) }
        // Matches with the lines around them; whatever room is left goes to the text in order.
        for i in blocks.indices.sorted(by: { scores[$0] != scores[$1] ? scores[$0] > scores[$1] : $0 < $1 }) where scores[i] > 0 {
            add(i, upTo: limit)
        }
        for i in blocks.indices { add(i, upTo: limit) }

        var out: [String] = [], last = -1
        for i in chosen.sorted() {
            if i != last + 1 { out.append(gap) }
            out.append(blocks[i])
            last = i
        }
        if last != blocks.count - 1 { out.append(gap) }
        return out.joined(separator: "\n")
    }

    /// A few lines at a time, so a match keeps its surroundings.
    private static func blocks(of text: String) -> [String] {
        var out: [String] = [], current = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = Substring(line)
            while !line.isEmpty {
                let part = line.prefix(400)
                line = line.dropFirst(400)
                if !current.isEmpty, current.count + part.count > 400 { out.append(current); current = "" }
                current += (current.isEmpty ? "" : "\n") + part
            }
        }
        return current.isEmpty ? out : out + [current]
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !common.contains($0) }.map { word in
            // "pets" and "pet", "policies" and "policy".
            if word.count > 4, word.hasSuffix("ies") { return word.dropLast(3) + "y" }
            if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { return String(word.dropLast()) }
            return word
        }
    }
}
