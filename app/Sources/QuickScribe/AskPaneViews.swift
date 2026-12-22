import AppKit
import QuickScribeCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Minimalist Apple Liquid Glass + Google-clean palette

private enum AskStyle {
    static let accent = Color(red: 0.0, green: 0.48, blue: 1.0)
    static let coral = Color(red: 0.95, green: 0.43, blue: 0.29)
    static let visionGreen = Color(red: 0.14, green: 0.62, blue: 0.34)
    static let cardCorner: CGFloat = 22
    static let innerCorner: CGFloat = 14

    static func accent(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.04, green: 0.52, blue: 1.0) : accent
    }

    static func titleBarFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.03)
    }

    static func pillFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)
    }

    static func pillPressedFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.12)
    }

    static func cardFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.075) : Color.black.opacity(0.045)
    }

    static func subtleBorder(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09)
    }

    static func inputFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color(nsColor: .textBackgroundColor)
    }

    static func backdropTint(for scheme: ColorScheme) -> Color {
        Color(nsColor: .windowBackgroundColor).opacity(scheme == .dark ? 0.72 : 0.80)
    }
}

/// Translucent macOS Liquid Glass backdrop that inherits the host Mac's Light/Dark setting.
private struct LiquidGlassSurface: NSViewRepresentable {
    var cornerRadius: CGFloat
    var material: NSVisualEffectView.Material = .windowBackground

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.appearance = nil
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = cornerRadius
        v.layer?.masksToBounds = true
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.appearance = nil
        nsView.material = material
        nsView.layer?.cornerRadius = cornerRadius
    }
}

/// Frosted backdrop tinted by the host Mac's Light/Dark mode so contrast stays crisp over any window.
private struct AskAdaptiveBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat
    var material: NSVisualEffectView.Material = .windowBackground

    var body: some View {
        LiquidGlassSurface(cornerRadius: cornerRadius, material: material)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(AskStyle.backdropTint(for: colorScheme))
            )
    }
}

/// Native drag handle so dragging anywhere on the widget titlebar moves the window smoothly.
private struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DraggableTitlebarView {
        DraggableTitlebarView()
    }

    func updateNSView(_ nsView: DraggableTitlebarView, context: Context) {}

    final class DraggableTitlebarView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

/// OS X / macOS style floating widget titlebar aligned with native traffic lights.
private struct AskWidgetTitleBar<Trailing: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    var symbol: String = "sparkles"
    var symbolColor: Color? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Color.clear
                    .frame(width: 72, height: 1)
                    .allowsHitTesting(false)

                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(symbolColor ?? AskStyle.accent(for: colorScheme))
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.9))
                        .lineLimit(1)
                }
                .allowsHitTesting(false)

                Spacer(minLength: 8)

                trailing()
            }
            .padding(.trailing, 14)
            .frame(height: 38)
            .frame(maxWidth: .infinity)
            .background(
                AskStyle.titleBarFill(for: colorScheme)
                    .overlay(WindowDragHandle())
            )

            Divider().opacity(0.55)
        }
    }
}

// MARK: - Root routers

struct AskPillRootView: View {
    @ObservedObject var controller: AskController

    var body: some View {
        if case .pill(let status) = controller.model.state {
            AskThinkingPillView(controller: controller, status: status)
        } else {
            EmptyView()
        }
    }
}

struct AskPaneRootView: View {
    @ObservedObject var controller: AskController
    var onRequestFocus: () -> Void
    var onBeginDrag: () -> Void

    var body: some View {
        Group {
            switch controller.model.state {
            case .hidden, .pill:
                EmptyView()
            case .confirming(let draft):
                AskConfirmSheetView(controller: controller, draft: draft)
            case .streaming, .done:
                AskConversationPaneView(controller: controller, onRequestFocus: onRequestFocus)
            case .error(let err):
                AskErrorCardView(controller: controller, error: err)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) { AskPaneResizeHandles() }
        .ignoresSafeArea(.container, edges: .top)
    }
}

// MARK: - Step 3: Floating Thinking / Minimized Pill

struct AskThinkingPillView: View {
    @ObservedObject var controller: AskController
    let status: AskPillStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var pulsePhase = 0
    @State private var hovering = false

    private var label: String {
        switch status {
        case .polishing: return "Polishing…"
        case .thinking(.off): return "Answering…"
        case .thinking(let level): return "Thinking · \(level.label)"
        case .runningTool(let toolLabel): return toolLabel
        case .streamingMinimized: return "Answering…"
        case .doneMinimized: return "Answer ready"
        }
    }

    private var showUnreadDot: Bool {
        if case .doneMinimized(let unread) = status { return unread }
        return false
    }

