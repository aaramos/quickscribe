import AppKit
import SwiftUI
import XCTest
import QuickScribeCore
@testable import QuickScribe

@MainActor
final class SetupTests: XCTestCase {
    /// Stands in for the app: facts a test can change, and a record of what was asked for.
    private final class FakeApp {
        var status: SetupStatus
        var micAsks = 0, micPages = 0, reopens = 0, finishes = 0
        var pages: [HotkeyBlock] = []
        var micReply: (@MainActor () -> Void)?
        var ask = AskSettings()
        var appleProblem: String?
        init(_ mic: SetupStatus.Microphone, _ hotkeys: SetupStatus.Hotkeys) {
            status = SetupStatus(microphone: mic, hotkeys: hotkeys)
        }
        @MainActor var actions: SetupModel.Actions {
            SetupModel.Actions(
                status: { self.status },
                askForMicrophone: { self.micAsks += 1; self.micReply = $0 },
                openMicrophoneSettings: { self.micPages += 1 },
                openPermissionSettings: { self.pages.append($0) },
                reopenApp: { self.reopens += 1 },
                askOffer: { AskOffer(settings: self.ask, appleProblem: self.appleProblem) },
                turnOnAsk: { self.ask.enabled = true },
                finish: { self.finishes += 1 })
        }
    }

    // MARK: When it opens

    func testItOpensOnlyWhenSomethingIsMissingAndStaysClosedOnceClosed() throws {
        let suite = "qs-setup-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = SetupMemory(defaults: defaults)
        let new = SetupStatus(microphone: .notAsked, hotkeys: .blocked(.accessibility))
        let working = SetupStatus(microphone: .allowed, hotkeys: .starting)

        XCTAssertTrue(memory.opensAtLaunch(new))
        XCTAssertFalse(memory.opensAtLaunch(working), "an update must not show setup to someone already set up")

        memory.progress = .open
        XCTAssertTrue(memory.opensAtLaunch(working), "quit halfway, it carries on")
    }

    func testALostPermissionBringsSetupBackButADeclinedOneDoesNot() throws {
        let suite = "qs-setup-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = SetupMemory(defaults: defaults)
        let missing = SetupStatus(microphone: .allowed, hotkeys: .blocked(.accessibility))
        let working = SetupStatus(microphone: .allowed, hotkeys: .ready)

        memory.closed(working)
        XCTAssertFalse(memory.opensAtLaunch(working))
        XCTAssertTrue(memory.isReturning)
        XCTAssertTrue(memory.opensAtLaunch(missing), "it worked before, so this was lost")

        memory.closed(missing)
        XCTAssertFalse(memory.opensAtLaunch(missing), "closed with it missing: not asked at every launch")
        memory.noteWorking(missing)
        XCTAssertFalse(memory.opensAtLaunch(missing))
        memory.noteWorking(working)
        XCTAssertTrue(memory.opensAtLaunch(missing), "it worked again after that, so losing it is news")
    }

    func testComingBackShowsOnlyWhatIsMissing() {
        let app = FakeApp(.notAsked, .blocked(.accessibility))
        let model = SetupModel(actions: app.actions)
        XCTAssertEqual(model.step, .welcome)
        model.restart(returning: true)
        XCTAssertEqual(model.step, .microphone, "no welcome for someone who has been here")
        app.status = SetupStatus(microphone: .allowed, hotkeys: .blocked(.accessibility))
        model.restart(returning: true)
        XCTAssertEqual(model.step, .hotkeys)
        app.status.hotkeys = .ready
        model.refresh()
        model.goOn()
        XCTAssertTrue(model.isLastStep, "Ask isn't offered again")
    }

    func testHotkeyStatusPutsAMissingPermissionFirst() {
        XCTAssertEqual(SetupStatus.hotkeys(missing: .inputMonitoring, live: true, failedStart: .needsRelaunch),
                       .blocked(.inputMonitoring))
        XCTAssertEqual(SetupStatus.hotkeys(missing: nil, live: true, failedStart: .needsRelaunch), .ready)
        XCTAssertEqual(SetupStatus.hotkeys(missing: nil, live: false, failedStart: .needsRelaunch), .blocked(.needsRelaunch))
        // Never granted, and the listener stayed off without it.
        XCTAssertEqual(SetupStatus.hotkeys(missing: nil, live: false, failedStart: .inputMonitoring), .blocked(.inputMonitoring))
        XCTAssertEqual(SetupStatus.hotkeys(missing: nil, live: false, failedStart: nil), .starting)
    }

    func testItOpensAtTheFirstStepStillToDo() {
        func first(_ m: SetupStatus.Microphone, _ h: SetupStatus.Hotkeys) -> SetupStep {
            .first(for: SetupStatus(microphone: m, hotkeys: h))
        }
        XCTAssertEqual(first(.notAsked, .blocked(.accessibility)), .welcome)
        XCTAssertEqual(first(.denied, .ready), .microphone)
        XCTAssertEqual(first(.allowed, .blocked(.inputMonitoring)), .hotkeys)
        XCTAssertEqual(first(.allowed, .ready), .tryIt)
    }

    // MARK: Going through it

