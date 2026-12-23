import ApplicationServices
import Foundation
import IOKit.hid

/// Why the hotkeys are off, and what the person can do about it.
///
/// The one permission the key listener needs is what macOS calls Accessibility in code;
/// its name in System Settings depends on the version, see `accessibilityName`. Input
/// Monitoring is asked for only if the listener was tried with that on and stayed off.
enum HotkeyBlock: Equatable {
    case accessibility
    case inputMonitoring
    /// Both permissions look right and the listener still did not start.
    case needsRelaunch

    /// The permission in the way, or nil. Never shows a prompt.
    static func missingPermission() -> HotkeyBlock? { AXIsProcessTrusted() ? nil : .accessibility }

    /// A new permission can take macOS a moment to apply, so the listener gets this many
    /// tries, 2 seconds apart, before anything more is asked of the person.
    static let startTries = 5

    /// What to say once the listener was tried and did not start, or nil to try again.
    /// Reopening costs a click, Input Monitoring a trip to Settings, so that comes last.
    /// Reopening can't undo a refusal that was already there when the app opened.
    static func afterFailedStart(accessibilityGranted: Bool, inputMonitoringGranted: Bool,
                                 refusedAtLaunch: Bool = false, tries: Int, reopened: Bool) -> HotkeyBlock? {
        if !accessibilityGranted { return .accessibility }
        if tries < startTries { return nil }
        return inputMonitoringGranted || !(reopened || refusedAtLaunch) ? .needsRelaunch : .inputMonitoring
    }

    static func afterFailedStart(refusedAtLaunch: Bool, tries: Int, reopened: Bool) -> HotkeyBlock? {
        afterFailedStart(accessibilityGranted: AXIsProcessTrusted(),
                         inputMonitoringGranted: inputMonitoringAccess == kIOHIDAccessTypeGranted,
                         refusedAtLaunch: refusedAtLaunch, tries: tries, reopened: reopened)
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
            return "Hotkeys are off. If \(AppInfo.displayName) already looks on in Settings, remove it and add it again."
        case .inputMonitoring:
            return "Some hotkeys are off. Allow \(AppInfo.displayName) under Input Monitoring in Settings."
        case .needsRelaunch:
            return "Hotkeys are off. Quit and reopen \(AppInfo.displayName) to turn them on."
        }
    }

    /// Pasting needs the same permission, so a failed insert names it the same way.
    static let insertFailedNotice = "Insert failed. Check \(accessibilityName) in Settings."

    var menuTitle: String {
        switch self {
        case .accessibility: return "⚠ Hotkeys off: allow \(Self.accessibilityName)"
        case .inputMonitoring: return "⚠ Some hotkeys off: allow Input Monitoring"
        case .needsRelaunch: return "⚠ Hotkeys off: quit and reopen \(AppInfo.displayName)"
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