    private var isWorking: Bool {
        switch status {
        case .polishing, .thinking, .runningTool, .streamingMinimized: return true
        case .doneMinimized: return false
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if showUnreadDot {
                Circle()
                    .fill(AskStyle.accent)
                    .frame(width: 8, height: 8)
            } else if isWorking {
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { idx in
                        Circle()
                            .fill(AskStyle.accent.opacity(dotOpacity(idx)))
                            .frame(width: 6, height: 6)
                    }
                }
            } else {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if hovering {
                Button(action: { controller.close() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close Ask")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            AskAdaptiveBackdrop(cornerRadius: 20, material: .popover)
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .strokeBorder(AskStyle.subtleBorder(for: colorScheme), lineWidth: 0.75)
                )
        )
        .contentShape(Capsule())
        .onTapGesture { controller.expand() }
        .onHover { hovering = $0 }
        .onAppear {
            guard !reduceMotion else { return }
            Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { _ in
                pulsePhase = (pulsePhase + 1) % 3
            }
        }
        .help("Click to expand")
        .padding(4)
    }

    private func dotOpacity(_ idx: Int) -> Double {
        if reduceMotion { return 0.65 }
        return idx == pulsePhase ? 1.0 : 0.30
    }
}

// MARK: - Step 2: Review Ask Confirmation Sheet

struct AskConfirmSheetView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var controller: AskController
    let draft: ConfirmDraft

    @State private var editedPrompt: String = ""
    @State private var isDropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AskWidgetTitleBar(title: "Review Prompt", symbol: "text.badge.checkmark") {
                EmptyView()
            }

            // Dedicated controls bar with generous margins
            HStack(spacing: 8) {
                ServerModelPickerPill(controller: controller)
                Spacer(minLength: 4)
                if controller.offersThinking { ThinkingPickerPill(controller: controller) }
                if controller.offersTools { WebToolsTogglePill(controller: controller) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)

            Divider().opacity(0.45)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Original transcript
                    VStack(alignment: .leading, spacing: 4) {
                        Text("YOU SAID")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(.secondary)
                        Text(draft.originalTranscript)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                            .textSelection(.enabled)
                    }

                    if let skipped = draft.enhancementSkippedReason {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 12))
                                .foregroundStyle(.orange)
                            Text("Polishing skipped: \(skipped)")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }

                    // Editable prompt box
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("ENHANCED PROMPT")
                                .font(.system(size: 10, weight: .semibold))
                                .tracking(0.6)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("Editable")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }

                        ConfirmPromptTextEditor(
                            text: $editedPrompt,
                            onSubmit: { controller.confirmSend(editedPrompt: editedPrompt) },
                            onCancel: { controller.cancelConfirm() },
                            onPasteImage: { controller.addPastedImage($0) }
                        )
                        .frame(minHeight: 90, maxHeight: draft.attachments.isEmpty ? 240 : 100)
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: AskStyle.innerCorner)
                                .fill(Color(nsColor: .textBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AskStyle.innerCorner)
                                .strokeBorder(AskStyle.accent.opacity(0.65), lineWidth: 1.5)
                        )
                    }

                    AddScreenMenu(controller: controller)
                    ScreenNotes(controller: controller)

                    if !draft.attachments.isEmpty {
                        AttachmentChipRow(controller: controller, attachments: draft.attachments)
                    } else if isDropTargeted {
                        DropZoneBanner()
                    } else {
                        Text("Drop images or text files here, or dictate to revise.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }

            Divider().opacity(0.45)

            // Action bar
            HStack(spacing: 10) {
                Button("Cancel") {
                    controller.cancelConfirm()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .font(.system(size: 13, weight: .medium))

                Spacer()

                Button("Send original") {
                    controller.confirmSendOriginal()
                }
                .buttonStyle(AskSecondaryPillButtonStyle())
                .disabled(controller.imageBlockedByNonVisionModel)

                Button(action: { controller.confirmSend(editedPrompt: editedPrompt) }) {
                    HStack(spacing: 4) {
                        Text("Send")
                        Text("↵")
                            .font(.system(size: 12))
                            .opacity(0.85)
                    }
                }
                .buttonStyle(AskPrimaryPillButtonStyle())
                .disabled(editedPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || controller.imageBlockedByNonVisionModel)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AskAdaptiveBackdrop(cornerRadius: 0))
        .onAppear {
            editedPrompt = draft.enhancedPrompt
        }
        .onChange(of: draft.enhancedPrompt) { _, newValue in
            editedPrompt = newValue
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers: providers, controller: controller)
        }
    }
}

// MARK: - Steps 4, 5, 6: Floating Conversation Pane

