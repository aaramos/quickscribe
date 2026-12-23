import XCTest
@testable import QuickScribe

final class HotkeyBlockTests: XCTestCase {
    func testTheListenerNeedsInputMonitoringOnlyWhereItAlreadyHasIt() {
        XCTAssertEqual(HotkeyManager.tapOptions(inputMonitoringGranted: false), .defaultTap)
        XCTAssertEqual(HotkeyManager.tapOptions(inputMonitoringGranted: true), .listenOnly, "a Mac that works stays as it is")
    }

    /// Seen on 27.3 with Input Monitoring refused: the tap was on, but only for ⌃ and ⌘.
    func testAListenerThatMissesOrdinaryKeysIsNotReady() {
        XCTAssertFalse(HotkeyManager.hearsEveryKey([4096]))
        XCTAssertTrue(HotkeyManager.hearsEveryKey([5120]))
        XCTAssertTrue(HotkeyManager.hearsEveryKey([4096, 5120]))
        XCTAssertTrue(HotkeyManager.hearsEveryKey([]), "macOS didn't say, so don't raise an alarm")
    }

    func testARefusalFromBeforeSkipsThePointlessReopen() {
        func next(_ tries: Int, granted: Bool = false) -> HotkeyBlock? {
            HotkeyBlock.afterFailedStart(accessibilityGranted: true, inputMonitoringGranted: granted,
                                         refusedAtLaunch: true, tries: tries, reopened: false)
        }
        XCTAssertNil(next(1))
        XCTAssertEqual(next(HotkeyBlock.startTries), .inputMonitoring)
        XCTAssertEqual(next(HotkeyBlock.startTries, granted: true), .needsRelaunch)
    }

    func testAFailedStartRetriesThenReopensAndAsksForInputMonitoringLast() {
        func next(_ accessibility: Bool = true, monitoring: Bool = false, tries: Int, reopened: Bool = false) -> HotkeyBlock? {
            HotkeyBlock.afterFailedStart(accessibilityGranted: accessibility, inputMonitoringGranted: monitoring,
                                         tries: tries, reopened: reopened)
        }
        XCTAssertEqual(next(false, tries: 1), .accessibility)
        XCTAssertNil(next(tries: 1), "macOS may still be catching up")
        XCTAssertNil(next(tries: HotkeyBlock.startTries - 1, reopened: true))
        XCTAssertEqual(next(tries: HotkeyBlock.startTries), .needsRelaunch)
        XCTAssertEqual(next(tries: HotkeyBlock.startTries, reopened: true), .inputMonitoring)
        XCTAssertEqual(next(monitoring: true, tries: HotkeyBlock.startTries, reopened: true), .needsRelaunch)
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
