import Foundation

// The shared personas list: a small MCP server (personas-mcp) that any app on this Mac can
// read and edit. With its address set in Ask Settings, QuickScribe's own list becomes a copy
// of the shared one: changes made here are sent up, and changes made elsewhere come down.
// With no address, or with the server away, Ask goes on using the copy it has.

public extension MCPServerProfile {
    /// Stable ID for the shared personas server, which also keys its token in the Keychain.
    static let sharedPersonasID = UUID(uuidString: "00000000-0000-4000-8000-000000008110")!
    static let sharedPersonasLocalURL = "http://127.0.0.1:8110/mcp"

    static func sharedPersonas(address: String) -> MCPServerProfile {
        MCPServerProfile(id: sharedPersonasID, name: "Shared Personas", address: address, enabled: true)
    }
}

public extension AskPersona {
    /// The form two copies of a persona are compared in. The server trims what it saves, so
    /// a space typed at the end of a line is not a difference worth sending or undoing.
    var trimmed: AskPersona {
        func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return AskPersona(id: id, name: trim(name), tagline: trim(tagline), instructions: trim(instructions), visuals: visuals)
    }

    /// The fields the server takes, for a create or a whole edit.
    var wireFields: [String: Any] {
        let clean = trimmed
        return ["id": id.uuidString, "name": clean.name, "tagline": clean.tagline,
                "instructions": clean.instructions, "visual_policy": visuals.rawValue]
    }

    /// A persona as the server describes it, or nil when it is not one Ask can hold.
    init?(wire: [String: Any]) {
        guard let rawID = wire["id"] as? String, let id = UUID(uuidString: rawID),
              let name = wire["name"] as? String, let instructions = wire["instructions"] as? String else { return nil }
        self.init(
            id: id, name: name,
            tagline: (wire["tagline"] as? String) ?? "",
            instructions: instructions,
            visuals: (wire["visual_policy"] as? String).flatMap(AskPersonaVisuals.init(rawValue:)) ?? .auto
        )
    }
}

public enum AskPersonaSync {
    /// What has to be sent to the server so it matches the list here.
    public struct Plan: Equatable, Sendable {
        public var create: [AskPersona] = []
        public var update: [AskPersona] = []
        public var delete: [UUID] = []

        public var isEmpty: Bool { create.isEmpty && update.isEmpty && delete.isEmpty }
    }

    /// The changes made here since `base`, the server's list as last seen. A persona with no
    /// name or no instructions yet is a draft: the server would refuse it, so it waits here.
    public static func plan(local: [AskPersona], base: [AskPersona]) -> Plan {
        var plan = Plan()
        let baseByID = Dictionary(base.map { ($0.id, $0.trimmed) }, uniquingKeysWith: { first, _ in first })
        let localIDs = Set(local.map(\.id))
        for persona in local where persona.isUsable {
            guard let known = baseByID[persona.id] else {
                plan.create.append(persona)
                continue
            }
            if known != persona.trimmed { plan.update.append(persona) }
        }
        plan.delete = base.map(\.id).filter { !localIDs.contains($0) }
        return plan
    }

    /// The first time the shared list is seen, nothing here is known to it. Personas only
    /// this Mac has are sent up; for the rest the shared list wins.
    public static func firstContactPlan(local: [AskPersona], server: [AskPersona]) -> Plan {
        let serverIDs = Set(server.map(\.id))
        return Plan(create: local.filter { $0.isUsable && !serverIDs.contains($0.id) })
    }

    /// The list to show after the server's has been read. Personas keep the order they had
    /// here, new ones from elsewhere go to the end, and ones deleted elsewhere go. A copy
    /// here that differs from the server's only by spaces stays as typed, and a draft the
    /// server has never seen (or would refuse) stays too.
    public static func merged(local: [AskPersona], server: [AskPersona]) -> [AskPersona] {
        let serverByID = Dictionary(server.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [AskPersona] = []
        var placed = Set<UUID>()
        for persona in local {
            if let remote = serverByID[persona.id] {
                // A copy blanked here is a draft the server would refuse: keep it as typed.
                result.append(remote.trimmed == persona.trimmed || !persona.isUsable ? persona : remote)
                placed.insert(persona.id)
            } else if !persona.isUsable {
                result.append(persona)
            }
        }
        result.append(contentsOf: server.filter { !placed.contains($0.id) })
        return result
    }

    /// The personas in a `list_personas` answer.
    public static func personas(fromListReply text: String) throws -> [AskPersona] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let rows = object["personas"] as? [[String: Any]] else {
            throw MCPError.invalidReply("The personas server's answer was not a list of personas.")
        }
        return rows.compactMap(AskPersona.init(wire:))
    }
}

/// Talks to the shared personas server.
public struct AskPersonaRemote: Sendable {
    public let profile: MCPServerProfile
    public let token: String?
    private let client: MCPClient
    /// A list of long personas is far larger than a tool result meant for a model.
    private static let maxReplyChars = 4_000_000

    public init(address: String, token: String?, client: MCPClient = MCPClient()) {
        self.profile = .sharedPersonas(address: address)
        self.token = token
        self.client = client
    }

    private func call(_ tool: String, _ arguments: [String: Any]) async throws -> String {
        if let problem = profile.addressProblem { throw MCPError.invalidReply(problem) }
        let data = try JSONSerialization.data(withJSONObject: arguments)
        let result = try await client.callTool(
            profile: profile, apiKey: token, name: tool,
            argumentsJSON: String(decoding: data, as: UTF8.self), timeout: 10, maxOutputChars: Self.maxReplyChars
        )
        if result.isError { throw MCPError.invalidReply(result.text) }
        return result.text
    }

    /// The personas offered for written replies. Voice personalities are another app's business.
    public func list() async throws -> [AskPersona] {
        try AskPersonaSync.personas(fromListReply: try await call("list_personas", ["scope": "response"]))
    }

    public func apply(_ plan: AskPersonaSync.Plan) async throws {
        for persona in plan.create {
            do {
                _ = try await call("create_persona", persona.wireFields)
            } catch let error as MCPError where error.message.contains("already exists") {
                // Another app saved one under this id first: make it match instead.
                _ = try await call("update_persona", persona.wireFields)
            }
        }
        for persona in plan.update {
            do {
                _ = try await call("update_persona", persona.wireFields)
            } catch let error as MCPError where error.message.contains("No persona has that id") {
                continue   // deleted elsewhere meanwhile; the next read of the list drops it here
            }
        }
        for id in plan.delete {
            do {
                _ = try await call("delete_persona", ["id": id.uuidString])
            } catch let error as MCPError where error.message.contains("No persona has that id") {
                continue   // already gone
            }
        }
    }
}
