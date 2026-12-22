import XCTest
@testable import QuickScribe

final class HotkeyBlockTests: XCTestCase {
    func testNamesThePermissionInTheWay() {
        XCTAssertNil(HotkeyBlock.missingPermission(accessibilityGranted: true, inputMonitoringDenied: false))
        // The case that used to be reported as Accessibility.
        XCTAssertEqual(HotkeyBlock.missingPermission(accessibilityGranted: true, inputMonitoringDenied: true),
                       .inputMonitoring)
        XCTAssertEqual(HotkeyBlock.missingPermission(accessibilityGranted: false, inputMonitoringDenied: false),
                       .accessibility)
        // Both missing: one at a time, Accessibility first.
        XCTAssertEqual(HotkeyBlock.missingPermission(accessibilityGranted: false, inputMonitoringDenied: true),
                       .accessibility)
    }

    func testAFailedStartAsksForInputMonitoringBeforeARelaunch() {
        XCTAssertEqual(HotkeyBlock.afterFailedStart(accessibilityGranted: false, inputMonitoringGranted: false), .accessibility)
        XCTAssertEqual(HotkeyBlock.afterFailedStart(accessibilityGranted: true, inputMonitoringGranted: false), .inputMonitoring)
        XCTAssertEqual(HotkeyBlock.afterFailedStart(accessibilityGranted: true, inputMonitoringGranted: true), .needsRelaunch)
    }

    func testUsesTheNameThisMacOSShows() {
        func name(_ major: Int, _ minor: Int) -> String {
            HotkeyBlock.accessibilityName(on: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0))
        }
        XCTAssertEqual(name(27, 0), "Device Control and Data Access")
        XCTAssertEqual(name(27, 2), "Device Control and Data Access")
        XCTAssertEqual(name(27, 3), "System & App Protection Override")
        XCTAssertEqual(name(28, 0), "System & App Protection Override")
        XCTAssertFalse(HotkeyBlock.offersChosenApps(on: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)))
        XCTAssertTrue(HotkeyBlock.offersChosenApps(on: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)))
    }

    func testEachPermissionOpensItsOwnPage() {
        XCTAssertEqual(HotkeyBlock.accessibility.settingsURL?.query, "Privacy_Accessibility")
        XCTAssertEqual(HotkeyBlock.inputMonitoring.settingsURL?.query, "Privacy_ListenEvent")
        XCTAssertNil(HotkeyBlock.needsRelaunch.settingsURL)
    }
}
