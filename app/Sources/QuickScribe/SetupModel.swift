import AVFoundation
import Foundation
import QuickScribeCore

/// What setup knows about this Mac right now.
struct SetupStatus: Equatable {
    enum Microphone: Equatable { case notAsked, allowed, denied }
    enum Hotkeys: Equatable {
        case ready
        case blocked(HotkeyBlock)
        /// Nothing is missing and the listener has not reported yet.
        case starting
    }

    var microphone: Microphone
    var hotkeys: Hotkeys

    /// Something only the person can fix.
    var needsPerson: Bool {
        if case .blocked = hotkeys { return true }
        return microphone != .allowed
    }

    static func currentMicrophone() -> Microphone {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .allowed
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    /// `failedStart` is what the listener still needs after it was tried and stayed off.
    static func hotkeys(missing: HotkeyBlock?, live: Bool, failedStart: HotkeyBlock?) -> Hotkeys {
        if let missing { return .blocked(missing) }
        if live { return .ready }
        return failedStart.map { .blocked($0) } ?? .starting
    }
}

enum SetupStep: Int, CaseIterable {
    case welcome, microphone, hotkeys, tryIt, ask

    func isDone(_ status: SetupStatus) -> Bool {
        switch self {
        case .welcome: return true
        case .microphone: return status.microphone == .allowed
        case .hotkeys: return status.hotkeys == .ready
        case .tryIt, .ask: return false
        }
    }

    /// Where the window opens: the welcome for someone new, otherwise the first
    /// step still to do, so a reopened app carries on where it was.
    static func first(for status: SetupStatus) -> SetupStep {
        if status.microphone == .notAsked, status.hotkeys != .ready { return .welcome }
        return [.microphone, .hotkeys].first { !$0.isDone(status) } ?? .tryIt
    }

    /// The next step that still needs doing.
    func next(for status: SetupStatus) -> SetupStep {
        SetupStep.allCases.first { $0.rawValue > rawValue && !$0.isDone(status) } ?? .tryIt
    }
}

/// Ask Mode, offered at the end to someone who has it off and could use it right away.
struct AskOffer: Equatable {
    var keys: String
    /// Where the questions go.
    var answers: String

    init?(settings: AskSettings, appleProblem: String?) {
        guard !settings.enabled, let server = settings.activeServer else { return nil }
        if server.isApple, appleProblem != nil { return nil }
        keys = settings.quickChord.plainLabel
        answers = server.isApple ? "Apple's model answers on this Mac." : "Questions go to \(server.name)."
    }
}

/// Remembers whether setup opens by itself.
struct SetupMemory {
    enum Progress: String {
        case open, finished
        /// Closed with something still missing: the person's choice, so it isn't asked again.
        case declined
    }

    private static let key = "setup.progress.v1"
    let defaults: UserDefaults

    var progress: Progress? {
        get { defaults.string(forKey: Self.key).flatMap(Progress.init) }
        nonmutating set { defaults.set(newValue?.rawValue, forKey: Self.key) }
    }

    /// The person was asked to reopen because the hotkeys would not start. If they still
    /// don't after that, it is something else.
    var reopenedForHotkeys: Bool {
        get { defaults.bool(forKey: "setup.reopenedForHotkeys") }
        nonmutating set { defaults.set(newValue, forKey: "setup.reopenedForHotkeys") }
    }

    /// A Mac where everything works never sees setup. One quit halfway, which macOS
    /// itself may ask for, comes back to it, and so does one that lost a permission it
    /// had. Setup closed with something missing stays closed.
    func opensAtLaunch(_ status: SetupStatus) -> Bool {
        switch progress {
        case .open: return true
        case .declined: return false
        case .finished, nil: return status.needsPerson
        }
    }

    /// Setup worked before, so what is missing now was lost.
    var isReturning: Bool { progress == .finished }

    func closed(_ status: SetupStatus) { progress = status.needsPerson ? .declined : .finished }

    /// Everything works again, so losing it later is news.
    func noteWorking(_ status: SetupStatus) {
        if progress == .declined, !status.needsPerson { progress = .finished }
    }
}

/// The setup window's state. It asks the app for the facts and never changes a
/// permission itself: every one of them is the person's click.
@MainActor
final class SetupModel: ObservableObject {
    struct Actions {
        var status: () -> SetupStatus
        /// Shows macOS's microphone question; the reply arrives on the main actor.
        var askForMicrophone: (@escaping @MainActor () -> Void) -> Void
        var openMicrophoneSettings: () -> Void
        var openPermissionSettings: (HotkeyBlock) -> Void
        var reopenApp: () -> Void
        var askOffer: () -> AskOffer? = { nil }
        var turnOnAsk: () -> Void = {}
        var finish: () -> Void
    }

    @Published private(set) var status: SetupStatus
    @Published private(set) var step: SetupStep
    /// The practice dictation, once there is one.
    @Published private(set) var heard = ""
    /// Settings pages opened from here, so help for a stuck switch shows only after a try.
    @Published private(set) var visited: Set<HotkeyBlock> = []
    @Published private(set) var askingForMicrophone = false
    /// Read once, so turning Ask on does not take its own page away.
    @Published private(set) var askOffer: AskOffer?
    @Published private(set) var askIsOn = false
    /// Why AI cleanup can't run, or nil.
    @Published var cleanupProblem: String?

    /// Hotkeys just started working. The person is probably in System Settings.
    var onHotkeysReady: (() -> Void)?
    private let actions: Actions

    /// Setup was done before and a permission went missing. Only that is shown.
    @Published private(set) var isReturning = false

    init(actions: Actions) {
        self.actions = actions
        let now = actions.status()
        status = now
        step = .first(for: now)
        askOffer = actions.askOffer()
    }

    func restart(returning: Bool = false) {
        status = actions.status()
        isReturning = returning
        step = .first(for: status)
        if returning, step == .welcome { step = .microphone }
        heard = ""
        visited = []
        askOffer = returning ? nil : actions.askOffer()
        askIsOn = false
    }

    func refresh() {
        let now = actions.status()
        guard now != status else { return }
        let justReady = now.hotkeys == .ready && status.hotkeys != .ready
        status = now
        if justReady { onHotkeysReady?() }
    }

    /// The practice can be skipped; the permissions can't.
    var canContinue: Bool { step == .tryIt ? askOffer != nil : step.isDone(status) }
    var isLastStep: Bool { step == .ask || (step == .tryIt && askOffer == nil) }
    var stepCount: Int { SetupStep.allCases.count - (askOffer == nil ? 1 : 0) }

    func goOn() {
        guard canContinue else { return }
        step = step == .tryIt ? .ask : step.next(for: status)
    }

    func allowMicrophone() {
        guard !askingForMicrophone else { return }
        askingForMicrophone = true
        actions.askForMicrophone { [weak self] in
            self?.askingForMicrophone = false
            self?.refresh()
        }
    }

    func openMicrophoneSettings() { actions.openMicrophoneSettings() }

    func open(_ block: HotkeyBlock) {
        visited.insert(block)
        actions.openPermissionSettings(block)
    }

    func reopenApp() { actions.reopenApp() }

    func turnOnAsk() {
        actions.turnOnAsk()
        askIsOn = true
    }

    func finish() { actions.finish() }

    func received(_ text: String) { heard = text }
}
