import AppKit
import SwiftUI
import XCTest
@testable import QuickScribe
@testable import QuickScribeCore

/// Reconstructs the Ask conversation page from a real wide-table web-research turn,
/// verifies parsing and summary counts, and optionally renders light/dark/compact snapshots
/// when `QS_ASK_SHOTS` is set to an output directory.
@MainActor
final class AskPresentationShotsTests: XCTestCase {
    private static let sampleResponse = """
    I found and checked the candidates against your **past-12-months requirement: December 22, 2025–December 22, 2026**. I'm limiting this to self-hostable, open-weight models—not cloud-only APIs.

    **Mac note:** Apple Silicon uses unified memory rather than separate VRAM, so the table includes practical Mac memory requirements alongside GPU VRAM.

    | # | Model and release | Description and strengths | Size | Memory needed / Mac suitability |
    | --- | --- | --- | --- | --- |
    | **1** | **[FLUX.2 Klein 4B](https://bfl.ai/models/flux-2-klein)** — Jan. 2026 | Fast text-to-image generation and editing with strong realism and prompt following. The Apache-2.0 4B version runs locally in seconds. | 4B (~8 GB BF16) | 8–12 GB VRAM / **16 GB+ Mac** (comfortable) |
    | **2** | **[Ideogram 4.6 Dev](https://huggingface.co/ideogram-ai/Ideogram-4.6-dev)** — Dec. 9, 2026 | Excellent for precise editing, multiple reference images, lettering and preserving subject identity across variations. | 12B (~24 GB) | 16–24 GB VRAM / **32 GB+ Mac** (Q4/Q8) |
    | **3** | **[Ming-Image 0.2 Design](https://huggingface.co/inclusionAI/Ming-Image-0.2-Design)** — Nov. 25, 2026 | Strong for design-oriented images, complex compositions, lighting and typography-heavy layouts. | 14B (~28 GB) | 20–28 GB VRAM / **36 GB+ Mac** |
    | **4** | **[Qwen Image 2.1](https://huggingface.co/Qwen/Qwen-Image-2.1)** — Sept. 20, 2026 | Good realism, typography and portrait lighting; supports editing with up to ten reference images in one prompt. | 20B (~40 GB) | 24–32 GB VRAM / **48 GB+ Mac** |
    | **5** | **[GLM-Image](https://huggingface.co/zai-org/GLM-Image)** — Jan. 2026 | Particularly accurate for text rendering, diagrams, information-dense images and semantic instruction following. | 9B (~18 GB) | 12–16 GB VRAM / **24 GB+ Mac** |
    | **6** | **[LTX-2.5](https://huggingface.co/Lightricks/LTX-2.5)** — Aug. 11, 2026 | High-fidelity video with synchronized audio, native multishot generation and text/image/video inputs. | 19B (~38 GB) | 32–48 GB VRAM / **64 GB+ Mac** |
    | **7** | **[Helios](https://github.com/PKU-YuanGroup/Helios)** — Mar. 4, 2026 | Strong temporal coherence for minute-scale video. Supports text-, image- and video-to-video workflows. | 14B (~28 GB) | 24–32 GB VRAM / **48 GB+ Mac** |
    | **8** | **[SkyReels V3](https://github.com/shangquan-design/SkyReels-V3)** — Jan. 29, 2026 | Excellent for reference-to-video, extending existing footage and talking avatars with consistent framing. | 14B (~28 GB) | 24–32 GB VRAM / **48 GB+ Mac** |
    | **9** | **[MiniMax H3](https://huggingface.co/MiniMaxAI/MiniMax-H3)** — Aug. 2026 | Produces video with native stereo audio, up to approximately 15 seconds, with text/image conditioning. | 24B (~48 GB) | 40–48 GB VRAM / **64 GB+ Mac** |
    | **10** | **[EdenLive](https://www.tripo3d.ai/research/edenlive)** — Oct. 2026 | Open-source real-time generative renderer that restyles game footage, video or 3D blockouts. More specialized. | 7B (~14 GB) | 12–16 GB VRAM / **24 GB+ Mac** |

    ### Best choices for your Mac

    - **Best overall: FLUX.2 Klein 4B** — easiest to run locally, fast and permissively licensed.
    - **Best editing accuracy: Ideogram 4.6 Dev.**
    - **Best for text-heavy images: GLM-Image** or **Ming-Image 0.2 Design.**
    - **Best video quality: LTX-2.5**, provided your Mac has at least 64 GB unified memory.
    - **Best for reference-based video: SkyReels V3.**

    Memory figures are practical estimates unless identified as official; resolution, quantization and CPU offloading can change them substantially. I excluded popular models such as **Z-Image Turbo** (November 2025), **HunyuanVideo 1.5** (November 2025) and **Wan 2.2** (July 2025) because they fall outside your strict one-year window.
    """

