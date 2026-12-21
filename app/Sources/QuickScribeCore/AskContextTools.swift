import Foundation

/// Resolved user location attached to Ask context and returned by `get_my_location`.
public struct AskLocationInfo: Equatable, Sendable {
    public let city: String
    public let region: String
    public let country: String
    public let latitude: Double?
    public let longitude: Double?
    public let timezoneID: String?
    public let source: String

    public init(
        city: String,
        region: String = "",
        country: String = "",
        latitude: Double? = nil,
        longitude: Double? = nil,
        timezoneID: String? = nil,
        source: String
    ) {
        self.city = city
        self.region = region
        self.country = country
        self.latitude = latitude
        self.longitude = longitude
        self.timezoneID = timezoneID
        self.source = source
    }

    public var displayName: String {
        let parts = [city, region, country]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.joined(separator: ", ")
    }

    public var promptDescription: String {
        var text = displayName.isEmpty ? "Unknown location" : displayName
        if let latitude, let longitude {
            text += String(format: " (lat %.4f, lon %.4f)", latitude, longitude)
        }
        return text
    }
}

/// Pure, zero-dependency formatting and local execution for QuickScribe Ask's Time & Location tools.
public enum AskLocalContextFormatter {
    public static let localServerID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    public static let timeToolName = "get_current_time"
    public static let locationToolName = "get_my_location"

    public static func currentTimeSummary(date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = timeZone
        df.dateFormat = "EEEE, MMMM d, yyyy 'at' h:mm a zzz"
        let iso = ISO8601DateFormatter()
        iso.timeZone = timeZone
        iso.formatOptions = [.withInternetDateTime]
        return "\(df.string(from: date)) (\(timeZone.identifier), ISO: \(iso.string(from: date)))"
    }

    public static func systemContextBlock(
        date: Date = Date(),
        timeZone: TimeZone = .current,
        location: AskLocationInfo?
    ) -> String {
        var lines = [
            "Current user context:",
            "- Local time: \(currentTimeSummary(date: date, timeZone: timeZone))",
        ]
        if let location, !location.displayName.isEmpty || (location.latitude != nil && location.longitude != nil) {
            lines.append("- User location: \(location.promptDescription) [source: \(location.source)]")
        }
        return lines.joined(separator: "\n")
    }

    public static func builtInTools(shareTimeAndLocation: Bool) -> [MCPToolDefinition] {
        guard shareTimeAndLocation else { return [] }
        let timeSchema = Data(#"""
        {
          "type": "object",
          "properties": {
            "timezone": {
              "type": "string",
              "description": "Optional IANA timezone (e.g. 'America/New_York', 'Asia/Tokyo', 'UTC') or common abbreviation (e.g. 'EST', 'PST', 'GMT'). Defaults to the user's local timezone."
            }
          }
        }
        """#.utf8)
        let locationSchema = Data(#"{"type":"object","properties":{}}"#.utf8)
        return [
            MCPToolDefinition(
                serverID: localServerID,
                serverName: "This Mac",
                name: timeToolName,
                description: "Get the current date, time, day of week, and timezone on the user's Mac or in a requested timezone.",
                inputSchemaJSON: timeSchema
            ),
            MCPToolDefinition(
                serverID: localServerID,
                serverName: "This Mac",
                name: locationToolName,
                description: "Get the user's current city/region, coordinates, and timezone so weather and local questions can use it.",
                inputSchemaJSON: locationSchema
            ),
        ]
    }

    public static func executeTimeTool(
        argumentsJSON: String,
        now: Date = Date(),
        defaultTimeZone: TimeZone = .current
    ) -> MCPToolCallResult {
        let obj = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8)) as? [String: Any]) ?? [:]
        let requested = (obj["timezone"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if requested.isEmpty {
            return MCPToolCallResult(text: "Current local time: \(currentTimeSummary(date: now, timeZone: defaultTimeZone))")
        }
        if let tz = resolveTimeZone(requested) {
            return MCPToolCallResult(text: "Current time in \(tz.identifier): \(currentTimeSummary(date: now, timeZone: tz))")
        }
        return MCPToolCallResult(
            text: "Unknown timezone '\(requested)'. Local time is: \(currentTimeSummary(date: now, timeZone: defaultTimeZone))",
            isError: true
        )
    }

    public static func formatLocationToolResult(_ location: AskLocationInfo?) -> MCPToolCallResult {
        guard let location else {
            return MCPToolCallResult(
                text: "User location is unavailable right now. You can ask the user for their city or set a location override in Ask Settings.",
                isError: true
            )
        }
        var lines = ["User location: \(location.promptDescription)"]
        if let tz = location.timezoneID, !tz.isEmpty {
            lines.append("Timezone: \(tz)")
        }
        lines.append("Source: \(location.source)")
        return MCPToolCallResult(text: lines.joined(separator: "\n"))
    }

    private static func resolveTimeZone(_ raw: String) -> TimeZone? {
        if let exact = TimeZone(identifier: raw) { return exact }
        let upper = raw.uppercased()
        let abbrevMap: [String: String] = [
            "UTC": "UTC",
            "GMT": "GMT",
            "PST": "America/Los_Angeles",
            "PDT": "America/Los_Angeles",
            "PT": "America/Los_Angeles",
            "MST": "America/Denver",
            "MDT": "America/Denver",
            "MT": "America/Denver",
            "CST": "America/Chicago",
            "CDT": "America/Chicago",
            "CT": "America/Chicago",
            "EST": "America/New_York",
            "EDT": "America/New_York",
            "ET": "America/New_York",
            "BST": "Europe/London",
            "CET": "Europe/Paris",
            "JST": "Asia/Tokyo",
        ]
        if let mapped = abbrevMap[upper], let tz = TimeZone(identifier: mapped) {
            return tz
        }
        if let byAbbr = TimeZone(abbreviation: upper) {
            return byAbbr
        }
        let lower = raw.lowercased()
        if let matched = TimeZone.knownTimeZoneIdentifiers.first(where: { $0.lowercased() == lower }) {
            return TimeZone(identifier: matched)
        }
        return nil
    }
}
