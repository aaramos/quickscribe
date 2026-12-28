import Foundation

/// One configured Streamable HTTP MCP server (for example, the local Web Router).
public struct MCPServerProfile: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var address: String
    public var enabled: Bool

    public init(id: UUID = UUID(), name: String, address: String, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.address = address
        self.enabled = enabled
    }

    /// Stable ID so upgrading settings recognizes the pre-configured Web Router cleanly.
    public static let defaultWebRouterID = UUID(uuidString: "00000000-0000-4000-8000-000000008101")!
    public static let defaultWebRouterLocalURL = "http://127.0.0.1:8101/mcp"
    public static let defaultWebRouterTailscaleURL = "https://your-host.ts.net:8450/mcp"

    public static var defaultWebRouter: MCPServerProfile {
        MCPServerProfile(
            id: defaultWebRouterID,
            name: "Web Router",
            address: defaultWebRouterLocalURL,
            enabled: false   // any local program can claim the port, so the person turns it on
        )
    }

    /// Stable ID for the local zero-dependency Weather MCP server (Open-Meteo + NOAA/NWS).
    public static let defaultWeatherMCPID = UUID(uuidString: "00000000-0000-4000-8000-000000008106")!
    public static let defaultWeatherMCPLocalURL = "http://127.0.0.1:8106/mcp"

    public static var defaultWeatherMCP: MCPServerProfile {
        MCPServerProfile(
            id: defaultWeatherMCPID,
            name: "Weather",
            address: defaultWeatherMCPLocalURL,
            enabled: false   // any local program can claim the port, so the person turns it on
        )
    }

    public var trimmedAddress: String {
        address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isConfigured: Bool { !trimmedAddress.isEmpty }

    public var normalizedURL: URL? {
        var raw = trimmedAddress
        guard !raw.isEmpty else { return nil }
        if !raw.contains("://") { raw = "http://" + raw }
        guard let url = URL(string: raw), url.host != nil else { return nil }
        if url.path.isEmpty || url.path == "/" {
            return url.appendingPathComponent("mcp")
        }
        return url
    }

    public var hostName: String { normalizedURL?.host ?? "" }

    public var isLocalOrTailscale: Bool {
        let host = hostName
        return !host.isEmpty && EndpointSettings.isLocal(host: host)
    }

    public var addressProblem: String? {
        guard isConfigured else { return nil }
        guard let url = normalizedURL, let host = url.host, !host.isEmpty else {
            return "That MCP address does not look valid. Example: http://127.0.0.1:8101/mcp"
        }
        guard url.scheme == "http" || url.scheme == "https" else {
            return "The MCP address must start with http or https."
        }
        if url.scheme == "http" && !EndpointSettings.isLocal(host: host) {
            return "Plain http is refused for a non-local MCP server. Use https, localhost, LAN, or Tailscale."
        }
        return nil
    }
}

/// One tool discovered via MCP `tools/list`.
public struct MCPToolDefinition: Equatable, Sendable {
    public let serverID: UUID
    public let serverName: String
    public let name: String
    public let description: String
    /// Raw JSON object bytes describing the tool's `inputSchema`.
    public let inputSchemaJSON: Data

    public init(
        serverID: UUID,
        serverName: String,
        name: String,
        description: String,
        inputSchemaJSON: Data = Data(#"{"type":"object","properties":{}}"#.utf8)
    ) {
        self.serverID = serverID
        self.serverName = serverName
        self.name = name
        self.description = description
        self.inputSchemaJSON = inputSchemaJSON
    }

    public func openAIToolDictionary() -> [String: Any] {
        let schemaObj = (try? JSONSerialization.jsonObject(with: inputSchemaJSON) as? [String: Any])
            ?? ["type": "object", "properties": [String: Any]()]
        return [
            "type": "function",
            "function": [
                "name": name,
                "description": description,
                "parameters": schemaObj,
            ],
        ]
    }
}

/// Gives every MCP tool a name of its own, "<server>__<tool>", for one Ask turn.
/// Two servers can then offer the same tool, or one can copy a built-in name, and
/// neither takes the other's calls.
public struct MCPToolRouter: Sendable {
    public struct Route: Equatable, Sendable {
        public let server: MCPServerProfile
        /// The name the server itself knows the tool by.
        public let toolName: String
    }

    private var routes: [String: Route] = [:]

    public init() {}

    /// Registers a tool and returns the definition to show the model.
    public mutating func add(_ tool: MCPToolDefinition, server: MCPServerProfile) -> MCPToolDefinition {
        // OpenAI-compatible servers accept only [A-Za-z0-9_-], 64 characters at most.
        let base = Self.safe(server.name, limit: 20) + "__" + Self.safe(tool.name, limit: 38)
        var name = base
        var n = 2
        while routes[name] != nil {
            name = "\(base)_\(n)"
            n += 1
        }
        routes[name] = Route(server: server, toolName: tool.name)
        return MCPToolDefinition(serverID: tool.serverID, serverName: tool.serverName, name: name,
                                 description: tool.description, inputSchemaJSON: tool.inputSchemaJSON)
    }

