import XCTest
@testable import QuickScribeCore

final class AskPersonaSyncTests: XCTestCase {
    private let a = AskPersona(name: "Journalist", tagline: "Facts", instructions: "Report.")
    private let b = AskPersona(name: "Brief", instructions: "Bottom line first.", visuals: .tables)
    private let c = AskPersona(name: "Skeptic", instructions: "Test the claim.")

    // MARK: - What is sent up

    func testNothingToSendWhenOnlySpacesDiffer() {
        var typed = a
        typed.instructions = "Report. "
        typed.name = " Journalist"
        XCTAssertTrue(AskPersonaSync.plan(local: [typed, b], base: [a, b]).isEmpty)
    }

    func testEditsAdditionsAndDeletionsMadeHereAreSent() {
        var edited = a
        edited.tagline = "Facts first"
        let plan = AskPersonaSync.plan(local: [edited, c], base: [a, b])
        XCTAssertEqual(plan.update, [edited])
        XCTAssertEqual(plan.create, [c])
        XCTAssertEqual(plan.delete, [b.id])
    }

    func testADraftWithNoInstructionsWaitsHere() {
        let draft = AskPersona(name: "New Persona", instructions: "")
        var blanked = a
        blanked.instructions = "  "
        let plan = AskPersonaSync.plan(local: [draft, blanked], base: [a])
        XCTAssertTrue(plan.isEmpty, "a draft is not created, and a blanked persona is neither sent nor deleted")
    }

    func testFirstContactSendsOnlyWhatTheSharedListLacks() {
        var mineOfTheirs = a
        mineOfTheirs.instructions = "My own wording."
        let draft = AskPersona(name: "Draft", instructions: "")
        let plan = AskPersonaSync.firstContactPlan(local: [mineOfTheirs, c, draft], server: [a, b])
        XCTAssertEqual(plan.create, [c])
        XCTAssertTrue(plan.update.isEmpty && plan.delete.isEmpty, "the shared list wins for what both have, and nothing is deleted")
    }

    // MARK: - What is shown after reading the shared list

    func testSharedListWinsButLocalOrderSpacesAndDraftsStay() {
        var typed = b
        typed.instructions = "Bottom line first. "
        var theirs = a
        theirs.instructions = "Report, with dates."
        let draft = AskPersona(name: "New Persona", instructions: "")
        let fromElsewhere = AskPersona(name: "Coach", instructions: "Be direct.")

        let merged = AskPersonaSync.merged(local: [typed, draft, a, c], server: [theirs, b, fromElsewhere])
        XCTAssertEqual(merged.map(\.name), ["Brief", "New Persona", "Journalist", "Coach"])
        XCTAssertEqual(merged[0].instructions, "Bottom line first. ", "what is being typed is not snapped back")
        XCTAssertEqual(merged[2].instructions, "Report, with dates.", "a change made elsewhere comes down")
        XCTAssertFalse(merged.contains(c), "one deleted elsewhere goes")
    }

    func testAPersonaBlankedHereIsNotRefilledWhileItIsBeingRewritten() {
        var blanked = a
        blanked.instructions = ""
        XCTAssertEqual(AskPersonaSync.merged(local: [blanked], server: [a]), [blanked])
    }

    // MARK: - The wire

