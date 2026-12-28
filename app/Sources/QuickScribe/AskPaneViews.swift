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
                PersonaPickerPill(controller: controller)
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
    @State private var scrollContentWidth: CGFloat = 0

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
                ZStack(alignment: .bottomTrailing) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(Array(controller.model.turns.enumerated()), id: \.element.id) { idx, turn in
                                let turnSuffix = turn.id.uuidString
                                let scopedCopiedID: String? = {
                                    guard let id = controller.copiedItemID, id.hasPrefix("prompt-\(turnSuffix)")
                                            || id.hasPrefix("resp-\(turnSuffix)")
                                            || id.hasPrefix("think-\(turnSuffix)")
                                            || id.hasPrefix("code-\(turnSuffix)-")
                                            || id.hasPrefix("table-\(turnSuffix)-") else { return nil }
                                    return id
                                }()
                                let isLast = idx == controller.model.turns.count - 1
                                TurnView(
                                    turn: turn,
                                    isLast: isLast,
                                    copiedItemID: scopedCopiedID,
                                    insertFeedback: isLast ? controller.insertFeedback : nil,
                                    showsAppleDisclaimer: isLast && turn.serverName == AskServerProfile.apple.name,
                                    hasEnabledMCPServer: controller.hasEnabledMCPServer,
                                    availableWidth: scrollContentWidth > 1 ? max(240, scrollContentWidth - 36) : 544,
                                    isSourcedMedia: { controller.model.isSourcedMedia($0) },
                                    onCopy: { text, itemID in controller.copyText(text, itemID: itemID) },
                                    onInsert: { controller.insertLastResponse() },
                                    onRetry: { controller.retryLast() },
                                    onOpenSettings: { controller.openSettings() }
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
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                    }
                    .onGeometryChange(for: CGFloat.self) { geo in
                        geo.size.width
                    } action: { newWidth in
                        if abs(newWidth - scrollContentWidth) > 1 {
                            scrollContentWidth = newWidth
                        }
                    }
                    .onScrollGeometryChange(for: Bool.self) { geo in
                        let distanceFromBottom = geo.contentSize.height - (geo.contentOffset.y + geo.containerSize.height)
                        return distanceFromBottom <= 48
                    } action: { _, nearBottom in
                        if nearBottom {
                            userScrolledUp = false
                        } else if isStreaming {
                            userScrolledUp = true
                        }
                    }
                    .onChange(of: controller.model.turns.count) { _, _ in
                        userScrolledUp = false
                        proxy.scrollTo("bottom-anchor", anchor: .bottom)
                    }
                    .onChange(of: controller.model.turns.last?.toolActivities.count) { _, _ in
                        if !userScrolledUp {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    }
                    .onChange(of: controller.model.isPolishingInPane) { _, polishing in
                        if polishing {
                            userScrolledUp = false
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    }
                    .onChange(of: controller.model.turns.last?.thinkingText.count) { _, _ in
                        if !userScrolledUp {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    }
                    .onChange(of: controller.model.turns.last?.response) { _, _ in
                        if !userScrolledUp {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    }

                    if isStreaming && userScrolledUp {
                        Button {
                            userScrolledUp = false
                            withAnimation(.easeOut(duration: 0.18)) {
                                proxy.scrollTo("bottom-anchor", anchor: .bottom)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("Latest")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(Color(nsColor: .windowBackgroundColor))
                                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 6, y: 2)
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(AskStyle.subtleBorder(for: colorScheme), lineWidth: 0.75)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 16)
                        .padding(.bottom, 12)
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
            PersonaPickerPill(controller: controller)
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
    let turn: AskTurn
    let isLast: Bool
    let copiedItemID: String?
    let insertFeedback: String?
    let showsAppleDisclaimer: Bool
    let hasEnabledMCPServer: Bool
    let availableWidth: CGFloat
    let isSourcedMedia: (String) -> Bool
    let onCopy: (String, String) -> Void
    let onInsert: () -> Void
    let onRetry: () -> Void
    let onOpenSettings: () -> Void

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Prompt card
            if !turn.sentPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(turn.wasEnhanced ? "PROMPT · POLISHED" : "PROMPT")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(.secondary)
                        Spacer()
                        CopyIconButton(
                            copied: copiedItemID == "prompt-\(turn.id)",
                            action: { onCopy(turn.sentPrompt, "prompt-\(turn.id)") }
                        )
                    }

                    Text(turn.sentPrompt)
                        .font(.system(size: 13))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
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
            }

            // Response section
            VStack(alignment: .leading, spacing: 10) {
                let trimmedAnswer = turn.response.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedThinking = turn.thinkingText.trimmingCharacters(in: .whitespacesAndNewlines)
                let isCurrentlyThinking = turn.isStreaming && turn.isThinking && trimmedAnswer.isEmpty

                if !turn.toolActivities.isEmpty || !trimmedThinking.isEmpty || isCurrentlyThinking {
                    VStack(alignment: .leading, spacing: 3) {
                        if !turn.toolActivities.isEmpty {
                            ToolActivitySection(
                                activities: turn.toolActivities,
                                isAnswerStarted: !trimmedAnswer.isEmpty
                            )
                        }
                        if !trimmedThinking.isEmpty || isCurrentlyThinking {
                            ThinkingTraceSection(
                                turn: turn,
                                copiedThinking: copiedItemID == "think-\(turn.id)",
                                onCopyThinking: { onCopy(trimmedThinking, "think-\(turn.id)") }
                            )
                        }
                    }
                }

                if turn.isIncomplete {
                    HStack(spacing: 6) {
                        Text("Incomplete")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange.opacity(0.14)))
                    }
                }

                let blocks = MarkdownBlockParser.parse(turn.response)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { blockIdx, block in
                        let isTrailingBlock = turn.isStreaming && blockIdx == blocks.count - 1
                        switch block {
                        case .prose(let text):
                            ProseBlockView(markdown: text, isStreamingTail: isTrailingBlock)
                        case .codeBlock(let language, let code, _):
                            CodeBlockView(
                                language: language,
                                code: code,
                                showCursor: isTrailingBlock,
                                copied: copiedItemID == "code-\(turn.id)-\(blockIdx)",
                                onCopy: { onCopy(code, "code-\(turn.id)-\(blockIdx)") }
                            )
                        case .table(let headers, let alignments, let rows):
                            TableBlockView(
                                headers: headers,
                                alignments: alignments,
                                rows: rows,
                                availableWidth: availableWidth,
                                isStreamingTail: isTrailingBlock,
                                copied: copiedItemID == "table-\(turn.id)-\(blockIdx)",
                                onCopyTable: {
                                    onCopy(MarkdownBlockParser.tableTSV(headers: headers, rows: rows), "table-\(turn.id)-\(blockIdx)")
                                }
                            )
                        case .blockquote(let text):
                            BlockquoteView(markdown: text, isStreamingTail: isTrailingBlock)
                        case .thematicBreak:
                            ThematicBreakView()
                        case .media(let items):
                            MediaBlockView(items: items, availableWidth: availableWidth, isSourced: isSourcedMedia)
                        }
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

                if !turn.isStreaming, let personaName = turn.personaName {
                    caption("Persona: \(personaName)")
                }

                if !turn.isStreaming, let note = turn.note {
                    caption(note)
                }

                if showsAppleDisclaimer, !turn.isStreaming, !turn.response.isEmpty {
                    caption("Answered on this Mac. Apple's model can get facts wrong.")
                    if !hasEnabledMCPServer {
                        HStack(spacing: 4) {
                            caption("It can't look things up.")
                            Button("Add a web tool…") { onOpenSettings() }
                                .buttonStyle(.link)
                                .font(.system(size: 11.5))
                        }
                    }
                }

                if !turn.isStreaming && !turn.response.isEmpty {
                    HStack(spacing: 8) {
                        if isLast {
                            Button(action: onInsert) {
                                Text(insertFeedback ?? "Insert at cursor")
                            }
                            .buttonStyle(AskSecondaryPillButtonStyle())
                        }

                        Button {
                            onCopy(turn.response, "resp-\(turn.id)")
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: copiedItemID == "resp-\(turn.id)" ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(copiedItemID == "resp-\(turn.id)" ? AskStyle.visionGreen : .secondary)
                                Text(copiedItemID == "resp-\(turn.id)" ? "Copied" : "Copy")
                            }
                        }
                        .buttonStyle(AskSecondaryPillButtonStyle())

                        if isLast && turn.isIncomplete {
                            Button("Retry", action: onRetry)
                                .buttonStyle(AskPrimaryPillButtonStyle())
                        }
                    }
                    .padding(.top, 2)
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
    let turn: AskTurn
    let copiedThinking: Bool
    let onCopyThinking: () -> Void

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
                        Text("· \(r.formatted(.number)) thinking \(r == 1 ? "token" : "tokens")")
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
                Button(action: onCopyThinking) {
                    Text(copiedThinking ? "Copied ✓" : "Copy trace")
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

// MARK: - Cached Inline Markdown Renderer

@MainActor
private final class InlineMarkdownCache {
    static let shared = InlineMarkdownCache()

    private struct CacheKey: Hashable {
        let text: String
        let size: CGFloat
        let weight: Font.Weight
        let isDark: Bool
    }

    private var entries: [CacheKey: AttributedString] = [:]
    private let maxEntries = 512

    func attributedString(
        for text: String,
        size: CGFloat,
        weight: Font.Weight,
        isDark: Bool
    ) -> AttributedString {
        let key = CacheKey(text: text, size: size, weight: weight, isDark: isDark)
        if let cached = entries[key] {
            return cached
        }
        if entries.count >= maxEntries {
            entries.removeAll(keepingCapacity: true)
        }
        let parsed = Self.buildAttributedString(
            text: text,
            size: size,
            weight: weight,
            isDark: isDark
        )
        entries[key] = parsed
        return parsed
    }

    private static func buildAttributedString(
        text: String,
        size: CGFloat,
        weight: Font.Weight,
        isDark: Bool
    ) -> AttributedString {
        guard var attributed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else {
            return AttributedString(text)
        }

        let codeBackground = Color.primary.opacity(isDark ? 0.14 : 0.065)
        let accentColor = AskStyle.accent(for: isDark ? .dark : .light)
        let codeFontSize = max(10, size - 1)

        for run in attributed.runs {
            if let intent = run.inlinePresentationIntent, intent.contains(.code) {
                attributed[run.range].font = .system(size: codeFontSize, weight: .regular, design: .monospaced)
                attributed[run.range].backgroundColor = codeBackground
            }
            if run.link != nil {
                attributed[run.range].foregroundColor = accentColor
            }
        }
        return attributed
    }
}

private struct InlineMarkdownText: View {
    @Environment(\.colorScheme) private var colorScheme
    let text: String
    var size: CGFloat = 13.5
    var weight: Font.Weight = .regular
    var lineSpacing: CGFloat = 3
    var foreground: Color = .primary
    var isStreamingTail: Bool = false

    var body: some View {
        let prepared = isStreamingTail ? MarkdownBlockParser.sanitizeStreamingInline(text) : text
        let attributed = InlineMarkdownCache.shared.attributedString(
            for: prepared,
            size: size,
            weight: weight,
            isDark: colorScheme == .dark
        )
        Text(attributed)
            .font(.system(size: size, weight: weight))
            .lineSpacing(lineSpacing)
            .foregroundStyle(foreground)
            .textSelection(.enabled)
    }
}

private struct ProseBlockView: View {
    let markdown: String
    var isStreamingTail: Bool = false

    private enum ProseElement {
        case heading(level: Int, text: String)
        case bullet(level: Int, text: String)
        case numbered(level: Int, prefix: String, text: String)
        case task(level: Int, checked: Bool, text: String)
        case paragraph(text: String)
    }

    private var elements: [ProseElement] {
        let lines = markdown.components(separatedBy: "\n")
        var result: [ProseElement] = []
        var paragraphBuffer: [String] = []

        func flushParagraph() {
            let joined = paragraphBuffer
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !joined.isEmpty {
                result.append(.paragraph(text: joined))
            }
            paragraphBuffer.removeAll(keepingCapacity: true)
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            // Headings (# through ######)
            if let heading = parseHeading(trimmed) {
                flushParagraph()
                result.append(.heading(level: heading.level, text: heading.text))
                continue
            }

            let leadingSpaces = rawLine.prefix(while: { $0 == " " }).count
                + rawLine.prefix(while: { $0 == "\t" }).count * 2
            let indentLevel = min(4, leadingSpaces / 2)

            // Task list item (`- [ ] `, `- [x] `, `* [ ] `, `* [x] `)
            if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("* [ ] ") {
                flushParagraph()
                result.append(.task(level: indentLevel, checked: false, text: String(trimmed.dropFirst(6))))
                continue
            }
            if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ")
                || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ") {
                flushParagraph()
                result.append(.task(level: indentLevel, checked: true, text: String(trimmed.dropFirst(6))))
                continue
            }

            // Bullet list item (`- ` or `* `)
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flushParagraph()
                result.append(.bullet(level: indentLevel, text: String(trimmed.dropFirst(2))))
                continue
            }

            // Numbered list item (`1. `)
            if let dotRange = trimmed.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                flushParagraph()
                let prefix = String(trimmed[..<dotRange.upperBound]).trimmingCharacters(in: .whitespaces)
                let body = String(trimmed[dotRange.upperBound...])
                result.append(.numbered(level: indentLevel, prefix: prefix, text: body))
                continue
            }

            paragraphBuffer.append(rawLine)
        }

        flushParagraph()
        return result
    }

    private func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        let hashes = trimmed.prefix(while: { $0 == "#" }).count
        guard hashes >= 1 && hashes <= 6 else { return nil }
        let afterHashes = trimmed.dropFirst(hashes)
        guard afterHashes.hasPrefix(" ") else { return nil }
        let text = afterHashes.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (hashes, text)
    }

    private func bulletSymbol(for level: Int) -> String {
        switch level % 3 {
        case 0: return "•"
        case 1: return "◦"
        default: return "▪"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(elements.enumerated()), id: \.offset) { idx, element in
                let isLastElement = isStreamingTail && idx == elements.count - 1
                switch element {
                case .heading(let level, let text):
                    let fontSize: CGFloat = {
                        switch level {
                        case 1: return 17
                        case 2: return 15
                        case 3: return 13.5
                        case 4: return 13
                        default: return 12.5
                        }
                    }()
                    let weight: Font.Weight = level == 1 ? .bold : .semibold
                    let topPadding: CGFloat = {
                        guard idx > 0 else { return 0 }
                        switch level {
                        case 1: return 12
                        case 2: return 10
                        case 3: return 8
                        default: return 6
                        }
                    }()
                    InlineMarkdownText(
                        text: text,
                        size: fontSize,
                        weight: weight,
                        lineSpacing: 2,
                        foreground: level >= 5 ? .secondary : .primary,
                        isStreamingTail: isLastElement
                    )
                    .padding(.top, topPadding)
                    .padding(.bottom, 1)

                case .bullet(let level, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(bulletSymbol(for: level))
                            .font(.system(size: level == 0 ? 13 : 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 10, alignment: .center)
                        InlineMarkdownText(
                            text: text,
                            size: 13.5,
                            lineSpacing: 3.5,
                            isStreamingTail: isLastElement
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, CGFloat(level) * 16 + 2)

                case .numbered(let level, let prefix, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(prefix)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        InlineMarkdownText(
                            text: text,
                            size: 13.5,
                            lineSpacing: 3.5,
                            isStreamingTail: isLastElement
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, CGFloat(level) * 16 + 2)

                case .task(let level, let checked, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(checked ? AskStyle.accent : .secondary)
                        InlineMarkdownText(
                            text: text,
                            size: 13.5,
                            lineSpacing: 3.5,
                            foreground: checked ? .secondary : .primary,
                            isStreamingTail: isLastElement
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, CGFloat(level) * 16 + 2)

                case .paragraph(let text):
                    InlineMarkdownText(
                        text: text,
                        size: 13.5,
                        lineSpacing: 3.5,
                        isStreamingTail: isLastElement
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, idx > 0 ? 2 : 0)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BlockquoteView: View {
    @Environment(\.colorScheme) private var colorScheme
    let markdown: String
    var isStreamingTail: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(AskStyle.accent(for: colorScheme).opacity(0.55))
                .frame(width: 2.5)
            ProseBlockView(markdown: markdown, isStreamingTail: isStreamingTail)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(AskStyle.cardFill(for: colorScheme).opacity(0.85))
        )
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ThematicBreakView: View {
    var body: some View {
        Divider()
            .opacity(0.55)
            .padding(.vertical, 6)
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

            ScrollView(.horizontal, showsIndicators: true) {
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

// MARK: - Responsive GFM Table with Shared Column Tracks & Inline Markdown

enum TableColumnLayout {
    struct Result: Equatable {
        let widths: [CGFloat]
        let needsHorizontalScroll: Bool
    }

    static func computeWidths(
        headers: [String],
        rows: [[String]],
        availableWidth: CGFloat
    ) -> Result {
        guard !headers.isEmpty else {
            return Result(widths: [], needsHorizontalScroll: false)
        }
        let colCount = headers.count
        var minWidths: [CGFloat] = []
        var idealWidths: [CGFloat] = []
        var capWidths: [CGFloat] = []
        var weights: [CGFloat] = []

        for col in 0..<colCount {
            let headerLen = MarkdownBlockParser.visibleText(headers[col]).count
            let cellLens = rows.map { row in
                col < row.count ? MarkdownBlockParser.visibleText(row[col]).count : 0
            }.sorted()
            let maxBodyLen = cellLens.last ?? 0
            let p85Len: Int = {
                guard !cellLens.isEmpty else { return 0 }
                let idx = min(cellLens.count - 1, Int((Double(cellLens.count - 1) * 0.85).rounded()))
                return cellLens[idx]
            }()
            let maxLen = max(headerLen, maxBodyLen)
            let repLen = max(headerLen, p85Len)

            if maxLen <= 4 {
                minWidths.append(36)
                idealWidths.append(42)
                capWidths.append(46)
                weights.append(0.0)
            } else if maxLen <= 16 {
                let ideal = max(92, min(124, CGFloat(maxLen) * 7.2 + 26))
                minWidths.append(88)
                idealWidths.append(ideal)
                capWidths.append(140)
                weights.append(0.55)
            } else if maxLen <= 40 {
                minWidths.append(148)
                idealWidths.append(195)
                capWidths.append(255)
                weights.append(1.0)
            } else {
                minWidths.append(175)
                idealWidths.append(260)
                capWidths.append(430)
                let w = max(1.0, CGFloat(sqrt(Double(max(36, repLen))) / 6.0))
                weights.append(w)
            }
        }

        let totalMin = minWidths.reduce(0, +)
        let targetWidth = max(240, availableWidth)

        if totalMin > targetWidth {
            // Narrow pane: give prose/medium columns comfortable scrolling width rather than crushing words.
            let scrollWidths: [CGFloat] = (0..<colCount).map { col in
                if weights[col] >= 1.2 {
                    return max(minWidths[col], 215)
                } else if weights[col] >= 0.9 {
                    return max(minWidths[col], 172)
                }
                return minWidths[col]
            }
            return Result(widths: scrollWidths, needsHorizontalScroll: true)
        }

        // Fits pane width: distribute remaining space proportionally to flexible columns (respecting caps).
        var widths = minWidths
        var remaining = targetWidth - totalMin
        var activeIndices = (0..<colCount).filter { weights[$0] > 0 && widths[$0] < capWidths[$0] }

        while remaining > 0.5 && !activeIndices.isEmpty {
            let weightSum = activeIndices.reduce(CGFloat(0)) { $0 + weights[$1] }
            guard weightSum > 0 else { break }
            var distributed: CGFloat = 0
            var nextActive: [Int] = []

            for idx in activeIndices {
                let share = remaining * (weights[idx] / weightSum)
                let headroom = capWidths[idx] - widths[idx]
                let applied = min(share, headroom)
                widths[idx] += applied
                distributed += applied
                if widths[idx] + 0.5 < capWidths[idx] {
                    nextActive.append(idx)
                }
            }

            if distributed < 0.25 { break }
            remaining -= distributed
            activeIndices = nextActive
        }

        // If every column hit its cap and a little width remains, leave it neatly on the widest prose column.
        if remaining > 0.5, let widest = (0..<colCount).max(by: { weights[$0] < weights[$1] }) {
            widths[widest] += remaining
        }

        return Result(widths: widths, needsHorizontalScroll: false)
    }
}

private struct TableBlockView: View {
    @Environment(\.colorScheme) private var colorScheme
    let headers: [String]
    let alignments: [MarkdownTableAlignment]
    let rows: [[String]]
    let availableWidth: CGFloat
    var isStreamingTail: Bool = false
    var copied: Bool = false
    var onCopyTable: () -> Void = {}

    private var effectiveWidth: CGFloat {
        max(240, availableWidth)
    }

    private func cellAlignment(for col: Int) -> Alignment {
        guard col < alignments.count else { return .topLeading }
        switch alignments[col] {
        case .leading: return .topLeading
        case .center: return .top
        case .trailing: return .topTrailing
        }
    }

    private func textAlignment(for col: Int) -> TextAlignment {
        guard col < alignments.count else { return .leading }
        switch alignments[col] {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var body: some View {
        let layout = TableColumnLayout.computeWidths(
            headers: headers,
            rows: rows,
            availableWidth: effectiveWidth
        )
        let bgSurface = colorScheme == .dark ? Color.white.opacity(0.03) : Color(nsColor: .textBackgroundColor).opacity(0.65)

        VStack(alignment: .leading, spacing: 0) {
            // Subtle utility bar keeps Copy Table out of header cell text.
            HStack(spacing: 8) {
                Text("\(rows.count) \(rows.count == 1 ? "row" : "rows")")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.85))
                Spacer()
                Button(action: onCopyTable) {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "tablecells")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(copied ? AskStyle.visionGreen : .secondary)
                        Text(copied ? "Copied TSV" : "Copy table")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(copied ? AskStyle.visionGreen : .secondary)
                    }
                }
                .buttonStyle(.plain)
                .help("Copy table as tab-separated values")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity)
            .background(AskStyle.titleBarFill(for: colorScheme))

            Divider().opacity(0.4)

            if layout.needsHorizontalScroll {
                ZStack(alignment: .trailing) {
                    ScrollView(.horizontal, showsIndicators: true) {
                        tableGrid(colWidths: layout.widths)
                    }
                    .frame(maxWidth: .infinity)
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.9), location: 1),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 28)
                    .allowsHitTesting(false)
                }
                .frame(maxWidth: .infinity)
                .clipped()
            } else {
                tableGrid(colWidths: layout.widths)
            }
        }
        .frame(width: effectiveWidth, alignment: .leading)
        .background(bgSurface)
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay(
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(AskStyle.subtleBorder(for: colorScheme), lineWidth: 0.75)
        )
    }

    private func tableGrid(colWidths: [CGFloat]) -> some View {
        let headerBg = AskStyle.pillFill(for: colorScheme)
        let stripeBg = AskStyle.cardFill(for: colorScheme).opacity(0.55)

        return Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(0..<headers.count, id: \.self) { colIdx in
                    let width = colIdx < colWidths.count ? colWidths[colIdx] : 120
                    InlineMarkdownText(
                        text: headers[colIdx],
                        size: 11.5,
                        weight: .semibold,
                        lineSpacing: 2,
                        foreground: .primary.opacity(0.88),
                        isStreamingTail: false
                    )
                    .multilineTextAlignment(textAlignment(for: colIdx))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(width: width, alignment: cellAlignment(for: colIdx))
                    .frame(maxHeight: .infinity, alignment: cellAlignment(for: colIdx))
                    .background(headerBg)
                }
            }

            ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                let rowBg = rowIdx % 2 == 1 ? stripeBg : Color.clear
                GridRow {
                    ForEach(0..<headers.count, id: \.self) { colIdx in
                        let width = colIdx < colWidths.count ? colWidths[colIdx] : 120
                        let cellText = colIdx < row.count ? row[colIdx] : ""
                        let isTrailingCell = isStreamingTail
                            && rowIdx == rows.count - 1
                            && colIdx == headers.count - 1
                        InlineMarkdownText(
                            text: cellText,
                            size: 12.2,
                            weight: .regular,
                            lineSpacing: 2.5,
                            foreground: .primary.opacity(0.92),
                            isStreamingTail: isTrailingCell
                        )
                        .multilineTextAlignment(textAlignment(for: colIdx))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(width: width, alignment: cellAlignment(for: colIdx))
                        .frame(maxHeight: .infinity, alignment: cellAlignment(for: colIdx))
                        .background(rowBg)
                        .overlay(alignment: .top) {
                            Divider().opacity(0.32)
                        }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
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

/// Collapsible tool activity disclosure matching `ThinkingTraceSection`.
/// Keeps the viewport calm with a single summary row instead of 3+ rows of pills.
private struct ToolActivitySection: View {
    @Environment(\.colorScheme) private var colorScheme
    let activities: [AskToolActivity]
    let isAnswerStarted: Bool
    @State private var isExpanded: Bool
    @State private var isHoveringToggle = false

    init(activities: [AskToolActivity], isAnswerStarted: Bool = true, initiallyExpanded: Bool = false) {
        self.activities = activities
        self.isAnswerStarted = isAnswerStarted
        self._isExpanded = State(initialValue: initiallyExpanded)
    }

    private var summary: AskToolActivitySummary {
        AskToolActivitySummary(activities: activities)
    }

    var body: some View {
        let info = summary
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    if info.runningCount > 0 {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    } else if info.succeededCount == 0 && info.failedCount > 0 {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                    } else {
                        Image(systemName: "globe")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(AskStyle.accent(for: colorScheme).opacity(0.85))
                    }

                    Text(info.collapsedHeadline)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.74))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if info.runningCount == 0 && info.succeededCount > 0 && info.failedCount > 0 {
                        Text("\(info.failedCount) failed")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.orange.opacity(0.14)))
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

            if isExpanded {
                HStack(alignment: .top, spacing: 11) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(AskStyle.subtleBorder(for: colorScheme).opacity(1.35))
                        .frame(width: 2)

                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(info.groups) { group in
                            HStack(spacing: 6) {
                                if group.isRunning {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .scaleEffect(0.68)
                                        .frame(width: 12, height: 12)
                                } else if group.isError {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.orange)
                                        .frame(width: 12)
                                } else {
                                    Image(systemName: iconName(for: group.toolName))
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 12)
                                }

                                Text(group.displayLabel)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(group.isError ? Color.primary.opacity(0.75) : Color.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Spacer(minLength: 6)

                                if group.isError {
                                    Text("failed")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(.orange.opacity(0.9))
                                }

                                if group.count > 1 {
                                    Text("×\(group.count)")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary.opacity(0.8))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(AskStyle.cardFill(for: colorScheme)))
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 2)
                .padding(.bottom, 2)
            }
        }
    }

    private func iconName(for toolName: String) -> String {
        if toolName.hasPrefix("weather_") { return "cloud.sun.fill" }
        if toolName == AskLocalContextFormatter.timeToolName { return "clock" }
        if toolName == AskLocalContextFormatter.locationToolName { return "location.fill" }
        if toolName == "web_search" { return "magnifyingglass" }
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

/// Which persona the next answer uses. Left out until a persona exists.
private struct PersonaPickerPill: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var controller: AskController

    var body: some View {
        let options = controller.personaOptions
        if !options.isEmpty {
            Menu {
                ForEach(options) { option in
                    Button {
                        controller.choosePersona(option.value)
                    } label: {
                        Label("\(option.title) · \(option.detail)",
                              systemImage: controller.isPersonaChosen(option) ? "checkmark" : "")
                    }
                }
                Divider()
                Button("Edit Personas…") { controller.openSettings() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "theatermasks")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(controller.currentPersona?.name ?? "No persona")
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 130, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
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
            .help(controller.currentPersona.map { "Persona: \($0.name). \(AskPersonaRules.detail($0))" } ?? "Answers use QuickScribe's usual style.")
            .accessibilityLabel("Persona: \(controller.currentPersona?.name ?? "none")")
        }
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