struct AskConversationPaneView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var controller: AskController
    var onRequestFocus: () -> Void

    @State private var composerText = ""
    @State private var isDropTargeted = false
    @State private var userScrolledUp = false

    private var isStreaming: Bool { controller.model.state == .streaming }

    var body: some View {
        VStack(spacing: 0) {
            AskWidgetTitleBar(title: "QuickScribe Ask") {
                Button {
                    userScrolledUp = false
                    controller.newChat()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                        Text("New")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.primary.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("New chat")
            }

            controlsBar
            Divider().opacity(0.45)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(Array(controller.model.turns.enumerated()), id: \.element.id) { idx, turn in
                            TurnView(
                                controller: controller,
                                turn: turn,
                                isLast: idx == controller.model.turns.count - 1
                            )
                        }
                        if controller.model.isPolishingInPane {
                            HStack(spacing: 7) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("Polishing follow-up…")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.top, 2)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("bottom-anchor")
                    }
                    .padding(18)
                }
                .onChange(of: controller.model.turns.count) { _, _ in
                    userScrolledUp = false
                    withAnimation(.easeOut(duration: 0.14)) {
                        proxy.scrollTo("bottom-anchor", anchor: .bottom)
                    }
                }
                .onChange(of: controller.model.turns.last?.toolActivities.count) { _, _ in
                    if !userScrolledUp {
                        withAnimation(.easeOut(duration: 0.14)) {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    }
                }
                .onChange(of: controller.model.isPolishingInPane) { _, polishing in
                    if polishing {
                        userScrolledUp = false
                        withAnimation(.easeOut(duration: 0.14)) {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    }
                }
                .onChange(of: controller.model.turns.last?.thinkingText.count) { _, _ in
                    if !userScrolledUp {
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    }
                }
                .onChange(of: controller.model.turns.last?.response) { _, _ in
                    if !userScrolledUp {
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    }
                }
            }

            footerAndComposer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AskAdaptiveBackdrop(cornerRadius: 0))
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers: providers, controller: controller)
        }
    }

    private var controlsBar: some View {
        HStack(spacing: 8) {
            ServerModelPickerPill(controller: controller)
            Spacer(minLength: 4)
            if controller.offersThinking { ThinkingPickerPill(controller: controller) }
            if controller.offersTools { WebToolsTogglePill(controller: controller) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private var footerAndComposer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isStreaming {
                HStack {
                    Button(action: { controller.stopStreaming() }) {
                        HStack(spacing: 6) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 9))
                            Text("Stop")
                        }
                    }
                    .buttonStyle(AskSecondaryPillButtonStyle())
                    Spacer()
                    Text(streamingFooterStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            } else {
                Divider().opacity(0.45)

                if isDropTargeted {
                    DropZoneBanner()
                        .padding(.horizontal, 16)
                }

                if !controller.model.pendingAttachments.isEmpty {
                    AttachmentChipRow(controller: controller, attachments: controller.model.pendingAttachments)
                        .padding(.horizontal, 16)
                }

                ScreenNotes(controller: controller)
                    .padding(.horizontal, 16)

                HStack(spacing: 8) {
                    AddScreenMenu(controller: controller, compact: true)

                    Button(action: openFilePicker) {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help("Attach image or text file")

                    ComposerTextField(
                        text: $composerText,
                        placeholder: "\(controller.model.turns.isEmpty ? "Ask a question" : "Type a follow-up"), or hold \(controller.settings.quickChord.plainLabel) to speak",
                        onFocus: onRequestFocus,
                        onSubmit: sendComposer,
                        onPasteImage: { controller.addPastedImage($0) }
                    )

                    if controller.offersThinking { ThinkingPickerPill(controller: controller, compact: true) }

                    Button(action: sendComposer) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(sendEnabled ? AskStyle.accent : Color.secondary.opacity(0.35)))
                    }
                    .buttonStyle(.plain)
                    .disabled(!sendEnabled)
                    .help("Send follow-up")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    Capsule()
                        .fill(AskStyle.inputFill(for: colorScheme))
                        .overlay(
                            Capsule()
                                .strokeBorder(AskStyle.subtleBorder(for: colorScheme), lineWidth: 0.75)
                        )
                )
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
        }
    }

    private var streamingFooterStatus: String {
        if controller.model.isPolishingInPane {
            return "Polishing follow-up…"
        }
        guard let last = controller.model.turns.last else {
            return "Thinking…"
        }
        if last.toolActivities.contains(where: { $0.isRunning }) {
            return "Gathering web results…"
        }
        if last.response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Thinking…"
        }
        return "Streaming response…"
    }

    private var sendEnabled: Bool {
        !composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && controller.canSendCurrentComposer
    }

    private func sendComposer() {
        guard sendEnabled else { return }
        let text = composerText
        composerText = ""
        userScrolledUp = false
        controller.sendTypedFollowUp(text)
    }

    private func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK {
            controller.addFiles(urls: panel.urls)
        }
    }
}

