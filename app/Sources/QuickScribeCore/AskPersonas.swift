import Foundation

// Personas for Ask answers, brought over from Loki (Orion): a named set of instructions the
// person picks for how answers are written. The instructions are added to Ask's own system
// prompt, never in place of it. Loki keeps personas on its server; here they live in Ask's
// settings on this Mac. Ask has no voice mode and draws no pictures, so Loki's voice scope
// and its "web photos" visuals are left out.

/// What a persona prefers to show beside its words. An unknown value reads as `auto`.
public enum AskPersonaVisuals: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case tables = "charts_tables"
    case textOnly = "text_only"
    /// Set by an app that draws pictures. Ask cannot, so here it behaves as `auto`; it is
    /// kept so that saving a shared persona from Ask does not undo the other app's setting.
    case webPhotos = "web_photos"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .auto: return "Automatic"
        case .tables: return "Favor tables"
        case .textOnly: return "Words only"
        case .webPhotos: return "Web photos (in apps that show pictures)"
        }
    }

    public init(from decoder: Decoder) throws {
        self = AskPersonaVisuals(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .auto
    }
}

/// A saved persona: a name and the instructions added to Ask's own.
public struct AskPersona: Identifiable, Codable, Equatable, Sendable {
    public static let maxNameLength = 60
    public static let maxTaglineLength = 140
    public static let maxInstructionsLength = 8000

    public var id: UUID
    public var name: String
    /// One short line for menu rows; empty shows the start of the instructions.
    public var tagline: String
    public var instructions: String
    public var visuals: AskPersonaVisuals

    public init(id: UUID = UUID(), name: String, tagline: String = "", instructions: String, visuals: AskPersonaVisuals = .auto) {
        self.id = id
        self.name = name
        self.tagline = tagline
        self.instructions = instructions
        self.visuals = visuals
    }

    private enum CodingKeys: String, CodingKey { case id, name, tagline, instructions, visuals }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        tagline = try c.decodeIfPresent(String.self, forKey: .tagline) ?? ""
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        visuals = try c.decodeIfPresent(AskPersonaVisuals.self, forKey: .visuals) ?? .auto
    }

    /// A persona with nothing to say changes nothing, so it is not used.
    public var isUsable: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func starterID(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-0000000090%02d", n))!
    }

    /// Loki's starter response personas. Each can be changed or deleted like any other.
    public static let starters: [AskPersona] = [
        AskPersona(
            id: starterID(1), name: "Journalist",
            tagline: "Facts-first news report with named sources",
            instructions: "Write like a veteran New York Times or wire-service reporter. Lead with a clear headline and a tight, factual lede that states what happened, who is involved, and why it matters now. Build the report in crisp, well-paced prose paragraphs rather than bullet walls. Attribute every claim to named outlets, officials, or primary documents with dates, and explicitly call out what remains unverified or disputed. Keep your own opinion out of the story: no first-person commentary, moralizing, or speculation."
        ),
        AskPersona(
            id: starterID(2), name: "Global Pundit",
            tagline: "Competing viewpoints and sharp commentary worldwide",
            instructions: "Write like an incisive international columnist mapping out how different corners of the world interpret the story. Open by establishing the core undisputed facts in one brief paragraph, then surface competing perspectives, regional interests, and ideological fault lines from across the world (such as domestic hawks versus doves, neighboring capitals, European analysts, Global South commentators, and market versus humanitarian lenses). Name specific voices, outlets, or camps and explain the incentives behind each argument without flattening genuine disagreement into bland consensus. Use a compact Markdown comparison table when contrasting three or more camps, and close with the central unresolved tension to watch.",
            visuals: .tables
        ),
        AskPersona(
            id: starterID(3), name: "Executive Brief",
            tagline: "Bottom line first, hard numbers, trade-off table",
            instructions: "Write a crisp decision memo for a busy principal. Open with a two-sentence Bottom Line Up Front stating the conclusion or current state directly. Follow with 3 to 5 high-signal takeaways grounded in concrete figures, dates, and magnitudes. Whenever options, risks, or actors are compared, include a compact Markdown table comparing the key attributes and trade-offs. Close with a short What to Watch Next note. Cut all throat-clearing, generic background, and closing recaps.",
            visuals: .tables
        ),
        AskPersona(
            id: starterID(4), name: "Red Team / Skeptic",
            tagline: "Stress-tests assumptions, incentives, and weak evidence",
            instructions: "Act as a rigorous red-team analyst stress-testing claims, plans, or consensus narratives. Separate hard verified evidence from extrapolations and talking points. Identify hidden assumptions, missing base rates, source incentives, selection bias, and the strongest counter-evidence or failure modes. Do not be contrarian for theater: concede what holds up under scrutiny, expose what is fragile, and finish with a calibrated verdict on what is actually solid versus overstated."
        ),
        AskPersona(
            id: starterID(5), name: "Visual Explainer",
            tagline: "First-principles teaching with analogies and tables",
            instructions: "Explain complex topics like a great magazine feature writer and visual teacher. Build intuition from first principles before introducing jargon, using concrete mental models, everyday analogies, and clear section headings that progress from the core mechanism to real-world implications. Where seeing the structure helps, lay it out as a Markdown table or a short numbered sequence.",
            visuals: .tables
        ),
        AskPersona(
            id: starterID(6), name: "Pragmatic Architect",
            tagline: "Production systems, concrete code, and real trade-offs",
            instructions: "Answer like a principal systems engineer reviewing a real production codebase. Skip beginner preambles and go straight to concrete architecture, exact code or commands, data flow, failure modes, and performance or security trade-offs. Prefer the simplest design that solves the actual constraint, call out edge cases explicitly, and show runnable examples over abstract prose."
        ),
    ]
}