    func testANewPersonGoesThroughEveryStep() {
        let app = FakeApp(.notAsked, .blocked(.accessibility))
        let model = SetupModel(actions: app.actions)
        var cameForward = 0
        model.onHotkeysReady = { cameForward += 1 }

        XCTAssertEqual(app.micAsks, 0, "nothing is asked before the person clicks")
        model.goOn()
        XCTAssertEqual(model.step, .microphone)
        model.goOn()
        XCTAssertEqual(model.step, .microphone, "Continue waits for the permission")

        model.allowMicrophone()
        model.allowMicrophone()
        XCTAssertEqual(app.micAsks, 1, "one question at a time")
        app.status.microphone = .allowed
        app.micReply?()
        model.goOn()
        XCTAssertEqual(model.step, .hotkeys)

        model.open(.accessibility)
        XCTAssertEqual(app.pages, [.accessibility])
        // Turning on Accessibility uncovers a refused Input Monitoring.
        app.status.hotkeys = .blocked(.inputMonitoring)
        model.refresh()
        XCTAssertFalse(model.canContinue)
        model.open(.inputMonitoring)
        app.status.hotkeys = .ready
        model.refresh()
        model.refresh()
        XCTAssertEqual(cameForward, 1)
        model.goOn()
        XCTAssertEqual(model.step, .tryIt)

        model.received("Hello there.")
        XCTAssertEqual(model.heard, "Hello there.")
        model.finish()
        XCTAssertEqual(app.finishes, 1)
    }

    func testStepsAlreadyDoneAreSkipped() {
        let app = FakeApp(.notAsked, .ready)
        let model = SetupModel(actions: app.actions)
        XCTAssertEqual(model.step, .microphone)
        app.status.microphone = .allowed
        model.refresh()
        model.goOn()
        XCTAssertEqual(model.step, .tryIt)
    }

    // MARK: Ask

    func testAskIsOfferedLastAndOnlyTurnedOnByAClick() {
        let app = FakeApp(.allowed, .ready)
        let model = SetupModel(actions: app.actions)
        XCTAssertEqual(model.step, .tryIt)
        XCTAssertEqual(model.stepCount, 5)
        XCTAssertFalse(model.isLastStep)
        model.goOn()
        XCTAssertEqual(model.step, .ask)
        XCTAssertFalse(app.ask.enabled)
        XCTAssertEqual(model.askOffer?.answers, "Apple's model answers on this Mac.")
        model.turnOnAsk()
        XCTAssertTrue(app.ask.enabled)
        XCTAssertTrue(model.askIsOn)
        XCTAssertNotNil(model.askOffer, "its page stays until the person is done")
    }

    func testAskIsNotOfferedWhenItIsOnOrNothingCouldAnswer() {
        XCTAssertNil(AskOffer(settings: AskSettings(enabled: true), appleProblem: nil))
        XCTAssertNil(AskOffer(settings: AskSettings(), appleProblem: "Turn on Apple Intelligence"))
        let studio = AskServerProfile(name: "Studio", address: "http://127.0.0.1:1234/v1")
        XCTAssertEqual(AskOffer(settings: AskSettings(servers: [studio]), appleProblem: "off")?.answers, "Questions go to Studio.")

        let app = FakeApp(.allowed, .ready)
        app.ask.enabled = true
        let model = SetupModel(actions: app.actions)
        XCTAssertTrue(model.isLastStep, "setup ends with the practice")
        XCTAssertEqual(model.stepCount, 4)
    }

    // MARK: How it looks

    /// Every state fits the window. Set QS_SETUP_SHOTS to a folder to look at them.
    func testEveryPageFitsTheWindow() throws {
        let pages: [(String, SetupStatus.Microphone, SetupStatus.Hotkeys, (SetupModel) -> Void)] = [
            ("1-welcome", .notAsked, .blocked(.accessibility), { _ in }),
            ("2-mic", .notAsked, .blocked(.accessibility), { $0.goOn() }),
            ("2-mic-denied", .denied, .ready, { _ in }),
            ("3-accessibility", .allowed, .blocked(.accessibility), { _ in }),
            ("3-accessibility-stuck", .allowed, .blocked(.accessibility), { $0.open(.accessibility) }),
            ("3-accessibility-lost", .allowed, .blocked(.accessibility), { $0.restart(returning: true) }),
            ("3-input-stuck", .allowed, .blocked(.inputMonitoring), { $0.open(.inputMonitoring) }),
            ("3-reopen", .allowed, .blocked(.needsRelaunch), { _ in }),
            ("4-try", .allowed, .ready, { $0.cleanupProblem = "Turn on Apple Intelligence in System Settings to use cleanup." }),
            ("4-done", .allowed, .ready, { $0.received("Hello, this is my first dictation.") }),
            ("5-ask", .allowed, .ready, { $0.goOn() }),
            ("5-ask-on", .allowed, .ready, { $0.goOn(); $0.turnOnAsk() }),
        ]
        let systems = [OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0),
                       OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)]
        for system in systems { for (page, mic, hotkeys, prepare) in pages {
            let name = "\(page)-27.\(system.minorVersion)"
            let app = FakeApp(mic, hotkeys)
            let model = SetupModel(actions: app.actions)
            prepare(model)
            let host = NSHostingView(rootView: SetupView(model: model, system: system).background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: SetupView.size), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let natural = NSHostingView(rootView: SetupView(model: model, system: system).currentPage.frame(width: SetupView.size.width))
            XCTAssertLessThanOrEqual(natural.fittingSize.height, SetupView.size.height - SetupView.footerHeight - 1, name)
            XCTAssertGreaterThan(natural.fittingSize.height, 150, name)
            guard let folder = ProcessInfo.processInfo.environment["QS_SETUP_SHOTS"],
                  let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        } }
    }
}