private struct TurnView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var controller: AskController
    let turn: AskTurn
    let isLast: Bool

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Prompt card
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(turn.wasEnhanced ? "PROMPT · POLISHED" : "PROMPT")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                    Spacer()
                    CopyIconButton(
                        copied: controller.copiedItemID == "prompt-\(turn.id)",
                        action: { controller.copyText(turn.sentPrompt, itemID: "prompt-\(turn.id)") }
                    )
                }

                Text(turn.sentPrompt)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: AskStyle.innerCorner)
                            .fill(AskStyle.cardFill(for: colorScheme))
                            .overlay(
                                RoundedRectangle(cornerRadius: AskStyle.innerCorner)
                                    .strokeBorder(AskStyle.subtleBorder(for: colorScheme), lineWidth: 0.75)
                            )
                    )

                if !turn.attachments.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(turn.attachments) { item in
                            Label(item.filename, systemImage: item.screen != nil ? "macwindow" : item.isImage ? "photo" : "doc.text")
                                .lineLimit(1)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.primary.opacity(0.05)))
                        }
                    }
                }
            }

            // Response section
            VStack(alignment: .leading, spacing: 8) {
                let trimmedAnswer = turn.response.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedThinking = turn.thinkingText.trimmingCharacters(in: .whitespacesAndNewlines)
                let isCurrentlyThinking = turn.isStreaming && turn.isThinking && trimmedAnswer.isEmpty

                HStack {
                    Text(isCurrentlyThinking ? "THINKING" : "ANSWER")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                    if turn.isIncomplete {
                        Text("Incomplete")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange.opacity(0.14)))
                    }
                    Spacer()
                    if !turn.isStreaming && !turn.response.isEmpty {
                        CopyIconButton(
                            copied: controller.copiedItemID == "resp-\(turn.id)",
                            action: { controller.copyText(turn.response, itemID: "resp-\(turn.id)") }
                        )
                    }
                }

                if !turn.toolActivities.isEmpty {
                    ToolActivityChipsView(activities: turn.toolActivities)
                }

                if !trimmedThinking.isEmpty || isCurrentlyThinking {
                    ThinkingTraceSection(controller: controller, turn: turn)
                }

                let blocks = MarkdownBlockParser.parse(turn.response)
                ForEach(Array(blocks.enumerated()), id: \.offset) { blockIdx, block in
                    switch block {
                    case .prose(let text):
                        ProseBlockView(markdown: text)
                    case .codeBlock(let language, let code, _):
                        CodeBlockView(
                            language: language,
                            code: code,
                            showCursor: turn.isStreaming && blockIdx == blocks.count - 1,
                            copied: controller.copiedItemID == "code-\(turn.id)-\(blockIdx)",
                            onCopy: { controller.copyText(code, itemID: "code-\(turn.id)-\(blockIdx)") }
                        )
                    case .table(let headers, let rows):
                        TableBlockView(headers: headers, rows: rows)
                    }
                }

                if turn.isStreaming && blocks.isEmpty && !isCurrentlyThinking && trimmedThinking.isEmpty {
                    HStack(spacing: 7) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(waitingStatusText)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }

                if !turn.isStreaming, let telemetry = turn.telemetry, !telemetry.summaryLine.isEmpty {
                    ResponseTelemetryView(telemetry: telemetry)
                        .padding(.top, 2)
                }

                if !turn.isStreaming, let note = turn.note {
                    caption(note)
                }

                if isLast, !turn.isStreaming, !turn.response.isEmpty, turn.serverName == AskServerProfile.apple.name {
                    caption("Answered on this Mac. Apple's model can get facts wrong.")
                    if !controller.hasEnabledMCPServer {
                        HStack(spacing: 4) {
                            caption("It can't look things up.")
                            Button("Add a web tool…") { controller.openSettings() }
                                .buttonStyle(.link)
                                .font(.system(size: 11.5))
                        }
                    }
                }

                if isLast && !turn.isStreaming && !turn.response.isEmpty {
                    HStack(spacing: 8) {
                        Button(action: { controller.insertLastResponse() }) {
                            Text(controller.insertFeedback ?? "Insert at cursor")
                        }
                        .buttonStyle(AskSecondaryPillButtonStyle())

                        if turn.isIncomplete {
                            Button("Retry") {
                                controller.retryLast()
                            }
                            .buttonStyle(AskPrimaryPillButtonStyle())
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
    }
    private var waitingStatusText: String {
        if turn.toolActivities.contains(where: { $0.isRunning }) {
            return "Gathering web results…"
        }
        if turn.thinkingLevel != .off {
            return "Thinking · \(turn.thinkingLevel.label)…"
        }
        return "Waiting for response…"
    }
}

/// Minimalist left-rail Thinking trace: calm live 3-line preview while thinking,
/// auto-collapsed to a single summary row once the final answer begins.
private struct ThinkingTraceSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var controller: AskController
    let turn: AskTurn

    @State private var isExpanded = false
    @State private var isHoveringToggle = false
    @State private var liveStartedAt = Date()

    private var trimmedThinking: String {
        turn.thinkingText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasAnswerStarted: Bool {
        !turn.response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isLiveThinking: Bool {
        turn.isStreaming && turn.isThinking && !hasAnswerStarted
    }

    private var summaryTitle: String {
        if let dur = turn.thinkingDurationSeconds, dur >= 0.05 {
            return "Thought for \(AskResponseTelemetry.formatDuration(dur))"
        }
        return "Thought"
    }

    private var livePreviewText: String {
        let lines = trimmedThinking
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.suffix(3).joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isLiveThinking {
                liveHeader
                if !trimmedThinking.isEmpty {
                    thinkingRail(text: isExpanded ? trimmedThinking : livePreviewText, fadeTop: !isExpanded)
                }
            } else {
                collapsedHeader
                if isExpanded && !trimmedThinking.isEmpty {
                    thinkingRail(text: trimmedThinking, fadeTop: false)
                    Divider()
                        .opacity(0.45)
                        .padding(.top, 4)
                }
            }
        }
        .padding(.bottom, hasAnswerStarted ? 2 : 0)
    }

    private var liveHeader: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(AskStyle.accent(for: colorScheme))
                    .frame(width: 6, height: 6)
                    .modifier(ThinkingPulseModifier(reduceMotion: reduceMotion))

                Text("Thinking · \(turn.thinkingLevel.label)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)

                TimelineView(.periodic(from: .now, by: 0.2)) { ctx in
                    let elapsed = max(0, ctx.date.timeIntervalSince(liveStartedAt))
                    Text(AskResponseTelemetry.formatDuration(elapsed))
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary.opacity(0.75))
                }

                if !trimmedThinking.isEmpty {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary.opacity(0.7))
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .padding(.leading, -6)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isHoveringToggle ? AskStyle.cardFill(for: colorScheme) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHoveringToggle = $0 }
        .onAppear { liveStartedAt = Date() }
    }

    private var collapsedHeader: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(AskStyle.accent(for: colorScheme).opacity(0.85))
                    Text(summaryTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.74))
                    if let r = turn.telemetry?.reasoningTokens, r > 0 {
                        Text("· \(r) thinking \(r == 1 ? "token" : "tokens")")
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary.opacity(0.8))
                    }
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary.opacity(0.75))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .padding(.leading, -7)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(isHoveringToggle ? AskStyle.cardFill(for: colorScheme) : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHoveringToggle = $0 }

            Spacer()

            if isExpanded && !trimmedThinking.isEmpty {
                Button {
                    controller.copyText(trimmedThinking, itemID: "think-\(turn.id)")
                } label: {
                    Text(controller.copiedItemID == "think-\(turn.id)" ? "Copied ✓" : "Copy trace")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func thinkingRail(text: String, fadeTop: Bool) -> some View {
        HStack(alignment: .top, spacing: 11) {
            RoundedRectangle(cornerRadius: 1)
                .fill(AskStyle.subtleBorder(for: colorScheme).opacity(1.35))
                .frame(width: 2)
            Text(text)
                .font(.system(size: 12))
                .lineSpacing(3)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .mask {
                    if fadeTop && text.contains("\n") {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.32),
                                .init(color: .black, location: 1.0),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    } else {
                        Color.black
                    }
                }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 2)
    }
}

