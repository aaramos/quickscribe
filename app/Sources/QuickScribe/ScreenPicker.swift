import AppKit
import ScreenCaptureKit

enum ScreenChoice: Sendable { case entireScreen, window }

struct ScreenShot: @unchecked Sendable {
    let image: CGImage
    let name: String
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
        finish(.success(nil))   // a picker left open from before
        latest += 1
        let number = latest
        let picker = SCContentSharingPicker.shared
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = choice == .window ? .singleWindow : .singleDisplay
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
            picker.present(using: choice == .window ? .window : .display)
        }
        guard let filter = picked?.filter else { return nil }

        aroundPicture(true)
        defer { aroundPicture(false) }
        // Lets the picker, and our own window, leave the screen first.
        try await Task.sleep(for: .milliseconds(300))
        let size = SCStreamConfiguration()
        size.width = max(1, Int(filter.contentRect.width * CGFloat(filter.pointPixelScale)))
        size.height = max(1, Int(filter.contentRect.height * CGFloat(filter.pointPixelScale)))
        size.showsCursor = false
        size.ignoreShadowsSingleWindow = true
        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: size)
            return ScreenShot(image: image, name: choice == .window ? Self.name(filter) : "Entire screen")
        } catch {
            throw (error as? SCStreamError)?.code == .userDeclined ? ScreenPickError.notAllowed : .failed
        }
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
