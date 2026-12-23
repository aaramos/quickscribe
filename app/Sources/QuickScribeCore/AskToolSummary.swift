import Foundation

/// Deduplicated group of matching tool calls for compact disclosure display.
public struct AskToolActivityGroup: Identifiable, Equatable, Sendable {
    public let id: String
    public let toolName: String
    public let displayLabel: String
    public let count: Int
    public let isRunning: Bool
    public let isError: Bool

    public init(
        id: String,
        toolName: String,
        displayLabel: String,
        count: Int,
        isRunning: Bool,
        isError: Bool
    ) {
        self.id = id
        self.toolName = toolName
        self.displayLabel = displayLabel
        self.count = count
        self.isRunning = isRunning
        self.isError = isError
    }
}

/// Aggregated summary of a turn's tool activity so the conversation pane stays calm.
public struct AskToolActivitySummary: Equatable, Sendable {
    public let totalCount: Int
    public let runningCount: Int
    public let succeededCount: Int
    public let failedCount: Int
    public let activeLabel: String?
    public let groups: [AskToolActivityGroup]
    public let collapsedHeadline: String

    public init(activities: [AskToolActivity]) {
        self.totalCount = activities.count
        self.runningCount = activities.filter(\.isRunning).count
        self.failedCount = activities.filter { !$0.isRunning && $0.isError }.count
        self.succeededCount = activities.filter { !$0.isRunning && !$0.isError }.count
        self.activeLabel = activities.last(where: \.isRunning)?.displayLabel

        struct GroupKey: Hashable {
            let toolName: String
            let displayLabel: String
            let isRunning: Bool
            let isError: Bool
        }

        var order: [GroupKey] = []
        var counts: [GroupKey: Int] = [:]
        for act in activities {
            let key = GroupKey(
                toolName: act.toolName,
                displayLabel: act.displayLabel,
                isRunning: act.isRunning,
                isError: act.isError
            )
            if counts[key] == nil {
                order.append(key)
                counts[key] = 1
            } else {
                counts[key, default: 0] += 1
            }
        }

        self.groups = order.enumerated().map { idx, key in
            AskToolActivityGroup(
                id: "\(idx)-\(key.toolName)-\(key.isRunning)-\(key.isError)-\(key.displayLabel)",
                toolName: key.toolName,
                displayLabel: key.displayLabel,
                count: counts[key] ?? 1,
                isRunning: key.isRunning,
                isError: key.isError
            )
        }

        let hasWebTool = activities.contains { Self.isWebTool($0.toolName) }
        if runningCount > 0 {
            let completed = totalCount - runningCount
            let label = activeLabel ?? "Using tools…"
            if totalCount > 1 {
                self.collapsedHeadline = "\(label) · \(completed) of \(totalCount)"
            } else {
                self.collapsedHeadline = label
            }
        } else if succeededCount == 0 && failedCount > 0 {
            if hasWebTool {
                self.collapsedHeadline = failedCount == 1 ? "Web lookup failed" : "\(failedCount) web lookups failed"
            } else {
                self.collapsedHeadline = failedCount == 1 ? "Tool call failed" : "\(failedCount) tool calls failed"
            }
        } else if hasWebTool {
            let noun = succeededCount == 1 ? "source" : "sources"
            self.collapsedHeadline = "Used \(succeededCount) web \(noun)"
        } else {
            let noun = succeededCount == 1 ? "tool" : "tools"
            self.collapsedHeadline = "Used \(succeededCount) \(noun)"
        }
    }

    private static func isWebTool(_ name: String) -> Bool {
        name == "web_search" || name == "web_scrape" || name == "web_crawl" || name.hasPrefix("web_")
    }
}