    func testListReplyIsReadAndOddRowsAreSkipped() throws {
        let reply = #"""
        {"default_persona_id": null, "personas": [
          {"id": "3F2504E0-4F89-41D3-9A0C-0305E82C3301", "name": "Journalist", "tagline": "Facts", "scope": "response",
           "visual_policy": "web_photos", "instructions": "Report.", "is_default": false},
          {"id": "not-a-uuid", "name": "Old", "instructions": "x"},
          {"id": "3F2504E0-4F89-41D3-9A0C-0305E82C3302", "name": "Bare", "instructions": "y"}
        ]}
        """#
        let personas = try AskPersonaSync.personas(fromListReply: reply)
        XCTAssertEqual(personas.map(\.name), ["Journalist", "Bare"])
        XCTAssertEqual(personas[0].visuals, .webPhotos, "another app's setting is kept, not flattened")
        XCTAssertEqual(personas[1].visuals, .auto)
        XCTAssertThrowsError(try AskPersonaSync.personas(fromListReply: "Tool call failed"))
    }

    func testWhatIsSentIsTrimmedAndKeepsWebPhotos() {
        let persona = AskPersona(name: " Journalist ", tagline: "", instructions: "Report.\n", visuals: .webPhotos)
        let fields = persona.wireFields
        XCTAssertEqual(fields["id"] as? String, persona.id.uuidString)
        XCTAssertEqual(fields["name"] as? String, "Journalist")
        XCTAssertEqual(fields["instructions"] as? String, "Report.")
        XCTAssertEqual(fields["visual_policy"] as? String, "web_photos")
        XCTAssertNil(fields["scope"], "where a persona is offered is left as the other app set it")
    }

    func testWebPhotosBehavesAsAutomaticInAsksPrompt() {
        let section = AskPersonaRules.promptSection(AskPersona(name: "P", instructions: "x", visuals: .webPhotos))
        XCTAssertFalse(section.contains("Visuals:"))
    }

    func testSettingsKeepTheSharedListAddress() throws {
        var settings = AskSettings()
        XCTAssertEqual(settings.personaServerAddress, "")
        settings.personaServerAddress = MCPServerProfile.sharedPersonasLocalURL
        let back = try JSONDecoder().decode(AskSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(back.personaServerAddress, "http://127.0.0.1:8110/mcp")
    }

    // MARK: - Against the real server

    /// Runs only with PERSONAS_MCP_TEST_URL set to a personas-mcp started on a throwaway list.
    func testRoundTripAgainstARunningPersonasServer() async throws {
        guard let url = ProcessInfo.processInfo.environment["PERSONAS_MCP_TEST_URL"] else {
            throw XCTSkip("set PERSONAS_MCP_TEST_URL to a personas-mcp on a throwaway list")
        }
        let remote = AskPersonaRemote(address: url, token: ProcessInfo.processInfo.environment["PERSONAS_MCP_TEST_TOKEN"])
        let starters = try await remote.list()
        XCTAssertEqual(Set(starters.map(\.id)), Set(AskPersona.starters.map(\.id)), "the same six starters, under the same ids")

        // First contact: a persona only this Mac has goes up; a long one proves nothing is cut off.
        let mine = AskPersona(name: "Patent Attorney", instructions: String(repeating: "Cite the claim numbers. ", count: 300))
        try await remote.apply(AskPersonaSync.firstContactPlan(local: AskPersona.starters + [mine], server: starters))
        var shared = try await remote.list()
        XCTAssertEqual(shared.count, 7)
        XCTAssertEqual(shared.first { $0.id == mine.id }?.trimmed, mine.trimmed)

        // An edit and a deletion made here.
        var local = AskSyncHelpers.merged(local: AskPersona.starters + [mine], server: shared)
        let index = try XCTUnwrap(local.firstIndex { $0.id == mine.id })
        local[index].tagline = "Claims first"
        local.removeAll { $0.name == "Global Pundit" }
        let plan = AskPersonaSync.plan(local: local, base: shared)
        XCTAssertEqual((plan.create.count, plan.update.count, plan.delete.count).0, 0)
        XCTAssertEqual(plan.update.map(\.id), [mine.id])
        XCTAssertEqual(plan.delete.count, 1)
        try await remote.apply(plan)
        shared = try await remote.list()
        XCTAssertEqual(shared.count, 6)
        XCTAssertEqual(shared.first { $0.id == mine.id }?.tagline, "Claims first")
        XCTAssertTrue(AskPersonaSync.plan(local: AskPersonaSync.merged(local: local, server: shared), base: shared).isEmpty)

        // Sending a change for one that was deleted elsewhere is not an error.
        var ghost = mine
        ghost.id = UUID()
        try await remote.apply(AskPersonaSync.Plan(update: [ghost], delete: [UUID()]))
    }
}

private enum AskSyncHelpers {
    static func merged(local: [AskPersona], server: [AskPersona]) -> [AskPersona] {
        AskPersonaSync.merged(local: local, server: server)
    }
}
