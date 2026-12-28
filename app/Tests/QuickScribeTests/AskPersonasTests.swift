import XCTest
@testable import QuickScribeCore

final class AskPersonasTests: XCTestCase {
    private let a = AskPersona(name: "Journalist", tagline: "Facts first", instructions: "Write like a reporter.")
    private let b = AskPersona(name: "Brief", instructions: "Bottom line first. " + String(repeating: "More words here. ", count: 10), visuals: .tables)

    // MARK: - Which persona answers (Loki's PersonaRules cases)

    func testChoiceThenDefaultThenNone() {
        let all = [a, b]
        XCTAssertEqual(AskPersonaRules.effective(choice: nil, defaultID: nil, personas: all), nil)
        XCTAssertEqual(AskPersonaRules.effective(choice: nil, defaultID: b.id, personas: all), b)
        XCTAssertEqual(AskPersonaRules.effective(choice: a.id.uuidString, defaultID: b.id, personas: all), a)
        XCTAssertEqual(AskPersonaRules.effective(choice: AskPersonaRules.none, defaultID: b.id, personas: all), nil)
        // A choice that points at a deleted persona follows the default.
        XCTAssertEqual(AskPersonaRules.effective(choice: UUID().uuidString, defaultID: b.id, personas: all), b)
    }

    func testAPersonaWithNoInstructionsIsNotUsedOrOffered() {
        let blank = AskPersona(name: "New Persona", instructions: "  ")
        XCTAssertNil(AskPersonaRules.effective(choice: blank.id.uuidString, defaultID: nil, personas: [blank]))
        XCTAssertEqual(AskPersonaRules.options(personas: [blank, a], defaultID: nil).map(\.title), ["Default", "No persona", "Journalist"])
    }

    func testOptionsAndWhichIsChosen() {
        let options = AskPersonaRules.options(personas: [a, b], defaultID: a.id)
        XCTAssertEqual(options.map(\.title), ["Default", "No persona", "Journalist", "Brief"])
        XCTAssertEqual(options[0].detail, "Journalist")
        XCTAssertEqual(options[2].detail, "Facts first")
        XCTAssertTrue(options[3].detail.hasSuffix("…"))
        XCTAssertLessThanOrEqual(options[3].detail.count, 60)

        XCTAssertTrue(AskPersonaRules.isChosen(options[0], choice: nil, personas: [a, b]))
        XCTAssertTrue(AskPersonaRules.isChosen(options[1], choice: AskPersonaRules.none, personas: [a, b]))
        XCTAssertTrue(AskPersonaRules.isChosen(options[3], choice: b.id.uuidString, personas: [a, b]))
        // Pointing at a persona that is gone counts as following the default.
        XCTAssertTrue(AskPersonaRules.isChosen(options[0], choice: UUID().uuidString, personas: [a, b]))
    }

    // MARK: - The prompt

    func testPromptSectionAddsToTheRulesAndCarriesVisuals() {
        let section = AskPersonaRules.promptSection(b)
        XCTAssertTrue(section.hasPrefix("## Persona: Brief"))
        XCTAssertTrue(section.contains("never replaces them"))
        XCTAssertTrue(section.contains("keep every accuracy rule"))
        XCTAssertTrue(section.contains("favor a Markdown table"))
        XCTAssertTrue(section.hasSuffix(b.instructions.trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertFalse(AskPersonaRules.promptSection(a).contains("Visuals:"))
        XCTAssertTrue(AskPersonaRules.promptSection(AskPersona(name: "P", instructions: "x", visuals: .textOnly)).contains("words only"))
    }

    // MARK: - Settings

    func testSettingsFromBeforePersonasGetTheStartersAndKeepAnEmptiedList() throws {
        let old = try JSONDecoder().decode(AskSettings.self, from: Data(#"{"enabled":true}"#.utf8))
        XCTAssertEqual(old.personas.map(\.name), ["Journalist", "Global Pundit", "Executive Brief", "Red Team / Skeptic", "Visual Explainer", "Pragmatic Architect"])
        XCTAssertNil(old.effectivePersona)

        var changed = old
        changed.personas = []
        let again = try JSONDecoder().decode(AskSettings.self, from: JSONEncoder().encode(changed))
        XCTAssertEqual(again.personas, [])
    }

    func testChoiceAndDefaultSurviveSaving() throws {
        var settings = AskSettings()
        settings.defaultPersonaID = settings.personas[2].id
        settings.personaChoice = settings.personas[0].id.uuidString
        let back = try JSONDecoder().decode(AskSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(back.effectivePersona?.name, "Journalist")
        var followsDefault = back
        followsDefault.personaChoice = nil
        XCTAssertEqual(followsDefault.effectivePersona?.name, "Executive Brief")
    }

    func testUnknownVisualsFromLokiReadAsAutomatic() throws {
        let json = #"{"id":"\#(UUID().uuidString)","name":"N","instructions":"i","visuals":"web_photos"}"#
        XCTAssertEqual(try JSONDecoder().decode(AskPersona.self, from: Data(json.utf8)).visuals, .auto)
    }

    // MARK: - Drafting

    func testDraftReplyIsReadPastThinkingAndFences() throws {
        let reply = """
        <think>let me see {not json}</think>
        ```json
        {"name": "Earnings Skeptic", "tagline": "Dry \u{2014} numbers first", "visual_policy": "charts_tables", "instructions": "Lead with the number. Say what is unverified."}
        ```
        """
        let persona = try XCTUnwrap(AskPersonaDraft.parse(reply: reply, description: "skeptical earnings analyst"))
        XCTAssertEqual(persona.name, "Earnings Skeptic")
        XCTAssertEqual(persona.tagline, "Dry - numbers first")
        XCTAssertEqual(persona.visuals, .tables)
        XCTAssertTrue(persona.isUsable)
    }

    func testDraftReplyThatIsNotAPersonaIsRefused() {
        XCTAssertNil(AskPersonaDraft.parse(reply: "Sure! Here is a persona for you.", description: "x"))
        XCTAssertNil(AskPersonaDraft.parse(reply: #"{"name":"", "instructions":"y"}"#, description: "x"))
    }

    func testFallbackDraftIsBuiltFromTheDescription() {
        let persona = AskPersonaDraft.fallback(description: "Answer like a patent attorney, with a table of claims")
        XCTAssertEqual(persona.name, "Patent Attorney")
        XCTAssertEqual(persona.visuals, .tables)
        XCTAssertTrue(persona.instructions.contains("patent attorney"))
        XCTAssertTrue(persona.instructions.contains("Markdown comparison"))
        XCTAssertTrue(persona.isUsable)
        XCTAssertEqual(AskPersonaDraft.fallback(description: "!!!").name, "Custom Persona")
    }
}
