import AppKit
import QuickScribeCore
import ScreenCaptureKit

enum ScreenChoice: Sendable { case entireScreen, window, wholeWindow }

struct ScreenShot: @unchecked Sendable {
    let image: CGImage
    let name: String
    /// The rest of a window that was scrolled, after `image`.
    var more: [Data] = []
    /// What the person should know about how much was captured.
    var note: String?

    static func scrolled(_ pictures: ScrolledPictures, name: String) -> ScreenShot {
        let count = pictures.more.count + 1
        let note: String?
        switch pictures.ending {
        case .bottom: note = nil
        case .limit: note = "Stopped after \(count) screens. There may be more below."
        case .stopped: note = count == 1 ? "Stopped after the first screen." : "Stopped after \(count) screens."
        case .didNotScroll: note = "That window didn't scroll, so this is only the part you can see."
        }
        return ScreenShot(image: pictures.first, name: count > 1 ? "\(name) · \(count) screens" : name, more: pictures.more, note: note)
    }
}

enum ScreenPickError: Error, Equatable {
    case notAllowed, failed
    var message: String {
        switch self {
        case .notAllowed: return "macOS didn't allow the picture. Check Screen & System Audio Recording in System Settings."
        case .failed: return "The picture couldn't be taken. Try again."
        }
    }
}

@MainActor
protocol ScreenPicking: AnyObject {
    /// One picture of what the person picks, or nil if they pick nothing.
    /// `aroundPicture` is called with true just before the picture and false just after.
    func pick(_ choice: ScreenChoice, aroundPicture: @escaping (Bool) -> Void) async throws -> ScreenShot?
}

/// macOS shows its own picker, so QuickScribe only ever gets what was picked, once.
@MainActor
final class SystemScreenPicker: NSObject, ScreenPicking, SCContentSharingPickerObserver {
    private struct Picked: @unchecked Sendable { let filter: SCContentFilter }
    private var waiting: CheckedContinuation<Picked?, Error>?
    private var latest = 0

    func pick(_ choice: ScreenChoice, aroundPicture: @escaping (Bool) -> Void) async throws -> ScreenShot? {
        guard Self.readyForScreen() else { return nil }
        finish(.success(nil))   // a picker left open from before
        latest += 1
        let number = latest
        let picker = SCContentSharingPicker.shared
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = choice == .entireScreen ? .singleDisplay : .singleWindow
        configuration.excludedBundleIDs = [Bundle.main.bundleIdentifier].compactMap { $0 }
        configuration.allowsChangingSelectedContent = false
        picker.defaultConfiguration = configuration
        picker.add(self)
        picker.isActive = true
        // Only after the picture: what was picked is ours to see while the picker is active.
        defer {
            if number == latest {
                picker.remove(self)
                picker.isActive = false
            }
        }

        let picked = try await withCheckedThrowingContinuation { continuation in
            waiting = continuation
            picker.present(using: choice == .entireScreen ? .display : .window)
        }
        guard let filter = picked?.filter else { return nil }

        aroundPicture(true)
        defer { aroundPicture(false) }
        // Lets the picker, and our own window, leave the screen first.
        try await Task.sleep(for: .milliseconds(300))
        do {
            if choice == .wholeWindow { return try await Self.wholeWindow(filter) }
            let image = try await Self.picture(filter, scale: CGFloat(filter.pointPixelScale))
            return ScreenShot(image: image, name: choice == .window ? Self.name(filter) : "Entire screen")
        } catch {
            throw (error as? SCStreamError)?.code == .userDeclined ? ScreenPickError.notAllowed : .failed
        }
    }

    private static let explainedKey = "screen.permissionExplained"

    /// macOS asks for Screen Recording the first time. Says so before it does, once, and
    /// again if the permission is lost later. False when the person would rather not.
    private static func readyForScreen() -> Bool {
        let defaults = UserDefaults.standard
        if CGPreflightScreenCaptureAccess() {
            defaults.removeObject(forKey: explainedKey)
            return true
        }
        guard !defaults.bool(forKey: explainedKey) else { return true }
        NSApp.activate()
        guard explanation().runModal() == .alertFirstButtonReturn else { return false }
        defaults.set(true, forKey: explainedKey)
        return true
    }

    static func explanation() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "macOS will ask about your screen"
        alert.informativeText = "To take the picture, \(AppInfo.displayName) needs Screen & System Audio Recording. Turn it on when macOS asks, then let macOS reopen \(AppInfo.displayName) and pick again. You do this once. It only takes a picture of what you pick."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Not Now")
        return alert
    }

    static func picture(_ filter: SCContentFilter, scale: CGFloat) async throws -> CGImage {
        let size = SCStreamConfiguration()
        size.width = max(1, Int(filter.contentRect.width * scale))
        size.height = max(1, Int(filter.contentRect.height * scale))
        size.showsCursor = false
        size.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: size)
    }

    private static func wholeWindow(_ filter: SCContentFilter) async throws -> ScreenShot {
        guard let window = await WindowScroller(filter: filter) else {
            let image = try await picture(filter, scale: CGFloat(filter.pointPixelScale))
            let why = AXIsProcessTrusted() ? "QuickScribe couldn't scroll that window" : "To scroll windows, allow \(HotkeyBlock.accessibilityName)"
            return ScreenShot(image: image, name: name(filter), note: "\(why). This is only the part you can see.")
        }
        let notice = ScrollingNotice()
        defer {
            notice.close()
            window.finish()
        }
        var pictures = try await ScrollCapture.run(window)
        if pictures.ending == .didNotScroll, !window.stopRequested, window.switchToScrollBar() {
            pictures = try await ScrollCapture.run(window)
        }
        return .scrolled(pictures, name: name(filter))
    }

    private static func name(_ filter: SCContentFilter) -> String {
        let window = filter.includedWindows.first
        return name(app: window?.owningApplication?.applicationName, title: window?.title)
    }

    nonisolated static func name(app: String?, title: String?) -> String {
        let parts = [app, title].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard let first = parts.first else { return "Window" }
        guard parts.count == 2, parts[1] != first else { return first }
        let title = parts[1].count > 60 ? String(parts[1].prefix(59)) + "…" : parts[1]
        return "\(first): \(title)"
    }

    private func finish(_ result: Result<Picked?, Error>) {
        guard let waiting else { return }
        self.waiting = nil
        waiting.resume(with: result)
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        let picked = Picked(filter: filter)
        Task { @MainActor in self.finish(.success(picked)) }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in self.finish(.success(nil)) }
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        let denied = (error as? SCStreamError)?.code == .userDeclined
        Task { @MainActor in self.finish(.failure(denied ? ScreenPickError.notAllowed : .failed)) }
    }
}
