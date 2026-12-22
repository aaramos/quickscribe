import CoreGraphics
import Foundation

/// A window that can be scrolled and photographed. The app's version drives another
/// app's window; tests drive one of their own.
public protocol ScrollingWindow: AnyObject, Sendable {
    /// How far one screenful is, in points.
    var visibleHeight: Double { get }
    /// `small` is for comparing, and can be a fraction of the size.
    func picture(small: Bool) async throws -> CGImage
    /// Down is positive.
    func scroll(by points: Double) async
    /// True once the person presses Esc.
    var stopRequested: Bool { get }
}

public struct ScrolledPictures: @unchecked Sendable {
    public enum Ending: Sendable { case bottom, limit, stopped, didNotScroll }
    public let first: CGImage
    /// The screens after the first, compressed so a long window doesn't fill memory.
    public let more: [Data]
    public let ending: Ending
}

/// Scrolls a window from top to bottom, one picture per step, then puts it back.
public enum ScrollCapture {
    public static let maxScreens = 20
    static let maxStepsUp = 60
    /// Enough overlap to join the words of one screen to the next.
    static let stepFraction = 0.7

    public static func run(_ window: ScrollingWindow, settle: Duration = .milliseconds(90)) async throws -> ScrolledPictures {
        let step = max(40, (window.visibleHeight * stepFraction).rounded())
        let start = try await settled(window, settle)
        var here = start
        var stepsUp = 0
        while stepsUp < maxStepsUp, !window.stopRequested {
            await window.scroll(by: -step)
            let next = try await settled(window, settle)
            guard PictureShape.moved(from: next, to: here) else { break }
            here = next
            stepsUp += 1
        }

        let first = try await window.picture(small: false)
        var more: [Data] = []
        var ending = ScrolledPictures.Ending.limit
        while more.count + 1 < maxScreens {
            if window.stopRequested { ending = .stopped; break }
            await window.scroll(by: step)
            let next = try await settled(window, settle)
            guard PictureShape.moved(from: here, to: next) else {
                ending = more.isEmpty && stepsUp == 0 ? .didNotScroll : .bottom
                break
            }
            here = next
            guard let picture = AskScreen.jpeg(try await window.picture(small: false), maxPixels: .max, quality: 0.92) else { break }
            more.append(picture)
        }
        if ending != .didNotScroll { try? await putBack(window, start, stepsUp: stepsUp, stepsDown: more.count + 1, step: step, settle) }
        return ScrolledPictures(first: first, more: more, ending: ending)
    }

    /// Up to the top, down the steps it took to get there, then the last bit by eye:
    /// the final step up is usually a short one.
    private static func putBack(_ window: ScrollingWindow, _ start: PictureShape, stepsUp: Int, stepsDown: Int,
                                step: Double, _ settle: Duration) async throws {
        for _ in 0...stepsDown { await window.scroll(by: -step) }
        for _ in 0..<stepsUp { await window.scroll(by: step) }
        guard stepsUp > 0 else { return }
        let now = try await settled(window, settle)
        if let rows = PictureShape.shift(from: start, to: now) {
            await window.scroll(by: -Double(rows) / Double(start.rows) * start.points)
        }
    }

    /// Waits for smooth scrolling to end. A playing video never settles, so it stops waiting.
    private static func settled(_ window: ScrollingWindow, _ pause: Duration) async throws -> PictureShape {
        try await Task.sleep(for: pause)
        var last = PictureShape(try await window.picture(small: true))
        for _ in 0..<12 {
            try await Task.sleep(for: pause)
            let next = PictureShape(try await window.picture(small: true))
            if PictureShape.changed(last, next) < 0.001 { return next }
            last = next
        }
        return last
    }
}

/// A picture reduced to a few numbers per row, to see whether and how far it moved.
struct PictureShape: Sendable {
    static let columns = 48
    let rows: Int
    let points: Double
    let cells: [Float]

