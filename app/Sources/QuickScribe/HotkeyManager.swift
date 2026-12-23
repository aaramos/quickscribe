import ApplicationServices
import CoreGraphics
import Foundation
import IOKit.hid
import os
import QuickScribeCore

/// Global hotkey listener (CGEvent tap — works while other apps are focused;
/// requires Accessibility permission).
///
/// A modifier-only chord, replacing ⌘⌥Space
/// (which collided with other apps). The tap only listens: QuickScribe
/// never cancels or modifies an event; every key keeps reaching the system
/// untouched.
///   Hold ⌃⌘            after a ~150 ms dwell with NO key press in between,
///                     start capture; release EITHER ⌃ or ⌘ → stop → insert.
///   Hold ⌃⌘⇧          same, forced Rewrite profile (⇧ may arrive before or
///                     during the dwell; only its presence at fire time counts).
///   ⌃⌘ + key < dwell abort the pending start, pass through
///                     (⌃⌘F / ⌃⌘Q / ⌃⌘Space behave exactly as before).
///   key during        cancel capture with nothing inserted, pass through.
///   ⌃⌘1 / 2 / 3      pick the refine mode, before or during capture; never
///                     cancels, and the key still passes through.
///   Esc               cancel (handled by the overlay's own monitor).
final class HotkeyManager {
    /// The single gesture intent the session FSM consumes (main queue).
    enum Intent: Equatable {
        case start(rewrite: Bool)
        case stop(rewrite: Bool)
        case startAsk(review: Bool)
        case stopAsk(review: Bool)
        case cancel
        case selectMode(index: Int)
    }

    struct AskHotkeyConfig: Equatable {
        var enabled: Bool
        var quick: ModifierChord
        var review: ModifierChord

        static let disabled = AskHotkeyConfig(enabled: false, quick: .ctrlOption, review: .ctrlOptionShift)
    }

    var onIntent: ((Intent) -> Void)?
    var askConfig: AskHotkeyConfig = .disabled

    fileprivate enum State: Equatable {
        case idle
        case pending
        case capturing
        case pendingAsk
        case capturingAsk
    }
    func _handleForTesting(type: CGEventType, event: CGEvent) { handle(type: type, event: event) }

    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    /// True once tapCreate succeeded AND the tap was enabled on a runloop.
    private(set) var tapLive: Bool = false
    private var state: State = .idle
    private var pendingRewrite = false
    private var capturedRewrite = false
    private var capturedAskReview = false
    private var dwellTimer: Timer?

    /// Subset of CGEventFlags we reason about (device-independent masks).
    private static let ctrl: CGEventFlags  = .maskControl
    private static let cmd:  CGEventFlags  = .maskCommand
    private static let shift: CGEventFlags = .maskShift

    /// Stable modifier bits only — strips caps-lock/numeric-pad/fn noise.
    private static func mods(_ flags: CGEventFlags) -> CGEventFlags {
        CGEventFlags(rawValue: flags.rawValue &
            (CGEventFlags.maskControl.rawValue | CGEventFlags.maskCommand.rawValue
             | CGEventFlags.maskAlternate.rawValue | CGEventFlags.maskShift.rawValue))
    }
    private static func hasCtrlCmd(_ flags: CGEventFlags) -> Bool {
        let cc = CGEventFlags.maskControl.union(.maskCommand)
        return mods(flags).intersection(cc) == cc
    }
    private static func isRewrite(_ flags: CGEventFlags) -> Bool {
        hasCtrlCmd(flags) && mods(flags).contains(.maskShift)
    }

    static func chordMask(_ chord: ModifierChord) -> CGEventFlags {
        var mask: CGEventFlags = []
        if chord.needsControl { mask.insert(.maskControl) }
        if chord.needsOption { mask.insert(.maskAlternate) }
        if chord.needsCommand { mask.insert(.maskCommand) }
        if chord.needsShift { mask.insert(.maskShift) }
        return mask
    }

