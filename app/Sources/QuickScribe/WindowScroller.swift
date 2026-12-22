import AppKit
import ApplicationServices
import QuickScribeCore
import ScreenCaptureKit

/// Scrolls another app's window the way a mouse wheel would, and photographs it.
/// Uses the same permission QuickScribe already has for typing into apps.
final class WindowScroller: ScrollingWindow, @unchecked Sendable {
    let visibleHeight: Double
    private let filter: SCContentFilter
    private let point: CGPoint
    private let bar: AXUIElement?
    private let lock = NSLock()
    private var stopped = false
    private var useBar = false
    private var monitors: [Any] = []
    private let cursor = CGEvent(source: nil)?.location

    /// Nil when QuickScribe may not control other apps, or the window can't be found.
    @MainActor
    init?(filter: SCContentFilter) async {
        guard AXIsProcessTrusted(), let window = filter.includedWindows.first,
              let pid = window.owningApplication?.processID else { return nil }
        let frame = window.frame
        let found = await Task.detached { WindowScroller.find(pid: pid, frame: frame) }.value
        guard let found else { return nil }
        self.filter = filter
        visibleHeight = found.area.height
        point = CGPoint(x: found.area.midX, y: found.area.midY)
        bar = found.bar
        NSRunningApplication(processIdentifier: pid)?.activate()
        AXUIElementPerformAction(found.window, kAXRaiseAction as CFString)
        try? await Task.sleep(for: .milliseconds(350))
        let escape: (NSEvent) -> Void = { [weak self] in if $0.keyCode == 53 { self?.stop() } }
        monitors = [NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: escape) as Any,
                    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { escape($0); return $0 } as Any]
    }

    @MainActor
    func finish() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        if let cursor { CGWarpMouseCursorPosition(cursor) }
    }

    private func stop() { lock.withLock { stopped = true } }
    var stopRequested: Bool { lock.withLock { stopped } || CGEventSource.keyState(.combinedSessionState, key: 53) }

    /// The second way, for a window that ignores the wheel: move its scroll bar.
    /// False when it has none.
    func switchToScrollBar() -> Bool {
        guard bar != nil, !useBar else { return false }
        useBar = true
        return true
    }

    func picture(small: Bool) async throws -> CGImage {
        try await SystemScreenPicker.picture(filter, scale: small ? 1 : CGFloat(filter.pointPixelScale))
    }

    func scroll(by points: Double) async {
        if useBar { return moveBar(by: points) }
        // The wheel goes to whatever is under the pointer.
        CGWarpMouseCursorPosition(point)
        var left = Int32(points.rounded())
        // Several small turns, because some apps cap a large one.
        while left != 0 {
            let part = max(-240, min(240, left))
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -part, wheel2: 0, wheel3: 0)
            event?.location = point
            event?.post(tap: .cghidEventTap)
            left -= part
            try? await Task.sleep(for: .milliseconds(8))
        }
    }

    private func moveBar(by points: Double) {
        guard let bar, let now = Self.value(bar, kAXValueAttribute) as? Double else { return }
        // The thumb is as long, against its track, as the visible part is against the whole.
        let thumb = Self.children(bar).first { Self.value($0, kAXRoleAttribute) as? String == kAXValueIndicatorRole }
        let share = thumb.flatMap(Self.frame).flatMap { t in Self.frame(bar).map { t.height / max(1, $0.height) } } ?? 0.2
        guard share > 0, share < 1 else { return }
        let hidden = visibleHeight / share - visibleHeight
        AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, min(1, max(0, now + points / hidden)) as CFNumber)
    }

    // MARK: Finding the part that scrolls

    private struct Found: @unchecked Sendable { let window: AXUIElement; let area: CGRect; let bar: AXUIElement? }

    private static func find(pid: pid_t, frame: CGRect) -> Found? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let windows = value(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        func distance(_ w: AXUIElement) -> CGFloat {
            guard let f = self.frame(w) else { return .infinity }
            return abs(f.minX - frame.minX) + abs(f.minY - frame.minY) + abs(f.width - frame.width) + abs(f.height - frame.height)
        }
        guard let window = windows.min(by: { distance($0) < distance($1) }), distance(window) < 40 else { return nil }

        // The largest scrolling area. Windows with several get their main one.
        var best: (area: CGRect, bar: AXUIElement?)?
        var queue = [window], seen = 0
        let deadline = Date().addingTimeInterval(1.5)
        while !queue.isEmpty, seen < 1_500, Date() < deadline {
            let element = queue.removeFirst()
            seen += 1
            if let role = value(element, kAXRoleAttribute) as? String, role == kAXScrollAreaRole || role == "AXWebArea",
               let area = self.frame(element)?.intersection(frame), !area.isNull, area.height > 80 {
                let bar = value(element, kAXVerticalScrollBarAttribute).map { $0 as! AXUIElement }
                if area.width * area.height > (best.map { $0.area.width * $0.area.height } ?? 0) { best = (area, bar) }
            }
            queue += children(element)
        }
        return Found(window: window, area: best?.area ?? frame.insetBy(dx: 0, dy: min(60, frame.height / 6)), bar: best?.bar)
    }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
    }
    private static func children(_ element: AXUIElement) -> [AXUIElement] { value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let p = value(element, kAXPositionAttribute), let s = value(element, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
}

/// Says what is happening while Ask's own window is out of the way.
@MainActor
final class ScrollingNotice {
    private let panel: NSPanel

    init() {
        let label = NSTextField(labelWithString: "Reading the whole window. Press Esc to stop.")
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 32, height: label.frame.height + 18)
        let back = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        back.material = .hudWindow
        back.state = .active
        back.wantsLayer = true
        back.layer?.cornerRadius = size.height / 2
        back.layer?.masksToBounds = true
        label.setFrameOrigin(NSPoint(x: 16, y: 9))
        back.addSubview(label)
        panel = NSPanel(contentRect: back.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = back
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.midX - size.width / 2, y: screen.maxY - size.height - 12))
        }
        panel.orderFrontRegardless()
    }
    func close() { panel.close() }
}