    /// `points` is the picture's height on screen. Pictures here are taken at one pixel per point.
    init(_ image: CGImage) {
        let rows = max(1, min(image.height, 1_200)), width = max(Self.columns, min(image.width, 960))
        var gray = [UInt8](repeating: 255, count: rows * width)
        gray.withUnsafeMutableBytes { bytes in
            guard let c = CGContext(data: bytes.baseAddress, width: width, height: rows, bitsPerComponent: 8, bytesPerRow: width,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: rows))
        }
        var cells = [Float](repeating: 0, count: rows * Self.columns)
        let block = width / Self.columns
        for r in 0..<rows {
            for k in 0..<Self.columns {
                var sum = 0
                for x in (k * block)..<((k + 1) * block) { sum += Int(gray[r * width + x]) }
                cells[r * Self.columns + k] = Float(sum) / Float(block)
            }
        }
        self.rows = rows
        self.points = Double(image.height)
        self.cells = cells
    }

    static func changed(_ a: PictureShape, _ b: PictureShape) -> Double {
        guard a.rows == b.rows else { return 1 }
        var n = 0
        for i in a.cells.indices where abs(a.cells[i] - b.cells[i]) > 6 { n += 1 }
        return Double(n) / Double(a.cells.count)
    }

    /// Whether going down turned `a` into `b`. A blinking cursor or a playing video isn't scrolling.
    static func moved(from a: PictureShape, to b: PictureShape) -> Bool {
        let change = changed(a, b)
        guard change > 0.002 else { return false }
        return change > 0.3 || shift(from: a, to: b).map { $0 > 0 } == true
    }

    /// How many rows the changed part of the picture went up from `a` to `b` (negative: down),
    /// or nil when no movement explains the change.
    static func shift(from a: PictureShape, to b: PictureShape) -> Int? {
        guard a.rows == b.rows else { return nil }
        let n = columns
        // Only what changed: headers and sidebars that stay put would vote for no movement.
        var top = a.rows, bottom = -1, left = n, right = -1
        for r in 0..<a.rows {
            for k in 0..<n where abs(a.cells[r * n + k] - b.cells[r * n + k]) > 6 {
                top = min(top, r); bottom = max(bottom, r); left = min(left, k); right = max(right, k)
            }
        }
        guard bottom > top else { return nil }
        let height = bottom - top + 1
        func difference(_ d: Int) -> Float {
            // Row r of b was row r + d of a.
            let from = max(top, top - d), to = min(bottom, bottom - d)
            var sum: Float = 0
            for r in from...to {
                for k in left...right { sum += abs(a.cells[(r + d) * n + k] - b.cells[r * n + k]) }
            }
            return sum / Float((to - from + 1) * (right - left + 1))
        }
        let still = difference(0)
        var best = 0, least = still
        let reach = Int(Double(height) * 0.9)
        guard reach >= 1 else { return nil }
        for d in 1...reach {
            for s in [d, -d] {
                let v = difference(s)
                if v < least { least = v; best = s }
            }
        }
        return best != 0 && least < still * 0.6 ? best : nil
    }
}

/// One line of words and where it was, as fractions of the picture, from the top.
struct ScreenLine: Equatable, Sendable {
    let text: String
    let x: Double
    let y: Double
}

/// Joins the words of overlapping screens without repeating them.
enum ScreenWords {
    private static let near = 0.006

    static func join(_ screens: [[ScreenLine]]) -> String {
        let screens = withoutFixedParts(screens)
        guard var kept = screens.first.map({ [$0] }) else { return "" }
        for screen in screens.dropFirst() {
            guard let d = shift(kept[kept.count - 1], screen),
                  let low = screen.map(\.y).min(), let high = kept[kept.count - 1].map(\.y).max(), low + d <= high + near else {
                kept.append(screen)
                continue
            }
            // Change over in the middle of the overlap: a line cut by either edge reads wrong.
            let seam = (low + d + high) / 2
            let before = kept[kept.count - 1].filter { $0.y < seam }
            kept[kept.count - 1] = before
            kept.append(screen.filter { $0.y + d >= seam })
        }
        return kept.flatMap { $0 }.map(\.text).joined(separator: "\n")
    }

    /// How far the lines went up, by the most lines that agree.
    static func shift(_ a: [ScreenLine], _ b: [ScreenLine]) -> Double? {
        // A word repeated down a column matches itself at every row, so lines found once decide.
        func single(_ lines: [ScreenLine]) -> [ScreenLine] {
            lines.filter { line in lines.filter { $0.text == line.text && abs($0.x - line.x) < near }.count == 1 }
        }
        return agreed(single(a), single(b)) ?? agreed(a, b)
    }

    private static func agreed(_ a: [ScreenLine], _ b: [ScreenLine]) -> Double? {
        var gaps: [Double] = []
        for line in b {
            for other in a where other.text == line.text && abs(other.x - line.x) < near && other.y - line.y > near {
                gaps.append(other.y - line.y)
            }
        }
        func votes(_ gap: Double) -> [Double] { gaps.filter { abs($0 - gap) < near } }
        guard let best = gaps.max(by: { votes($0).count < votes($1).count }) else { return nil }
        let agreeing = votes(best)
        return agreeing.reduce(0, +) / Double(agreeing.count)
    }

    /// A menu bar or sidebar is in the same place on most screens. It is kept once.
    private static func withoutFixedParts(_ screens: [[ScreenLine]]) -> [[ScreenLine]] {
        guard screens.count > 1 else { return screens }
        func same(_ a: ScreenLine, _ b: ScreenLine) -> Bool { a.text == b.text && abs(a.x - b.x) < near && abs(a.y - b.y) < near }
        let needed = max(2, Int((Double(screens.count) * 0.6).rounded(.up)))
        var fixed: [ScreenLine] = []
        return screens.map { screen in
            screen.filter { line in
                // The same word down a column is a table, which can line up with itself after a scroll.
                guard screen.filter({ $0.text == line.text && abs($0.x - line.x) < near }).count == 1 else { return true }
                if fixed.contains(where: { same($0, line) }) { return false }
                if screens.filter({ $0.contains { same($0, line) } }).count >= needed { fixed.append(line) }
                return true
            }
        }
    }
}
