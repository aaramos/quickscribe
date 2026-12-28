import AppKit
import QuickScribeCore
import SwiftUI

/// Non-activating NSPanel that never steals keyboard focus unless explicitly allowed.
final class NonActivatingAskPanel: NSPanel {
    var allowsKeyFocus: Bool = false
    var onCloseRequested: (() -> Void)?
    var onMinimizeRequested: (() -> Void)?

    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }

    /// An ordinary-level panel of an app that is not in front does not come forward by
    /// itself when clicked, since the click does not activate the app.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, level == .normal { orderFrontRegardless() }
        super.sendEvent(event)
    }

    override func mouseDown(with event: NSEvent) {
        allowsKeyFocus = true
        makeKey()
        super.mouseDown(with: event)
    }

    override func performClose(_ sender: Any?) {
        if let onCloseRequested {
            onCloseRequested()
        } else {
            super.performClose(sender)
        }
    }

    override func performMiniaturize(_ sender: Any?) {
        if let onMinimizeRequested {
            onMinimizeRequested()
        } else {
            super.performMiniaturize(sender)
        }
    }

    override func miniaturize(_ sender: Any?) {
        if let onMinimizeRequested {
            onMinimizeRequested()
        } else {
            super.miniaturize(sender)
        }
    }
}

/// Manages the floating Ask panels: a borderless corner pill and a native resizable/movable macOS widget window.
@MainActor
final class AskPaneController: NSObject, NSWindowDelegate {
    private let controller: AskController
    private let pillPanel: NonActivatingAskPanel
    private let pillHostingView: NSHostingView<AskPillRootView>
    private let panePanel: NonActivatingAskPanel
    private let paneHostingView: NSHostingView<AskPaneRootView>
    private var localKeyMonitor: Any?
    private var appearanceObservation: NSKeyValueObservation?
    private var occlusionObserver: NSObjectProtocol?
    private var occlusionCheck: DispatchWorkItem?
    private var lastWindowState: AskWindowState = .hidden

    private static let paneFrameKey = "ask.pane.frame.v1"
    private static let defaultPaneSize = NSSize(width: 580, height: 540)
    private static let defaultConfirmSize = NSSize(width: 580, height: 440)
    private static let defaultErrorSize = NSSize(width: 480, height: 320)
    static let minPaneSize = NSSize(width: 440, height: 240)
    private static let cornerInset: CGFloat = 18
    private static let occlusionSettleSeconds = 0.6