private struct ThinkingPulseModifier: ViewModifier {
    let reduceMotion: Bool
    @State private var dimmed = false

    func body(content: Content) -> some View {
        content
            .opacity(reduceMotion ? 0.75 : (dimmed ? 0.32 : 1.0))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                    dimmed = true
                }
            }
    }
}

private struct ResponseTelemetryView: View {
    @Environment(\.colorScheme) private var colorScheme
    let telemetry: AskResponseTelemetry

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "gauge.with.dots.needle.67percent")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary.opacity(0.85))
            Text(telemetry.summaryLine)
                .font(.system(size: 11, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(AskStyle.cardFill(for: colorScheme)))
        .help(telemetry.detailTooltip)
    }
}

private struct ProseBlockView: View {
    let markdown: String

    private enum LineKind {
        case blank
        case heading(level: Int, text: String)
        case bullet(text: String)
        case numbered(prefix: String, text: String)
        case paragraph(text: String)
    }

    private var parsedLines: [LineKind] {
        markdown.components(separatedBy: "\n").map { rawLine in
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                return .blank
            }
            if trimmed.hasPrefix("### ") {
                return .heading(level: 3, text: String(trimmed.dropFirst(4)))
            }
            if trimmed.hasPrefix("## ") {
                return .heading(level: 2, text: String(trimmed.dropFirst(3)))
            }
            if trimmed.hasPrefix("# ") {
                return .heading(level: 1, text: String(trimmed.dropFirst(2)))
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                return .bullet(text: String(trimmed.dropFirst(2)))
            }
            if let dotRange = trimmed.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                let prefix = String(trimmed[..<dotRange.upperBound]).trimmingCharacters(in: .whitespaces)
                let body = String(trimmed[dotRange.upperBound...])
                return .numbered(prefix: prefix, text: body)
            }
            return .paragraph(text: rawLine)
        }
    }

    @ViewBuilder
    private func inlineText(_ value: String, size: CGFloat = 13.5, weight: Font.Weight = .regular) -> some View {
        if let attributed = try? AttributedString(
            markdown: value,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            Text(attributed)
                .font(.system(size: size, weight: weight))
                .lineSpacing(3)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        } else {
            Text(value)
                .font(.system(size: size, weight: weight))
                .lineSpacing(3)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(parsedLines.enumerated()), id: \.offset) { idx, line in
                switch line {
                case .blank:
                    Spacer().frame(height: 3)
                case .heading(let level, let text):
                    let size: CGFloat = level == 1 ? 16 : (level == 2 ? 14.5 : 13.5)
                    inlineText(text, size: size, weight: .semibold)
                        .padding(.top, idx == 0 ? 0 : 6)
                        .padding(.bottom, 1)
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("•")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        inlineText(text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 4)
                case .numbered(let prefix, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(prefix)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        inlineText(text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 4)
                case .paragraph(let text):
                    inlineText(text)
                }
            }
        }
    }
}

