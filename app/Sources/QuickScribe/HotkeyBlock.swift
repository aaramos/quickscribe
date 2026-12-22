import ApplicationServices
import Foundation
import IOKit.hid

/// Why the hotkeys are off, and what the person can do about it.
///
/// Two permissions can stop the key listener. The one macOS calls Accessibility in
/// code must be on; its name in System Settings depends on the version, see
/// `accessibilityName`. Input Monitoring must not be refused, and some Macs keep the
/// listener off until it has been granted too.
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
            inputMonitoringDenied: inputMonitoringAccess == kIOHIDAccessTypeDenied)
    }

    /// What to say once the listener has been tried and did not start. Input Monitoring
    /// that was never asked for counts as missing here, not as a reason to relaunch.
    static func afterFailedStart(accessibilityGranted: Bool, inputMonitoringGranted: Bool) -> HotkeyBlock {
        if !accessibilityGranted { return .accessibility }
        return inputMonitoringGranted ? .needsRelaunch : .inputMonitoring
    }

    static func afterFailedStart() -> HotkeyBlock {
        afterFailedStart(accessibilityGranted: AXIsProcessTrusted(),
                         inputMonitoringGranted: inputMonitoringAccess == kIOHIDAccessTypeGranted)
    }

    /// Granted, denied, or unknown when macOS has never been asked.
    static var inputMonitoringAccess: IOHIDAccessType { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) }

    /// Asks macOS for Input Monitoring, which also puts the app in that list. Off the
    /// main thread, because macOS may show a prompt.
    static func requestInputMonitoring() {
        DispatchQueue.global(qos: .userInitiated).async { _ = CGRequestListenEventAccess() }
    }

    /// The name in System Settings of what the code calls Accessibility. macOS 27.0
    /// renamed it, and 27.3 renamed it again; 27.3 also has a separate page called
    /// Accessibility, which is only for assistive apps.
    static func accessibilityName(on version: OperatingSystemVersion) -> String {
        offersChosenApps(on: version) ? "System & App Protection Override" : "Device Control and Data Access"
    }

    /// From 27.3 that page can allow an app everywhere or only in chosen apps, so it
    /// takes more than one switch. QuickScribe types in any app, so it needs everywhere.
    static func offersChosenApps(on version: OperatingSystemVersion) -> Bool {
        (version.majorVersion, version.minorVersion) >= (27, 3)
    }

    static let accessibilityName = accessibilityName(on: ProcessInfo.processInfo.operatingSystemVersion)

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

    /// Pasting needs the same permission, so a failed insert names it the same way.
    static let insertFailedNotice = "Insert failed. Check \(accessibilityName) in Settings."

    var menuTitle: String {
        switch self {
        case .accessibility: return "⚠ Hotkeys off: allow \(Self.accessibilityName)"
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
