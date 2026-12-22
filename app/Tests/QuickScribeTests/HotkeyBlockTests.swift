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

    func testEachPermissionOpensItsOwnPage() {
        XCTAssertEqual(HotkeyBlock.accessibility.settingsURL?.query, "Privacy_Accessibility")
        XCTAssertEqual(HotkeyBlock.inputMonitoring.settingsURL?.query, "Privacy_ListenEvent")
        XCTAssertNil(HotkeyBlock.needsRelaunch.settingsURL)
    }
}
