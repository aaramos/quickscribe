import AppKit
import SwiftUI
import XCTest
@testable import QuickScribe
@testable import QuickScribeCore

final class AskPaneResizeTests: XCTestCase {
    private let frame = NSRect(x: 100, y: 200, width: 580, height: 540)
    private let least = NSSize(width: 440, height: 240)

    func testDraggingTheBottomUpShortensTheWindowAndKeepsItsTop() {
        let r = AskPaneResizeEdge.bottom.resized(frame, dx: 50, dy: 200, minSize: least)
        XCTAssertEqual(r, NSRect(x: 100, y: 400, width: 580, height: 340))
        XCTAssertEqual(AskPaneResizeEdge.bottom.resized(frame, dx: 0, dy: -100, minSize: least).height, 640)
    }

    func testCornersChangeBothSizesAndKeepTheOppositeCorner() {
        let right = AskPaneResizeEdge.bottomRight.resized(frame, dx: -60, dy: 100, minSize: least)
        XCTAssertEqual(right, NSRect(x: 100, y: 300, width: 520, height: 440))
        let left = AskPaneResizeEdge.bottomLeft.resized(frame, dx: 60, dy: 100, minSize: least)
        XCTAssertEqual(left, NSRect(x: 160, y: 300, width: 520, height: 440))
    }

    func testNoEdgeGoesBelowTheSmallestSizeOrMovesTheTop() {
        for edge in AskPaneResizeEdge.allCases {
            let r = edge.resized(frame, dx: edge == .bottomLeft ? 900 : -900, dy: 900, minSize: least)
            XCTAssertEqual(r.height, least.height)
            XCTAssertEqual(r.maxY, frame.maxY)
            if edge != .bottom { XCTAssertEqual(r.width, least.width) }
        }
    }

    /// The real window: its limits survive SwiftUI, and the grab areas are what a click hits.
    @MainActor
    func testTheAskWindowKeepsItsLimitsAndHasGrabAreasAlongTheBottom() throws {
        let suite = "qs-pane-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AskSettingsStore(defaults: defaults, secrets: MemoryProfileSecrets())
        // Nothing listens on this port, so the turn just waits; the view shows the answer window.
        let llm = AskServerProfile(name: "Local", address: "http://127.0.0.1:1/v1", defaultModel: "m")
        store.save(AskSettings(enabled: true, servers: [llm], activeServerID: llm.id, activeModel: "m",
                               mcpServers: [], mcpToolsEnabled: false))
        let controller = AskController(store: store)
        let pane = AskPaneController(controller: controller)
        controller.onStateChanged = nil // keeps the window off the screen
        let window = try XCTUnwrap(NSApp.windows.last { $0.title == "QuickScribe Ask" })
        let content = try XCTUnwrap(window.contentView)
        window.setFrame(NSRect(x: 0, y: 0, width: 580, height: 300), display: false)
        controller.sendTypedFollowUp("Hello")
        controller.expand()
        XCTAssertEqual(controller.model.state, .streaming)
        content.layoutSubtreeIfNeeded()
        for height in [540.0, 240, 300] {
            window.setFrame(NSRect(x: 0, y: 0, width: 580, height: height), display: false)
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(window.frame.height, height)
        }

        XCTAssertEqual(window.minSize, AskPaneController.minPaneSize)
        for (x, edge) in [(290.0, AskPaneResizeEdge.bottom), (8, .bottomLeft), (572, .bottomRight)] {
            let hit = content.hitTest(NSPoint(x: x, y: 7)) // superview coordinates: from the bottom
            XCTAssertEqual((hit as? AskPaneResizeHandle.HandleView)?.edge, edge, "at \(x): \(String(describing: hit))")
        }
        if let png = ProcessInfo.processInfo.environment["QS_PANE_PNG"],
           let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: png))
        }
        controller.close()
        withExtendedLifetime(pane) {}
    }
}