    /// Returns `review: Bool` if the current flags match an enabled Ask chord (and NOT Dictate's ⌃⌘).
    /// When one Ask chord is a superset of the other (e.g. ⌃⌥⇧ vs ⌃⌥), the more specific chord wins.
    static func matchAskChord(flags: CGEventFlags, config: AskHotkeyConfig) -> Bool? {
        guard config.enabled else { return nil }
        let m = mods(flags)
        if hasCtrlCmd(m) { return nil } // Dictate always owns ⌃⌘
        let candidates: [(review: Bool, chord: ModifierChord)] = [
            (true, config.review),
            (false, config.quick),
        ].sorted { $0.chord.specificity > $1.chord.specificity }

        for candidate in candidates {
            let need = chordMask(candidate.chord)
            if m.intersection(need) == need && m == need {
                return candidate.review
            }
        }
        return nil
    }

    static func stillHoldingAskChord(flags: CGEventFlags, review: Bool, config: AskHotkeyConfig) -> Bool {
        let chord = review ? config.review : config.quick
        let need = chordMask(chord)
        return mods(flags).intersection(need) == need
    }

    /// ⌃⌘ plus exactly one of the number keys 1, 2, 3, 4 (virtual key codes 18-21),
    /// with no other modifier, picks that mode.
    static func modeIndex(keyCode: Int64, flags: CGEventFlags) -> Int? {
        let exact = CGEventFlags.maskControl.union(.maskCommand)
        guard mods(flags) == exact, (18...21).contains(keyCode) else { return nil }
        return Int(keyCode - 18)
    }

    // MARK: - Pure state machine (unit-testable; the tap below only adapts it)

    /// Reduce one event to zero or one Intent. No side effects here.
    /// `capturedRewrite` is the profile locked in when capture started —
    /// the stop intent must carry it, not whatever ⇧ is doing at release.
    /// `flags` is the TRACKED modifier mask (see handle()), not the raw
    /// event flags — a keyUp event's flags omit the key being released.
    fileprivate static func reduce(
        state: State,
        type: CGEventType,
        flags: CGEventFlags,
        capturedRewrite: Bool = false,
        capturedAskReview: Bool = false,
        askConfig: AskHotkeyConfig = .disabled
    ) -> (Intent?, State) {
        switch type {
        case .flagsChanged:
            switch state {
            case .idle:
                if hasCtrlCmd(flags) {
                    // Both ⌃⌘ down → arm the dwell. ⇧ toggling mid-pending
                    // re-arms (profile snapshot happens at fire time).
                    return (nil, .pending)
                }
                if matchAskChord(flags: flags, config: askConfig) != nil {
                    return (nil, .pendingAsk)
                }
                return (nil, .idle)
            case .pending:
                if !hasCtrlCmd(flags) {
                    // Released a modifier before dwell elapsed → nothing ever
                    // started; a plain modifier release passes through.
                    if matchAskChord(flags: flags, config: askConfig) != nil {
                        return (nil, .pendingAsk)
                    }
                    return (nil, .idle)
                }
                // ⌃⌘ still held (⇧ may have toggled) → re-arm dwell window.
                return (nil, .pending)
            case .pendingAsk:
                if hasCtrlCmd(flags) {
                    return (nil, .pending)
                }
                if matchAskChord(flags: flags, config: askConfig) != nil {
                    return (nil, .pendingAsk)
                }
                return (nil, .idle)
            case .capturing:
                if !hasCtrlCmd(flags) {
                    // Release of EITHER ⌃ or ⌘ = stop → polish → insert.
                    // Profile is whatever was locked in when capture started.
                    return (.stop(rewrite: capturedRewrite), .idle)
                }
                // ⇧ pressed/released while ⌃⌘ still held: profile update, no intent.
                return (nil, .capturing)
            case .capturingAsk:
                if !stillHoldingAskChord(flags: flags, review: capturedAskReview, config: askConfig) {
                    return (.stopAsk(review: capturedAskReview), .idle)
                }
                return (nil, .capturingAsk)
            }
        case .keyDown:
            switch state {
            case .idle:
                return (nil, .idle)
            case .pending, .pendingAsk:
                // A key arrived inside the dwell window (⌃⌘F, ⌃⌘Q, ⌃⌥←…).
                // Abort the pending start; the chord was a system shortcut.
                return (nil, .idle)
            case .capturing, .capturingAsk:
                // Any key during capture cancels with nothing inserted.
                // (Esc arrives here too — the overlay monitor does the
                // clipboard-safe cancel; identical outcome by design.)
                return (.cancel, .idle)
            }
        default:
            return (nil, state)
        }
    }