private struct CodeBlockView: View {
    @Environment(\.colorScheme) private var colorScheme
    let language: String?
    let code: String
    let showCursor: Bool
    let copied: Bool
    let onCopy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language?.isEmpty == false ? language! : "code")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                CopyIconButton(copied: copied, action: onCopy)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: 0) {
                    Text(code)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                    if showCursor {
                        Rectangle()
                            .fill(AskStyle.accent)
                            .frame(width: 2, height: 14)
                            .padding(.leading, 2)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(AskStyle.cardFill(for: colorScheme))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(AskStyle.subtleBorder(for: colorScheme), lineWidth: 0.75)
                )
        )
    }
}

private struct TableBlockView: View {
    @Environment(\.colorScheme) private var colorScheme
    let headers: [String]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Array(headers.enumerated()), id: \.offset) { _, header in
                        Text(header)
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(minWidth: 90, alignment: .leading)
                    }
                }
                .background(AskStyle.pillFill(for: colorScheme))

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    Divider().opacity(0.4)
                    HStack(spacing: 0) {
                        ForEach(0..<headers.count, id: \.self) { colIdx in
                            Text(colIdx < row.count ? row[colIdx] : "")
                                .font(.system(size: 12))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .frame(minWidth: 90, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                    .background(rowIdx % 2 == 1 ? AskStyle.cardFill(for: colorScheme) : Color.clear)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(AskStyle.subtleBorder(for: colorScheme), lineWidth: 0.75)
            )
        }
    }
}

// MARK: - Step 7: Graceful Recovery Card

struct AskErrorCardView: View {
    @ObservedObject var controller: AskController
    let error: AskErrorState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AskWidgetTitleBar(
                title: error.title,
                symbol: "exclamationmark.triangle.fill",
                symbolColor: AskStyle.coral
            ) {
                EmptyView()
            }

            VStack(alignment: .leading, spacing: 14) {
                Text(error.detail)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                Spacer(minLength: 0)

                HStack(spacing: 8) {
                    if error.canSendAsIs {
                        Button("Send as-is") {
                            controller.sendAsIsAfterPolishFailure()
                        }
                        .buttonStyle(AskPrimaryPillButtonStyle())
                    } else if error.canRetry {
                        Button("Retry") {
                            controller.retryLast()
                        }
                        .buttonStyle(AskPrimaryPillButtonStyle())
                    }

                    if error.canStartNewChat {
                        Button("New chat") {
                            if let carried = controller.startNewChatWithLastPrompt() {
                                controller.sendTypedFollowUp(carried)
                            }
                        }
                        .buttonStyle(AskSecondaryPillButtonStyle())
                    }

                    if error.canSwitchServer && controller.canSwitchServer {
                        Menu("Switch Server") {
                            ForEach(controller.settings.choices) { server in
                                Button(server.name) {
                                    controller.selectServer(server.id)
                                }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                    }

                    if !error.savedPrompt.isEmpty {
                        Button(controller.copiedItemID == "err-prompt" ? "Copied ✓" : "Copy prompt") {
                            controller.copyText(error.savedPrompt, itemID: "err-prompt")
                        }
                        .buttonStyle(AskSecondaryPillButtonStyle())
                    }

                    Button("Settings") {
                        controller.openSettings()
                    }
                    .buttonStyle(AskSecondaryPillButtonStyle())
                }
            }
            .padding(18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AskAdaptiveBackdrop(cornerRadius: 0))
    }
}

// MARK: - Reusable Controls

private struct WebToolsTogglePill: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var controller: AskController

    private var active: Bool {
        controller.settings.mcpToolsEnabled && controller.hasEnabledMCPServer
    }

    private var tooltip: String {
        let names = controller.enabledMCPServerNames
        if active {
            let list = names.joined(separator: ", ")
            return "Tools on: \(list) (click to turn off)"
        }
        return "MCP tools off (click to turn on)"
    }

    var body: some View {
        Button(action: { controller.toggleMCPTools() }) {
            HStack(spacing: 4) {
                Image(systemName: "wrench.and.screwdriver")
                    .font(.system(size: 10, weight: .medium))
                Text("Tools")
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(active ? AskStyle.accent(for: colorScheme) : .secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(active ? AskStyle.accent(for: colorScheme).opacity(colorScheme == .dark ? 0.22 : 0.14) : AskStyle.pillFill(for: colorScheme))
            )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
        .help(tooltip)
    }
}

private struct WrappingChipLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if x > bounds.minX && (x - bounds.minX) + size.width > maxWidth {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: min(size.width, maxWidth), height: size.height)
            )
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
    }
}

