import AppKit
import SwiftUI

/// Where on the Ask window a resize drag started. The top edge always stays put.
enum AskPaneResizeEdge: CaseIterable {
    case bottom, bottomLeft, bottomRight

    /// The frame after the mouse moved by (dx, dy) in screen points, never smaller than `minSize`.
    func resized(_ frame: NSRect, dx: CGFloat, dy: CGFloat, minSize: NSSize) -> NSRect {
        var r = frame
        r.size.height = max(minSize.height, frame.height - dy)
        r.origin.y = frame.maxY - r.height
        switch self {
        case .bottom:
            break
        case .bottomRight:
            r.size.width = max(minSize.width, frame.width + dx)
        case .bottomLeft:
            r.size.width = max(minSize.width, frame.width - dx)
            r.origin.x = frame.maxX - r.width
        }
        return r
    }

    var cursor: NSCursor {
        switch self {
        case .bottom: return .frameResize(position: .bottom, directions: .all)
        case .bottomLeft: return .frameResize(position: .bottomLeft, directions: .all)
        case .bottomRight: return .frameResize(position: .bottomRight, directions: .all)
        }
    }
}

/// A grab area for resizing the Ask window. The system's own is about 3 points deep at
/// the bottom, and a drag that starts just above it moves the window instead, because
/// the window moves by its background.
struct AskPaneResizeHandle: NSViewRepresentable {
    let edge: AskPaneResizeEdge

    func makeNSView(context: Context) -> HandleView { HandleView(edge: edge) }
    func updateNSView(_ nsView: HandleView, context: Context) {}

    final class HandleView: NSView {
        let edge: AskPaneResizeEdge
        private var start: (mouse: NSPoint, frame: NSRect)?

        init(edge: AskPaneResizeEdge) {
            self.edge = edge
            super.init(frame: .zero)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func cursorUpdate(with event: NSEvent) { edge.cursor.set() }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            start = (NSEvent.mouseLocation, window.frame)
        }

        // Screen positions, because the window's own origin moves during the drag.
        override func mouseDragged(with event: NSEvent) {
            guard let window, let start else { return }
            let mouse = NSEvent.mouseLocation
            window.setFrame(edge.resized(start.frame, dx: mouse.x - start.mouse.x, dy: mouse.y - start.mouse.y,
                                         minSize: window.minSize), display: true)
        }

        override func mouseUp(with event: NSEvent) { start = nil }
    }
}

/// The three grab areas along the bottom of the Ask window, with a small visible grip.
struct AskPaneResizeHandles: View {
    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            AskPaneResizeHandle(edge: .bottomLeft).frame(width: 18, height: 18)
            AskPaneResizeHandle(edge: .bottom).frame(height: 10)
                .overlay(
                    Capsule().fill(Color.primary.opacity(0.22))
                        .frame(width: 36, height: 4)
                        .allowsHitTesting(false)
                )
            AskPaneResizeHandle(edge: .bottomRight).frame(width: 18, height: 18)
        }
        .accessibilityHidden(true)
    }
}