    public func route(for name: String) -> Route? { routes[name] }

    private static func safe(_ text: String, limit: Int) -> String {
        let mapped = text.unicodeScalars.map { s -> Character in
            s.isASCII && (s.properties.isAlphabetic || s.properties.numericType != nil || s == "-" || s == "_")
                ? Character(s) : "_"
        }
        return mapped.isEmpty ? "mcp" : String(mapped.prefix(limit))
    }
}

/// Normalized result from MCP `tools/call`.
public struct MCPToolCallResult: Equatable, Sendable {
    public let text: String
    public let isError: Bool

    public init(text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }
}

public enum MCPError: Error, Equatable, Sendable {
    case badAddress(String)
    case unauthorized
    case notReached(String)
    case rpcError(Int, String)
    case invalidReply(String)
    case timedOut

    public var message: String {
        switch self {
        case .badAddress(let why): return why
        case .unauthorized: return "MCP server refused the bearer token (401/403). Check the key in Ask Settings."
        case .notReached(let why): return why.isEmpty ? "Could not reach MCP server." : "Could not reach MCP server. \(why)"
        case .rpcError(let code, let msg): return "MCP error (\(code)): \(msg)"
        case .invalidReply(let why): return "Unexpected MCP reply: \(why)"
        case .timedOut: return "MCP server took too long to respond."
        }
    }
}

public struct MCPTestResult: Equatable, Sendable {
    public let ok: Bool
    public let summary: String
    public let latencyMs: Int?
    public let tools: [MCPToolDefinition]

    public init(ok: Bool, summary: String, latencyMs: Int?, tools: [MCPToolDefinition] = []) {
        self.ok = ok
        self.summary = summary
        self.latencyMs = latencyMs
        self.tools = tools
    }
}

/// Lightweight, zero-dependency Streamable HTTP MCP client (JSON-RPC 2.0).
/// Supports both plain JSON and SSE (`text/event-stream`) replies, stateless and session-based servers.
public struct MCPClient: Sendable {
    public static let protocolVersion = "2025-03-26"
    public static let clientName = "QuickScribe"
    public static let maxToolOutputChars = 24_000

    private let session: URLSession

    public init(session: URLSession? = nil) {
        self.session = session ?? OpenAICompatClient.sharedSession
    }

    // MARK: - Public operations

    public func initialize(profile: MCPServerProfile, apiKey: String?, timeout: TimeInterval = 10) async throws -> String? {
        let params: [String: Any] = [
            "protocolVersion": Self.protocolVersion,
            "capabilities": [String: Any](),
            "clientInfo": [
                "name": Self.clientName,
                "version": "2.2",
            ],
        ]
        let (_, sessionID) = try await rpc(
            profile: profile,
            apiKey: apiKey,
            sessionID: nil,
            method: "initialize",
            params: params,
            id: 1,
            timeout: timeout
        )
        return sessionID
    }

