import CoreGraphics
import XCTest
@testable import QuickScribe
@testable import QuickScribeCore

final class AskHotkeyTests: XCTestCase {
    func testDisabledAskNeverMatchesAskChords() {
        let ctrlOpt: CGEventFlags = [.maskControl, .maskAlternate]
        XCTAssertNil(HotkeyManager.matchAskChord(flags: ctrlOpt, config: .disabled))
    }

    func testQuickAndReviewChordsMatchWithSupersetPriority() {
        let cfg = HotkeyManager.AskHotkeyConfig(enabled: true, quick: .ctrlOption, review: .ctrlOptionShift)
        let quickFlags: CGEventFlags = [.maskControl, .maskAlternate]
        let reviewFlags: CGEventFlags = [.maskControl, .maskAlternate, .maskShift]
        let dictateFlags: CGEventFlags = [.maskControl, .maskCommand]

        XCTAssertEqual(HotkeyManager.matchAskChord(flags: quickFlags, config: cfg), false)
        XCTAssertEqual(HotkeyManager.matchAskChord(flags: reviewFlags, config: cfg), true)
        XCTAssertNil(HotkeyManager.matchAskChord(flags: dictateFlags, config: cfg), "Dictation always owns ⌃⌘")
    }

    func testStillHoldingAskChordTracksRelease() {
        let cfg = HotkeyManager.AskHotkeyConfig(enabled: true, quick: .ctrlOption, review: .ctrlOptionShift)
        XCTAssertTrue(HotkeyManager.stillHoldingAskChord(flags: [.maskControl, .maskAlternate], review: false, config: cfg))
        XCTAssertFalse(HotkeyManager.stillHoldingAskChord(flags: [.maskControl], review: false, config: cfg))
        XCTAssertTrue(HotkeyManager.stillHoldingAskChord(flags: [.maskControl, .maskAlternate, .maskShift], review: true, config: cfg))
        XCTAssertFalse(HotkeyManager.stillHoldingAskChord(flags: [.maskControl, .maskAlternate], review: true, config: cfg))
    }
}