    // MARK: - Event tap wiring

    /// Returns true only if a live event tap was created AND enabled.
    /// false = hotkeys are DEAD (almost always: a permission is missing, see HotkeyBlock,
    /// e.g. every ad-hoc rebuild resets TCC). Callers MUST surface this —
    /// a silent idle with a normal-looking menu icon is a defect (AC6).
    @discardableResult
    func start() -> Bool {
        // A listener created before Accessibility was granted stays off for good, and
        // re-enabling it does nothing, so it has to be replaced. This is what lets the
        // grant take effect without a relaunch.
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
            if CGEvent.tapIsEnabled(tap: tap), Self.hearsEveryKey() {
                tapLive = HotkeyBlock.missingPermission() == nil
                return tapLive
            }
            discardTap()
        }
        // Trying without the permission can make macOS ask about Input Monitoring by itself.
        guard HotkeyBlock.missingPermission() == nil else {
            tapLive = false
            return false
        }
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            let me = Unmanaged<HotkeyManager>.fromOpaque(refcon!).takeUnretainedValue()
            // Answer macOS at once: with an active tap, every key waits for this.
            let copy = event.copy() ?? event
            DispatchQueue.main.async { me.handle(type: type, event: copy) }
            return Unmanaged.passUnretained(event) // NEVER swallow
        }
        // macOS wants Input Monitoring for a listen-only tap, but only Accessibility,
        // which pasting needs anyway, for an active one. So one permission is enough.
        let options = Self.tapOptions(inputMonitoringGranted: HotkeyBlock.inputMonitoringAccess == kIOHIDAccessTypeGranted)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: options, eventsOfInterest: Self.wantedEvents,
                                           callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            Self.log.notice("tap not created: \(Self.facts(options), privacy: .public)")
            tapLive = false
            return false
        }
        eventTap = tap
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(Self.tapRunLoop, src, .commonModes)
        tapSource = src
        // Without permission, tapCreate can still succeed and the listener then
        // sits off, receiving nothing, so both checks are needed before saying it works.
        CGEvent.tapEnable(tap: tap, enable: true)
        // Where Input Monitoring is refused, macOS hands over an enabled tap that gets ⌃ and
        // ⌘ but no ordinary keys: holding works, ⌃⌘1 and canceling with a key don't.
        // It stays in place, because holding is better than nothing, but isn't called live.
        tapLive = HotkeyBlock.missingPermission() == nil && CGEvent.tapIsEnabled(tap: tap) && Self.hearsEveryKey()
        if tapLive {
            Self.log.notice("tap live: \(Self.facts(options), privacy: .public)")
        } else {
            Self.log.notice("tap created but off or partly deaf: \(Self.facts(options), privacy: .public)")
        }
        return tapLive
    }

    static let wantedEvents: CGEventMask =
        (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)

    /// What macOS really gave this app, which can be less than it asked for.
    private static func hearsEveryKey() -> Bool {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return true }   // can't tell
        var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
        guard CGGetEventTapList(count, &taps, &count) == .success else { return true }
        let own = taps.prefix(Int(count)).filter { $0.tappingProcess == getpid() }.map(\.eventsOfInterest)
        return hearsEveryKey(own)
    }

    /// `masks` are this app's own taps. None listed means macOS didn't say.
    static func hearsEveryKey(_ masks: [CGEventMask]) -> Bool {
        masks.isEmpty || masks.contains { $0 & wantedEvents == wantedEvents }
    }

    static func tapOptions(inputMonitoringGranted: Bool) -> CGEventTapOptions {
        inputMonitoringGranted ? .listenOnly : .defaultTap
    }

    /// The tap's own thread, so a busy main thread never holds up anyone's typing.
    private static let tapRunLoop: CFRunLoop = {
        final class Box: @unchecked Sendable { var loop: CFRunLoop? }
        let box = Box(), ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.loop = CFRunLoopGetCurrent()
            RunLoop.current.add(NSMachPort(), forMode: .common)   // keeps it running with no tap
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "QuickScribe hotkeys"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return box.loop!
    }()

    /// NSLog's text is hidden in the system log, so this says it in the open: which kind
    /// of tap, and what macOS allowed. Nothing personal.
    private static let log = Logger(subsystem: AppInfo.bundleID, category: "hotkeys")
    private static func facts(_ options: CGEventTapOptions) -> String {
        "\(options == .listenOnly ? "listen-only" : "active"), accessibility \(AXIsProcessTrusted()), "
            + "post \(CGPreflightPostEventAccess()), input monitoring \(HotkeyBlock.inputMonitoringAccess.rawValue)"
    }

    private func discardTap() {
        if let tapSource { CFRunLoopRemoveSource(Self.tapRunLoop, tapSource, .commonModes) }
        if let eventTap { CFMachPortInvalidate(eventTap) }
        tapSource = nil
        eventTap = nil
    }

    private func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        // Auto-repeat of a held key: already handled / irrelevant.
        if type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return }

        let flags = event.flags
        lastFlags = flags
        switch type {
        case .flagsChanged:
            let (intent, next) = Self.reduce(
                state: state,
                type: type,
                flags: flags,
                capturedRewrite: capturedRewrite,
                capturedAskReview: capturedAskReview,
                askConfig: askConfig
            )
            switch next {
            case .pending:
                pendingRewrite = Self.isRewrite(flags)
                armDwell()
            case .pendingAsk:
                armAskDwell()
            case .idle:
                dwellTimer?.invalidate(); dwellTimer = nil
            case .capturing, .capturingAsk:
                // ⇧ toggling mid-capture does NOT change the locked profile.
                break
            }
            state = next
            emit(intent)
        case .keyDown:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            if let index = Self.modeIndex(keyCode: keyCode, flags: flags) {
                // Inside the dwell window this was a shortcut, not a hold: nothing
                // starts. An already-running capture keeps going.
                if state == .pending || state == .pendingAsk {
                    dwellTimer?.invalidate(); dwellTimer = nil
                    state = .idle
                }
                emit(.selectMode(index: index))
                return
            }
            let (intent, next) = Self.reduce(
                state: state,
                type: type,
                flags: flags,
                capturedRewrite: capturedRewrite,
                capturedAskReview: capturedAskReview,
                askConfig: askConfig
            )
            if next != .pending && next != .pendingAsk { dwellTimer?.invalidate(); dwellTimer = nil }
            state = next
            emit(intent)
        default:
            break
        }
    }

    /// Dwell: capture begins only if ⌃⌘ are STILL held when it fires.
    private func armDwell() {
        dwellTimer?.invalidate()
        dwellTimer = Timer.scheduledTimer(withTimeInterval: AppInfo.holdDwell, repeats: false) { [weak self] _ in
            guard let self = self, case .pending = self.state else { return }
            self.state = .capturing
            self.capturedRewrite = Self.isRewrite(self.lastFlags)
            self.emit(.start(rewrite: self.capturedRewrite))
        }
    }

    /// Dwell for Ask chords: capture begins only if the matched Ask chord is still held.
    private func armAskDwell() {
        dwellTimer?.invalidate()
        dwellTimer = Timer.scheduledTimer(withTimeInterval: AppInfo.holdDwell, repeats: false) { [weak self] _ in
            guard let self = self, case .pendingAsk = self.state,
                  let review = Self.matchAskChord(flags: self.lastFlags, config: self.askConfig) else {
                self?.state = .idle
                return
            }
            self.state = .capturingAsk
            self.capturedAskReview = review
            self.emit(.startAsk(review: review))
        }
    }

    private var lastFlags: CGEventFlags = []

    private func emit(_ intent: Intent?) {
        guard let intent = intent else { return }
        DispatchQueue.main.async { [weak self] in self?.onIntent?(intent) }
    }
}