    private static let sampleActivities: [AskToolActivity] = [
        AskToolActivity(toolName: "web_crawl", displayLabel: "Crawling: huggingface.co", isRunning: false, isError: true),
        AskToolActivity(toolName: "web_crawl", displayLabel: "Crawling: huggingface.co", isRunning: false, isError: true),
        AskToolActivity(toolName: "web_crawl", displayLabel: "Crawling: github.com", isRunning: false, isError: true),
        AskToolActivity(toolName: "web_crawl", displayLabel: "Crawling: github.com", isRunning: false, isError: true),
        AskToolActivity(toolName: "web_search", displayLabel: "Searching: \"Qwen Image 2.1 release open weight…\"", isRunning: false, isError: false),
        AskToolActivity(toolName: "web_search", displayLabel: "Searching: \"Z-Image Turbo release date Decembe…\"", isRunning: false, isError: false),
        AskToolActivity(toolName: "web_search", displayLabel: "Searching: \"GLM-Image official GitHub zai-org …\"", isRunning: false, isError: false),
        AskToolActivity(toolName: "web_scrape", displayLabel: "Reading: huggingface.co", isRunning: false, isError: false),
        AskToolActivity(toolName: "web_scrape", displayLabel: "Reading: huggingface.co", isRunning: false, isError: false),
        AskToolActivity(toolName: "web_scrape", displayLabel: "Reading: huggingface.co", isRunning: false, isError: false),
        AskToolActivity(toolName: "web_scrape", displayLabel: "Reading: github.com", isRunning: false, isError: false),
        AskToolActivity(toolName: "web_scrape", displayLabel: "Reading: github.com", isRunning: false, isError: false),
        AskToolActivity(toolName: "web_scrape", displayLabel: "Reading: bfl.ai", isRunning: false, isError: false),
        AskToolActivity(toolName: "web_scrape", displayLabel: "Reading: huggingface.co", isRunning: false, isError: false),
        AskToolActivity(toolName: "web_scrape", displayLabel: "Reading: huggingface.co", isRunning: false, isError: false),
        AskToolActivity(toolName: "web_scrape", displayLabel: "Reading: huggingface.co", isRunning: false, isError: false),
    ]