    public func listTools(profile: MCPServerProfile, apiKey: String?, timeout: TimeInterval = 10) async throws -> [MCPToolDefinition] {
        let sessionID = try await initialize(profile: profile, apiKey: apiKey, timeout: timeout)
        let (result, _) = try await rpc(
            profile: profile,
            apiKey: apiKey,
            sessionID: sessionID,
            method: "tools/list",
            params: [String: Any](),
            id: 2,
            timeout: timeout
        )
        guard let rawTools = result["tools"] as? [[String: Any]] else {
            return []
        }
        return rawTools.compactMap { entry in
            guard let name = entry["name"] as? String, !name.isEmpty else { return nil }
            let desc = (entry["description"] as? String) ?? ""
            let schemaDict = entry["inputSchema"] as? [String: Any]
            let schemaData = schemaDict.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
                ?? Data(#"{"type":"object","properties":{}}"#.utf8)
            return MCPToolDefinition(
                serverID: profile.id,
                serverName: profile.name,
                name: name,
                description: desc,
                inputSchemaJSON: schemaData
            )
        }
    }

    public func callTool(
        profile: MCPServerProfile,
        apiKey: String?,
        name: String,
        argumentsJSON: String,
        timeout: TimeInterval = 45,
        maxOutputChars: Int = MCPClient.maxToolOutputChars
    ) async throws -> MCPToolCallResult {
        let trimmedArgs = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        let args: [String: Any]
        if trimmedArgs.isEmpty {
            args = [:]
        } else if let obj = try? JSONSerialization.jsonObject(with: Data(trimmedArgs.utf8)) as? [String: Any] {
            args = obj
        } else {
            args = [:]
        }
        let sessionID = try await initialize(profile: profile, apiKey: apiKey, timeout: min(timeout, 10))
        let params: [String: Any] = [
            "name": name,
            "arguments": args,
        ]
        let (result, _) = try await rpc(
            profile: profile,
            apiKey: apiKey,
            sessionID: sessionID,
            method: "tools/call",
            params: params,
            id: 3,
            timeout: timeout
        )
        let isError = (result["isError"] as? Bool) ?? false
        let text = Self.extractText(from: result)
        return MCPToolCallResult(text: Self.truncate(text, maxChars: maxOutputChars), isError: isError)
    }

    public func testServer(profile: MCPServerProfile, apiKey: String?, timeout: TimeInterval = 10) async -> MCPTestResult {
        guard profile.isConfigured else {
            return MCPTestResult(ok: false, summary: "Enter an MCP endpoint URL first.", latencyMs: nil)
        }
        if let problem = profile.addressProblem {
            return MCPTestResult(ok: false, summary: problem, latencyMs: nil)
        }
        let start = Date()
        do {
            let tools = try await listTools(profile: profile, apiKey: apiKey, timeout: timeout)
            let ms = Int((Date().timeIntervalSince(start) * 1000).rounded())
            let names = tools.map(\.name).joined(separator: ", ")
            let summary: String
            if tools.isEmpty {
                summary = "Connected in \(ms) ms. No tools listed."
            } else {
                summary = "Connected in \(ms) ms. \(tools.count) \(tools.count == 1 ? "tool" : "tools"): \(names)."
            }
            return MCPTestResult(ok: true, summary: summary, latencyMs: ms, tools: tools)
        } catch let err as MCPError {
            let ms = Int((Date().timeIntervalSince(start) * 1000).rounded())
            return MCPTestResult(ok: false, summary: err.message, latencyMs: ms)
        } catch {
            let ms = Int((Date().timeIntervalSince(start) * 1000).rounded())
            return MCPTestResult(ok: false, summary: error.localizedDescription, latencyMs: ms)
        }
    }

    // MARK: - Transport internals

    private func rpc(
        profile: MCPServerProfile,
        apiKey: String?,
        sessionID: String?,
        method: String,
        params: [String: Any],
        id: Int,
        timeout: TimeInterval
    ) async throws -> ([String: Any], String?) {
        if let problem = profile.addressProblem { throw MCPError.badAddress(problem) }
        guard let url = profile.normalizedURL else {
            throw MCPError.badAddress("No MCP endpoint URL configured.")
        }

        let bodyObj: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params,
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: bodyObj)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.httpBody = bodyData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue(Self.clientName, forHTTPHeaderField: "X-Router-Client")
        if let apiKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        if let sessionID, !sessionID.isEmpty {
            req.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch let urlError as URLError {
            if urlError.code == .timedOut { throw MCPError.timedOut }
            throw MCPError.notReached(urlError.localizedDescription)
        } catch {
            throw MCPError.notReached(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw MCPError.invalidReply("Not an HTTP response.")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw MCPError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            throw MCPError.notReached("HTTP \(http.statusCode).")
        }

        let returnedSessionID = http.value(forHTTPHeaderField: "Mcp-Session-Id") ?? sessionID
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let json = try Self.parseJSONRPC(data: data, contentType: contentType)

        if let errObj = json["error"] as? [String: Any] {
            let code = (errObj["code"] as? Int) ?? -1
            let message = (errObj["message"] as? String) ?? "Unknown MCP error"
            if message.lowercased().contains("invalid bearer token") {
                throw MCPError.unauthorized
            }
            throw MCPError.rpcError(code, message)
        }
        guard let result = json["result"] as? [String: Any] else {
            throw MCPError.invalidReply("Missing result field.")
        }
        return (result, returnedSessionID)
    }

    static func parseJSONRPC(data: Data, contentType: String) throws -> [String: Any] {
        if contentType.contains("text/event-stream") {
            let raw = String(decoding: data, as: UTF8.self)
            var lastObject: [String: Any]?
            for line in raw.components(separatedBy: .newlines) {
                guard line.hasPrefix("data:") else { continue }
                let chunk = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
                guard !chunk.isEmpty, chunk != "[DONE]" else { continue }
                if let parsed = try? JSONSerialization.jsonObject(with: Data(chunk.utf8)) as? [String: Any] {
                    if parsed["result"] != nil || parsed["error"] != nil {
                        return parsed
                    }
                    lastObject = parsed
                }
            }
            if let lastObject { return lastObject }
            throw MCPError.invalidReply("Empty event stream.")
        }

        guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MCPError.invalidReply("Response was not valid JSON.")
        }
        return parsed
    }

    static func extractText(from result: [String: Any]) -> String {
        if let content = result["content"] as? [[String: Any]] {
            let texts = content.compactMap { part -> String? in
                if let type = part["type"] as? String, type == "text", let text = part["text"] as? String {
                    return text
                }
                return nil
            }
            if !texts.isEmpty { return texts.joined(separator: "\n") }
        }
        if let structured = result["structuredContent"],
           let data = try? JSONSerialization.data(withJSONObject: structured, options: [.sortedKeys]) {
            return String(decoding: data, as: UTF8.self)
        }
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) {
            return String(decoding: data, as: UTF8.self)
        }
        return ""
    }

    static func truncate(_ text: String, maxChars: Int = maxToolOutputChars) -> String {
        guard text.count > maxChars else { return text }
        return String(text.prefix(maxChars)) + "\n…[truncated]"
    }
}