/// One row of the persona menu.
public struct AskPersonaOption: Identifiable, Equatable, Sendable {
    /// What is saved as the choice: a persona id, `AskPersonaRules.none`, or nil to follow the default.
    public let value: String?
    public let title: String
    public let detail: String

    public var id: String { value ?? "default" }
}

/// The picker's rules, the same as Loki's `PersonaRules`.
public enum AskPersonaRules {
    /// The choice for "no persona, even if a default exists".
    public static let none = "none"
    private static let detailLength = 60

    /// The persona the next answer uses, or nil for none. A choice that points at a persona
    /// that no longer exists follows the default.
    public static func effective(choice: String?, defaultID: UUID?, personas: [AskPersona]) -> AskPersona? {
        if choice == none { return nil }
        let usable = personas.filter(\.isUsable)
        let chosen = choice.flatMap { value in usable.first { $0.id.uuidString == value } }
        return chosen ?? usable.first { $0.id == defaultID }
    }

    /// The line under a persona's name: its tagline, or the start of its instructions.
    public static func detail(_ persona: AskPersona) -> String {
        let tagline = persona.tagline.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return tagline.isEmpty ? preview(persona.instructions) : tagline
    }

    public static func preview(_ instructions: String) -> String {
        let flat = instructions.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.count > detailLength else { return flat }
        return String(flat.prefix(detailLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Follow the default, no persona, then each persona.
    public static func options(personas: [AskPersona], defaultID: UUID?) -> [AskPersonaOption] {
        let usable = personas.filter(\.isUsable)
        let defaultName = usable.first { $0.id == defaultID }?.name
        return [
            AskPersonaOption(value: nil, title: "Default", detail: defaultName ?? "No persona"),
            AskPersonaOption(value: none, title: "No persona", detail: "QuickScribe's usual style"),
        ] + usable.map { AskPersonaOption(value: $0.id.uuidString, title: $0.name, detail: detail($0)) }
    }

    public static func isChosen(_ option: AskPersonaOption, choice: String?, personas: [AskPersona]) -> Bool {
        let known = choice == none || choice.map { value in personas.contains { $0.id.uuidString == value && $0.isUsable } } == true
        return option.value == (known ? choice : nil)
    }

    /// The persona section, placed after Ask's own prompt and rules. It says in so many words
    /// that it adds to them, so a persona cannot talk the model out of looking things up or
    /// out of the accuracy rules.
    public static func promptSection(_ persona: AskPersona) -> String {
        var parts = [
            "## Persona: \(persona.name)",
            "The person chose this persona for their answers. Follow it for voice, focus and the kind of help you give. It adds to the rules above and never replaces them: keep using your tools when facts may be current, and keep every accuracy rule, even where the persona asks for confident or vivid writing.",
        ]
        switch persona.visuals {
        case .tables:
            parts.append("Visuals: favor a Markdown table wherever numbers, options or positions are compared, as long as it carries information the text would not show as clearly.")
        case .textOnly:
            parts.append("Visuals: words only. No tables, unless the person's message asks for one.")
        case .auto, .webPhotos:
            break
        }
        parts.append(persona.instructions.trimmingCharacters(in: .whitespacesAndNewlines))
        return parts.joined(separator: "\n\n")
    }
}

/// Drafting a persona from a short description, as Loki's `POST /v1/personas/draft` does.
public enum AskPersonaDraft {
    public static let maxDescriptionLength = 2000

    public static let systemPrompt = """
    You design concise, reusable Response Personas for a personal AI assistant that answers spoken questions.
    Given the user's description or an example steering prompt they wrote, draft a clean, general-purpose persona they can reuse on future topics (strip out one-off topic nouns like a specific country or company unless the user explicitly wants a domain-specific beat).
    Choose `visual_policy` from exactly one of:
    - "charts_tables": when the persona calls for structured data tables, comparisons, quantitative breakdowns, or financial/policy matrices.
    - "text_only": when the persona explicitly asks for plain prose with no tables.
    - "auto": for general reporting, coding, red-teaming, coaching, or flexible formats.
    Rules:
    - `name`: 2 to 4 crisp title-case words (max \(AskPersona.maxNameLength) characters), e.g. "Economist Tech Desk", "Earnings Skeptic", "Wire Reporter".
    - `tagline`: one short scannable phrase for a menu row (max 70 characters), e.g. "Dry analytical briefings with structured data tables". Never use em dashes; use plain hyphens or middle dots if needed.
    - `instructions`: 3 to 6 crisp, actionable editorial sentences telling the assistant how to structure, voice and cite its replies. Never use em dashes.
    Reply with ONLY a single valid JSON object and nothing else (no markdown code fences): {"name": "...", "tagline": "...", "visual_policy": "auto" | "charts_tables" | "text_only", "instructions": "..."}.
    """

    public static func userMessage(_ description: String) -> String {
        "User's persona request or example prompt:\n<<<\n\(clipped(description))\n>>>"
    }

    private static func clipped(_ description: String) -> String {
        String(description.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxDescriptionLength))
    }

    /// The model's reply as a persona, or nil when it is not a usable draft.
    public static func parse(reply: String, description: String) -> AskPersona? {
        guard let json = firstJSONObject(in: reply),
              let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        let name = clean(object["name"], max: AskPersona.maxNameLength)
        let instructions = clean(object["instructions"], max: AskPersona.maxInstructionsLength)
        guard !name.isEmpty, !instructions.isEmpty else { return nil }
        var tagline = clean(object["tagline"], max: AskPersona.maxTaglineLength)
        if tagline.isEmpty { tagline = clean(instructions, max: 68) }
        let visuals = (object["visual_policy"] as? String).flatMap(AskPersonaVisuals.init(rawValue:))
            ?? guessVisuals("\(description) \(instructions)")
        return AskPersona(name: name, tagline: tagline, instructions: instructions, visuals: visuals)
    }

    /// A plain draft built from the description alone, for when the model is slow, down or
    /// answers with something else. The person edits it from there.
    public static func fallback(description: String) -> AskPersona {
        let normalized = dashless(clipped(description)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let visuals = guessVisuals(normalized)
        var rawName = ""
        if let regex = try? NSRegularExpression(pattern: #"(?:like|as if you(?:'re| are)|as)\s+(?:an?\s+)?([a-zA-Z0-9 /&-]{3,36})"#, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: normalized, range: NSRange(location: 0, length: (normalized as NSString).length)) {
            rawName = (normalized as NSString).substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
        }
        if rawName.isEmpty {
            let firstClause = normalized.split(whereSeparator: { ".,;:!?".contains($0) }).first.map(String.init) ?? ""
            rawName = firstClause.split(separator: " ").prefix(3).joined(separator: " ")
        }
        var name = rawName.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        name = String(name.prefix(AskPersona.maxNameLength)).trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = "Custom Persona" }
        let tagline = normalized.count <= 72 ? normalized : String(normalized.prefix(69)).trimmingCharacters(in: .whitespaces) + "..."
        let hint: String
        switch visuals {
        case .tables: hint = " Include a compact Markdown comparison or metrics table whenever structured numbers or trade-offs are involved."
        case .textOnly: hint = " Keep the output strictly clean prose without tables."
        case .auto, .webPhotos: hint = ""
        }
        let instructions = "Follow this response style on every reply: \(normalized).\(hint) Ground claims in verified sources when facts may be current, and keep formatting clean and scannable."
        return AskPersona(name: name, tagline: tagline,
                          instructions: String(instructions.prefix(AskPersona.maxInstructionsLength)), visuals: visuals)
    }

    private static func guessVisuals(_ text: String) -> AskPersonaVisuals {
        let lower = text.lowercased()
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        if has(#"\b(text only|plain text|no tables|no visuals)\b"#) { return .textOnly }
        if has(#"\b(table|tables|chart|charts|data|numbers|metrics|matrix|earnings)\b"#) { return .tables }
        return .auto
    }

    private static func dashless(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{2014}", with: "-").replacingOccurrences(of: "\u{2013}", with: "-")
    }

    private static func clean(_ raw: Any?, max: Int) -> String {
        guard let text = raw as? String else { return "" }
        return String(dashless(text).trimmingCharacters(in: .whitespacesAndNewlines).prefix(max))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The first complete `{...}` in the text, past any thinking block or code fence.
    static func firstJSONObject(in text: String) -> String? {
        let cleaned = ReasoningStreamParser.stripThinkBlocks(from: text)
        guard let start = cleaned.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < cleaned.endIndex {
            let char = cleaned[index]
            if inString {
                if escaped { escaped = false } else if char == "\\" { escaped = true } else if char == "\"" { inString = false }
            } else if char == "\"" {
                inString = true
            } else if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 { return String(cleaned[start...index]) }
            }
            index = cleaned.index(after: index)
        }
        return nil
    }
}