    func testRefactoredPresentationParsesAndRendersSnapshots() async throws {
        // 1. Verify parser and tool summary on the exact screenshot content.
        let blocks = MarkdownBlockParser.parse(Self.sampleResponse)
        XCTAssertEqual(blocks.count, 3)
        guard case .table(let headers, let alignments, let rows) = blocks[1] else {
            return XCTFail("Expected table block at index 1, got \(blocks[1])")
        }
        XCTAssertEqual(headers.count, 5)
        XCTAssertEqual(alignments.count, 5)
        XCTAssertEqual(rows.count, 10)

        let summary = AskToolActivitySummary(activities: Self.sampleActivities)
        XCTAssertEqual(summary.totalCount, 16)
        XCTAssertEqual(summary.succeededCount, 12)
        XCTAssertEqual(summary.failedCount, 4)
        XCTAssertEqual(summary.collapsedHeadline, "Used 12 web sources")

        // 2. Verify responsive table layout math on wide vs compact panes.
        let wideLayout = TableColumnLayout.computeWidths(headers: headers, rows: rows, availableWidth: 920)
        XCTAssertFalse(wideLayout.needsHorizontalScroll)
        XCTAssertEqual(wideLayout.widths.reduce(0, +), 920, accuracy: 2.0)

        let compactLayout = TableColumnLayout.computeWidths(headers: headers, rows: rows, availableWidth: 540)
        XCTAssertTrue(compactLayout.needsHorizontalScroll)

        // 3. Optionally render real SwiftUI snapshots when QS_ASK_SHOTS is set.
        guard let folder = ProcessInfo.processInfo.environment["QS_ASK_SHOTS"], !folder.isEmpty else {
            return
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

        let suiteName = "quickscribe.tests.askshots.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AskSettingsStore(defaults: defaults, secrets: MemorySecretStore())
        var initialSettings = AskSettings()
        initialSettings.mcpToolsEnabled = true
        initialSettings.mcpServers = [
            MCPServerProfile(name: "Web Router", address: "http://127.0.0.1:9000/mcp", enabled: true),
        ]
        store.save(initialSettings)

        let controller = AskController(store: store)
        var conv = AskConversationState(activeThinking: .medium)
        var turn = AskTurn(
            rawTranscript: "what are the best open weight image and video models released in the past 12 months that run on mac",
            sentPrompt: "What are the best self-hostable open-weight image and video generation models released in the past 12 months (Dec 2025–Dec 2026), and how well do they run on Mac?",
            response: Self.sampleResponse,
            toolActivities: Self.sampleActivities,
            isIncomplete: false,
            isStreaming: false,
            wasEnhanced: true,
            serverName: "Local Server",
            modelName: "NemoChonk-Nano-95B-A12B",
            thinkingLevel: .medium,
            telemetry: AskResponseTelemetry(
                promptTokens: 4820,
                completionTokens: 17616,
                totalTokens: 22436,
                reasoningTokens: 14114,
                estimatedOutputTokens: 0,
                timeToFirstTokenSeconds: 1.9,
                generationDurationSeconds: 206,
                totalDurationSeconds: 330,
                serverTokensPerSecond: 85.5
            ),
            thinkingText: "Checking each candidate release date against December 22, 2025 to December 22, 2026 and estimating Apple Silicon unified memory requirements.",
            isThinking: false,
            thinkingDurationSeconds: 172
        )
        turn.isStreaming = false
        conv.turns = [turn]
        conv.state = .done
        conv.activeThinking = .medium

        controller.loadStateForTesting(conv, serverName: "Local Server", modelName: "NemoChonk-Nano-95B-A12B")

        try renderSnapshot(
            controller: controller,
            size: NSSize(width: 960, height: 1380),
            appearance: .aqua,
            to: "\(folder)/ask-refactored-light.png"
        )
        try renderSnapshot(
            controller: controller,
            size: NSSize(width: 960, height: 1380),
            appearance: .darkAqua,
            to: "\(folder)/ask-refactored-dark.png"
        )
        try renderSnapshot(
            controller: controller,
            size: NSSize(width: 580, height: 860),
            appearance: .aqua,
            to: "\(folder)/ask-refactored-compact.png"
        )
    }

    private func renderSnapshot(
        controller: AskController,
        size: NSSize,
        appearance: NSAppearance.Name,
        to path: String
    ) throws {
        let nsAppearance = NSAppearance(named: appearance)
        let colorScheme: ColorScheme = appearance == .darkAqua ? .dark : .light

        let rootView = AskConversationPaneView(controller: controller, onRequestFocus: {})
            .environment(\.colorScheme, colorScheme)
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))

        let hosting = NSHostingView(rootView: rootView)
        hosting.appearance = nsAppearance
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.sizingOptions = []

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.appearance = nsAppearance
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.contentView = hosting
        window.display()

        // Pump the run loop so SwiftUI .onGeometryChange fires and TableBlockView settles.
        for _ in 0..<4 {
            hosting.needsLayout = true
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        }
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()

        guard let contentView = window.contentView else {
            throw NSError(domain: "AskPresentationShotsTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing contentView"])
        }
        let scale: CGFloat = 2
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        rep.size = size
        contentView.cacheDisplay(in: contentView.bounds, to: rep)

        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "AskPresentationShotsTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "PNG encoding failed"])
        }
        try png.write(to: URL(fileURLWithPath: path))
        window.orderOut(nil)
    }
}

private final class MemorySecretStore: ProfileSecretStoring, @unchecked Sendable {
    private var storage: [UUID: String] = [:]
    func secret(for key: UUID) -> String? { storage[key] }
    func setSecret(_ value: String?, for key: UUID) throws { storage[key] = value }
    func deleteSecret(for key: UUID) throws { storage.removeValue(forKey: key) }
}
