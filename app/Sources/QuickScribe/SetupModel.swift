import AVFoundation
import Foundation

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
    case welcome, microphone, hotkeys, tryIt

    func isDone(_ status: SetupStatus) -> Bool {
        switch self {
        case .welcome: return true
        case .microphone: return status.microphone == .allowed
        case .hotkeys: return status.hotkeys == .ready
        case .tryIt: return false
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

/// Remembers whether setup opens by itself.
struct SetupMemory {
    enum Progress: String { case open, finished }

    private static let key = "setup.progress.v1"
    let defaults: UserDefaults

    var progress: Progress? {
        get { defaults.string(forKey: Self.key).flatMap(Progress.init) }
        nonmutating set { defaults.set(newValue?.rawValue, forKey: Self.key) }
    }

    /// A Mac where everything works never sees setup. One quit halfway, which macOS
    /// itself may ask for, comes back to it. A window the person closed stays closed.
    func opensAtLaunch(_ status: SetupStatus) -> Bool {
        switch progress {
        case .open: return true
        case .finished: return false
        case nil: return status.needsPerson
        }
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
        var finish: () -> Void
    }

    @Published private(set) var status: SetupStatus
    @Published private(set) var step: SetupStep
    /// The practice dictation, once there is one.
    @Published private(set) var heard = ""
    /// Settings pages opened from here, so help for a stuck switch shows only after a try.
    @Published private(set) var visited: Set<HotkeyBlock> = []
    @Published private(set) var askingForMicrophone = false
    /// Why AI cleanup can't run, or nil.
    @Published var cleanupProblem: String?

    /// Hotkeys just started working. The person is probably in System Settings.
    var onHotkeysReady: (() -> Void)?
    private let actions: Actions

    init(actions: Actions) {
        self.actions = actions
        let now = actions.status()
        status = now
        step = .first(for: now)
    }

    func restart() {
        status = actions.status()
        step = .first(for: status)
        heard = ""
        visited = []
    }

    func refresh() {
        let now = actions.status()
        guard now != status else { return }
        let justReady = now.hotkeys == .ready && status.hotkeys != .ready
        status = now
        if justReady { onHotkeysReady?() }
    }

    var canContinue: Bool { step != .tryIt && step.isDone(status) }

    func goOn() {
        guard canContinue else { return }
        step = step.next(for: status)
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
    func finish() { actions.finish() }

    func received(_ text: String) { heard = text }
}