private struct ToolActivityChipsView: View {
    @Environment(\.colorScheme) private var colorScheme
    let activities: [AskToolActivity]

    var body: some View {
        WrappingChipLayout(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(activities) { act in
                HStack(spacing: 5) {
                    if act.isRunning {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    } else if act.isError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    } else {
                        Image(systemName: iconName(for: act.toolName))
                            .font(.system(size: 10))
                            .foregroundStyle(AskStyle.accent(for: colorScheme))
                    }
                    Text(act.displayLabel)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(AskStyle.cardFill(for: colorScheme))
                )
            }
        }
    }

    private func iconName(for toolName: String) -> String {
        if toolName.hasPrefix("weather_") { return "cloud.sun.fill" }
        if toolName == AskLocalContextFormatter.timeToolName { return "clock" }
        if toolName == AskLocalContextFormatter.locationToolName { return "location.fill" }
        return "globe"
    }
}

private struct ServerModelPickerPill: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var controller: AskController

    var body: some View {
        Menu {
            Button {
                controller.selectServer(AskServerProfile.apple.id)
            } label: {
                Label(AskServerProfile.apple.name, systemImage: controller.usesApple ? "checkmark" : "")
            }
            ForEach(controller.settings.servers) { server in
                Section(server.name + (server.isCloud ? " (Cloud)" : "")) {
                    let models = controller.cachedModels[server.id]?.filter { ModelCatalog.kind(of: $0) == .cleanup } ?? []
                    if models.isEmpty {
                        Button(server.defaultModel.isEmpty ? "Use \(server.name)" : server.defaultModel) {
                            controller.selectServer(server.id)
                        }
                    } else {
                        ForEach(models, id: \.id) { entry in
                            let visionTag = entry.isVisionCapable(override: server.visionOverrides[entry.id]) ? " (Vision)" : ""
                            Button {
                                controller.selectServer(server.id)
                                controller.selectModel(entry.id)
                            } label: {
                                let selected = controller.activeServer?.id == server.id && controller.activeModelName == entry.id
                                Label(entry.id + visionTag, systemImage: selected ? "checkmark" : "")
                            }
                        }
                    }
                }
            }
            Divider()
            Button("Ask Settings…") {
                controller.openSettings()
            }
        } label: {
            HStack(spacing: 5) {
                Text(controller.activeServerDisplayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.primary.opacity(0.88))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(AskStyle.pillFill(for: colorScheme)))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(minWidth: 0, alignment: .leading)
        .layoutPriority(0)
        .onAppear { controller.refreshModels() }
    }
}

private struct ThinkingPickerPill: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var controller: AskController
    var compact: Bool = false

    var body: some View {
        Menu {
            ForEach(ThinkingLevel.allCases, id: \.self) { level in
                Button {
                    controller.setThinkingLevel(level)
                } label: {
                    Label(level.label, systemImage: controller.model.activeThinking == level ? "checkmark" : "")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(compact ? controller.model.activeThinking.label : "Think: \(controller.model.activeThinking.label)")
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.primary.opacity(0.88))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(AskStyle.pillFill(for: colorScheme)))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
    }
}

/// "Entire Screen" or "Pick a Window". macOS shows its own picker next.
private struct AddScreenMenu: View {
    @ObservedObject var controller: AskController
    var compact = false

    var body: some View {
        Menu {
            Button("Entire Screen…") { controller.addScreen(.entireScreen) }
            Button("Pick a Window…") { controller.addScreen(.window) }
            Button("Whole Window (Scrolls)…") { controller.addScreen(.wholeWindow) }
        } label: {
            if compact {
                Image(systemName: "macwindow.badge.plus")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                Label("Add screen", systemImage: "macwindow.badge.plus")
                    .font(.system(size: 12, weight: .medium))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Add a picture of your screen or a window")
        .accessibilityLabel("Add screen")
    }
}

private struct ScreenNotes: View {
    @ObservedObject var controller: AskController

    var body: some View {
        if let problem = controller.screenProblem {
            Text(problem).font(.system(size: 11.5)).foregroundStyle(.orange)
        }
        if let notice = controller.earlierScreenNotice {
            Text(notice).font(.system(size: 11.5)).foregroundStyle(.secondary)
        }
    }
}

private struct AttachmentChipRow: View {
    @ObservedObject var controller: AskController
    let attachments: [AskAttachment]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { item in
                    HStack(spacing: 6) {
                        if let screen = item.screen, let picture = NSImage(data: screen.thumbnail) {
                            Image(nsImage: picture)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: 96, maxHeight: 60)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .accessibilityLabel("Picture of \(item.filename)")
                        } else {
                            Image(systemName: item.isImage ? "photo" : "doc.text")
                                .font(.system(size: 12))
                                .foregroundStyle(item.isRejected ? .red : .secondary)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.filename)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                                .frame(maxWidth: 240, alignment: .leading)
                                .fixedSize(horizontal: true, vertical: false)
                            if item.screen != nil, !item.isRejected {
                                Text(controller.screenDestination)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if let reason = item.rejectionReason {
                            Text(reason)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.red)
                        } else if item.isImage {
                            if controller.isCurrentModelVisionCapable {
                                Text("Vision ✓")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(AskStyle.visionGreen)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(AskStyle.visionGreen.opacity(0.14)))
                            } else if item.needsVision {
                                Text("No vision")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.orange.opacity(0.16)))
                            }
                        } else {
                            Text(item.formattedSize)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }

                        Button(action: { controller.removeAttachment(item.id) }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color(nsColor: .textBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(item.isRejected ? Color.red.opacity(0.4) : Color.primary.opacity(0.1), lineWidth: 0.75)
                            )
                    )
                }
            }
        }
    }
}

private struct DropZoneBanner: View {
    var body: some View {
        VStack(spacing: 4) {
            Text("Drop images or text files here")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
            Text("Paste from clipboard also works")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(AskStyle.accent.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(AskStyle.accent.opacity(0.55), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                )
        )
    }
}

private struct HeaderIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct CopyIconButton: View {
    let copied: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(copied ? AskStyle.visionGreen : .secondary)
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .help(copied ? "Copied" : "Copy")
    }
}

private struct AskPrimaryPillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(AskStyle.accent(for: colorScheme).opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1.0) : 0.4))
            )
    }
}

private struct AskSecondaryPillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.primary.opacity(isEnabled ? 0.9 : 0.45))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(configuration.isPressed ? AskStyle.pillPressedFill(for: colorScheme) : AskStyle.pillFill(for: colorScheme))
            )
    }
}

// MARK: - AppKit Text Editors (Return / Shift+Return / Image Paste)

private struct ConfirmPromptTextEditor: NSViewRepresentable {
    @Binding var text: String
    var onSubmit: () -> Void
    var onCancel: () -> Void
    var onPasteImage: (NSImage) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false

        let tv = AskTextView()
        tv.onSubmit = onSubmit
        tv.onCancel = onCancel
        tv.onPasteImage = onPasteImage
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.font = .systemFont(ofSize: 13.5)
        tv.textColor = .labelColor
        tv.insertionPointColor = .labelColor
        tv.textContainerInset = NSSize(width: 2, height: 2)
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.string = text
        scroll.documentView = tv

        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(tv)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? AskTextView else { return }
        tv.onSubmit = onSubmit
        tv.onCancel = onCancel
        tv.onPasteImage = onPasteImage
        tv.textColor = .labelColor
        tv.insertionPointColor = .labelColor
        if tv.string != text { tv.string = text }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let parent: ConfirmPromptTextEditor
        init(parent: ConfirmPromptTextEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            if let tv = notification.object as? NSTextView {
                parent.text = tv.string
            }
        }
    }
}

private final class AskTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onPasteImage: ((NSImage) -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if !event.modifierFlags.contains(.shift) {
                onSubmit?()
                return
            }
        } else if event.keyCode == 53 { // Escape
            onCancel?()
            return
        }
        super.keyDown(with: event)
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if let image = NSImage(pasteboard: pb), pb.string(forType: .string) == nil {
            onPasteImage?(image)
            return
        }
        super.paste(sender)
    }
}

private struct ComposerTextField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var onFocus: () -> Void
    var onSubmit: () -> Void
    var onPasteImage: (NSImage) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> AskComposerField {
        let field = AskComposerField()
        field.placeholderString = placeholder
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = .labelColor
        field.delegate = context.coordinator
        field.onFocus = onFocus
        field.onPasteImage = onPasteImage
        field.stringValue = text
        return field
    }

    func updateNSView(_ nsView: AskComposerField, context: Context) {
        nsView.placeholderString = placeholder
        nsView.textColor = .labelColor
        nsView.onFocus = onFocus
        nsView.onPasteImage = onPasteImage
        if nsView.stringValue != text { nsView.stringValue = text }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let parent: ComposerTextField
        init(parent: ComposerTextField) { self.parent = parent }
        func controlTextDidChange(_ obj: Notification) {
            if let field = obj.object as? NSTextField {
                parent.text = field.stringValue
            }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            return false
        }
    }
}

private final class AskComposerField: NSTextField {
    var onFocus: (() -> Void)?
    var onPasteImage: ((NSImage) -> Void)?

    override func mouseDown(with event: NSEvent) {
        onFocus?()
        super.mouseDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "v" {
            let pb = NSPasteboard.general
            if let image = NSImage(pasteboard: pb), pb.string(forType: .string) == nil {
                onPasteImage?(image)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - File drop helper

private func handleFileDrop(providers: [NSItemProvider], controller: AskController) -> Bool {
    var handled = false
    for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        handled = true
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else {
                url = item as? URL
            }
            guard let url else { return }
            Task { @MainActor in
                controller.addFiles(urls: [url])
            }
        }
    }
    return handled
}
