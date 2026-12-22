import ApplicationServices
import Foundation
import IOKit.hid

/// Why the hotkeys are off, and what the person can do about it.
///
/// Two permissions can stop the key listener. Accessibility must be on. Input
/// Monitoring only has to not be refused: Accessibility covers it until macOS
/// has an explicit no on record, and then the listener stays off even though
/// Accessibility looks fine.
enum HotkeyBlock: Equatable {
    case accessibility
    case inputMonitoring
    /// Both permissions look right and the listener still did not start.
    case needsRelaunch

    /// The permission in the way, or nil when neither is.
    static func missingPermission(accessibilityGranted: Bool, inputMonitoringDenied: Bool) -> HotkeyBlock? {
        if !accessibilityGranted { return .accessibility }
        if inputMonitoringDenied { return .inputMonitoring }
        return nil
    }

    /// The same question, asked of macOS now. Neither check shows a prompt.
    static func missingPermission() -> HotkeyBlock? {
        missingPermission(
            accessibilityGranted: AXIsProcessTrusted(),
            inputMonitoringDenied: IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeDenied)
    }

    /// The sentence on the pill. The Accessibility switch can look on while it
    /// does not apply (an older build with the same app id), so that one also
    /// says what to do then. Pinned by a pill-fit test.
    var notice: String {
        switch self {
        case .accessibility:
            return "Hotkeys are off. If QuickScribe already looks on in Settings, remove it and add it again."
        case .inputMonitoring:
            return "Hotkeys are off. Turn on QuickScribe under Input Monitoring in Settings."
        case .needsRelaunch:
            return "Hotkeys are off. Quit and reopen QuickScribe to turn them on."
        }
    }

    var menuTitle: String {
        switch self {
        case .accessibility: return "⚠ Hotkeys off: grant Accessibility"
        case .inputMonitoring: return "⚠ Hotkeys off: allow Input Monitoring"
        case .needsRelaunch: return "⚠ Hotkeys off: quit and reopen QuickScribe"
        }
    }

    /// The System Settings page to open, or nil when there is nothing to change there.
    var settingsURL: URL? {
        let page: String
        switch self {
        case .accessibility: page = "Privacy_Accessibility"
        case .inputMonitoring: page = "Privacy_ListenEvent"
        case .needsRelaunch: return nil
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)")
    }
}