    init(controller: AskController) {
        self.controller = controller

        self.pillPanel = NonActivatingAskPanel(
            contentRect: NSRect(origin: .zero, size: NSSize(width: 190, height: 48)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.pillHostingView = NSHostingView(rootView: AskPillRootView(controller: controller))

        self.panePanel = NonActivatingAskPanel(
            contentRect: NSRect(origin: .zero, size: Self.defaultPaneSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.paneHostingView = NSHostingView(rootView: AskPaneRootView(
            controller: controller,
            onRequestFocus: {},
            onBeginDrag: {}
        ))
        super.init()

        paneHostingView.rootView = AskPaneRootView(
            controller: controller,
            onRequestFocus: { [weak self] in self?.focusPane() },
            onBeginDrag: {}
        )

        pillPanel.appearance = nil
        pillPanel.isFloatingPanel = true
        pillPanel.level = .floating
        pillPanel.hidesOnDeactivate = false
        pillPanel.isOpaque = false
        pillPanel.backgroundColor = .clear
        pillPanel.hasShadow = true
        pillPanel.isMovableByWindowBackground = false
        pillPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        pillPanel.contentView = pillHostingView

        panePanel.appearance = nil
        panePanel.title = "QuickScribe Ask"
        panePanel.titlebarAppearsTransparent = true
        panePanel.titleVisibility = .hidden
        // An ordinary window: it opens in front, and a window clicked afterwards covers it
        // like any other. Only the corner pill stays above everything.
        panePanel.isFloatingPanel = false
        panePanel.level = .normal
        panePanel.hidesOnDeactivate = false
        panePanel.isOpaque = false
        panePanel.backgroundColor = .clear
        panePanel.hasShadow = true
        panePanel.isMovable = true
        panePanel.isMovableByWindowBackground = true
        // Stays on the desktop it was opened on, and comes to the current one when asked for.
        panePanel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        // Otherwise SwiftUI replaces the window's size limits with ones from its content.
        paneHostingView.sizingOptions = []
        panePanel.contentView = paneHostingView
        panePanel.minSize = Self.minPaneSize
        panePanel.delegate = self
        panePanel.onCloseRequested = { [weak self] in
            self?.controller.close()
        }
        panePanel.onMinimizeRequested = { [weak self] in
            self?.handleMinimizeRequest()
        }

        // Local Esc monitor ONLY: never intercepts Escape in other apps while unfocused.
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53, self.panePanel.isVisible else { return event }
            let consumed = MainActor.assumeIsolated {
                self.controller.handleEscape(paneHasFocus: self.panePanel.isKeyWindow)
            }
            return consumed ? nil : event
        }

        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.panePanel.invalidateShadow()
                self.pillPanel.invalidateShadow()
                self.paneHostingView.needsDisplay = true
                self.pillHostingView.needsDisplay = true
            }
        }

        controller.onStateChanged = { [weak self] newState in
            self?.apply(state: newState)
        }
        controller.onHideForPicture = { [weak self] hide in
            self?.panePanel.alphaValue = hide ? 0 : 1
            self?.pillPanel.alphaValue = hide ? 0 : 1
            // Or it would catch the scrolling meant for the window behind it.
            self?.panePanel.ignoresMouseEvents = hide
            self?.pillPanel.ignoresMouseEvents = hide
        }
        controller.onFocusRequested = { [weak self] in self?.focusPane() }

        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: panePanel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.paneOcclusionChanged() }
        }
    }

    /// An answer wholly covered by other windows (or left behind on another desktop) would be
    /// hard to find again, so it shrinks to the corner pill, which stays on top. A window
    /// that is only partly covered stays where it is.
    private func paneOcclusionChanged() {
        occlusionCheck?.cancel()
        guard paneIsOutOfSight else { return }
        // Opening, moving between desktops and waking the screen all pass through "covered".
        let check = DispatchWorkItem { [weak self] in
            guard let self, self.paneIsOutOfSight else { return }
            self.handleMinimizeRequest()
        }
        occlusionCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.occlusionSettleSeconds, execute: check)
    }

    private var paneIsOutOfSight: Bool {
        guard panePanel.isVisible, panePanel.alphaValue > 0, !panePanel.isKeyWindow else { return false }
        return !panePanel.occlusionState.contains(.visible)
    }

    deinit {
        appearanceObservation?.invalidate()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
    }

    private func focusPane() {
        panePanel.allowsKeyFocus = true
        panePanel.makeKeyAndOrderFront(nil)
    }

    private func handleMinimizeRequest() {
        switch controller.model.state {
        case .streaming, .done:
            controller.minimize()
        default:
            break
        }
    }

    private func currentScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func apply(state: AskWindowState) {
        let previousState = lastWindowState
        lastWindowState = state
        guard let screen = currentScreen() else { return }
        let visible = screen.visibleFrame

        switch state {
        case .hidden:
            panePanel.allowsKeyFocus = false
            panePanel.orderOut(nil)
            pillPanel.orderOut(nil)

        case .pill:
            panePanel.orderOut(nil)
            let size = NSSize(width: 190, height: 48)
            let origin = pillOrigin(in: visible, size: size, corner: controller.settings.pillCorner)
            pillPanel.setFrame(NSRect(origin: origin, size: size), display: true)
            pillPanel.orderFrontRegardless()

        case .confirming:
            pillPanel.orderOut(nil)
            panePanel.standardWindowButton(.miniaturizeButton)?.isEnabled = false
            panePanel.standardWindowButton(.zoomButton)?.isEnabled = true
            let wasConfirming: Bool
            if case .confirming = previousState { wasConfirming = true } else { wasConfirming = false }
            if !wasConfirming || !panePanel.isVisible {
                let size = Self.defaultConfirmSize
                let origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2 + 40)
                panePanel.setFrame(clamped(NSRect(origin: origin, size: size), within: visible), display: true)
            }
            panePanel.allowsKeyFocus = true
            NSApp.activate(ignoringOtherApps: false)
            panePanel.makeKeyAndOrderFront(nil)

        case .streaming, .done:
            pillPanel.orderOut(nil)
            panePanel.standardWindowButton(.miniaturizeButton)?.isEnabled = true
            panePanel.standardWindowButton(.zoomButton)?.isEnabled = true
            let wasConversation = (previousState == .streaming || previousState == .done)
            // A new question brings the answer forward again, wherever the window had got to.
            let newTurn = state == .streaming && previousState == .done
            if newTurn, panePanel.isVisible {
                panePanel.orderFrontRegardless()
            }
            if !wasConversation || !panePanel.isVisible {
                if !panePanel.isKeyWindow {
                    panePanel.allowsKeyFocus = false
                }
                let target = restoredPaneFrame(in: visible)
                panePanel.setFrame(target, display: true)
                panePanel.orderFrontRegardless()
            }

        case .error:
            pillPanel.orderOut(nil)
            panePanel.standardWindowButton(.miniaturizeButton)?.isEnabled = false
            panePanel.standardWindowButton(.zoomButton)?.isEnabled = false
            let wasError: Bool
            if case .error = previousState { wasError = true } else { wasError = false }
            if !wasError || !panePanel.isVisible {
                let size = Self.defaultErrorSize
                let origin = NSPoint(
                    x: visible.maxX - size.width - Self.cornerInset,
                    y: visible.maxY - size.height - Self.cornerInset
                )
                panePanel.allowsKeyFocus = false
                panePanel.setFrame(clamped(NSRect(origin: origin, size: size), within: visible), display: true)
                panePanel.orderFrontRegardless()
            }
        }
    }

    private func pillOrigin(in visible: NSRect, size: NSSize, corner: PillCorner) -> NSPoint {
        switch corner {
        case .topRight:
            return NSPoint(x: visible.maxX - size.width - Self.cornerInset, y: visible.maxY - size.height - 10)
        case .topLeft:
            return NSPoint(x: visible.minX + Self.cornerInset, y: visible.maxY - size.height - 10)
        case .bottomRight:
            return NSPoint(x: visible.maxX - size.width - Self.cornerInset, y: visible.minY + Self.cornerInset)
        case .bottomLeft:
            return NSPoint(x: visible.minX + Self.cornerInset, y: visible.minY + Self.cornerInset)
        }
    }

    private func restoredPaneFrame(in visible: NSRect) -> NSRect {
        if let saved = UserDefaults.standard.string(forKey: Self.paneFrameKey) {
            let rect = NSRectFromString(saved)
            if rect.width >= Self.minPaneSize.width && rect.height >= Self.minPaneSize.height {
                return clamped(rect, within: visible)
            }
        }
        let origin = NSPoint(
            x: visible.maxX - Self.defaultPaneSize.width - Self.cornerInset,
            y: visible.maxY - Self.defaultPaneSize.height - Self.cornerInset
        )
        return clamped(NSRect(origin: origin, size: Self.defaultPaneSize), within: visible)
    }

    private func clamped(_ rect: NSRect, within visible: NSRect) -> NSRect {
        var r = rect
        r.size.width = min(max(r.size.width, Self.minPaneSize.width), visible.width - 20)
        r.size.height = min(max(r.size.height, Self.minPaneSize.height), visible.height - 20)
        r.origin.x = min(max(r.origin.x, visible.minX + 10), visible.maxX - r.size.width - 10)
        r.origin.y = min(max(r.origin.y, visible.minY + 10), visible.maxY - r.size.height - 10)
        return r
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        controller.close()
        return false
    }

    func windowDidMove(_ notification: Notification) {
        savePaneFrameIfExpanded()
    }

    func windowDidResize(_ notification: Notification) {
        savePaneFrameIfExpanded()
    }

    private func savePaneFrameIfExpanded() {
        switch controller.model.state {
        case .streaming, .done:
            UserDefaults.standard.set(NSStringFromRect(panePanel.frame), forKey: Self.paneFrameKey)
        default:
            break
        }
    }
}
