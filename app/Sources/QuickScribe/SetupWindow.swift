import AppKit
import SwiftUI

/// The first-run window: microphone, hotkeys, a practice dictation, then Ask. It opens by
/// itself only when something is missing or was lost, and any time from Check Setup… in the menu.
@MainActor
final class SetupWindow: NSObject, NSWindowDelegate {
    let model: SetupModel
    private var window: NSWindow?
    private var poll: Timer?
    /// The person closed the window without finishing.
    var onClose: (() -> Void)?

    init(actions: SetupModel.Actions) {
        model = SetupModel(actions: actions)
        super.init()
        model.onHotkeysReady = { [weak self] in self?.bringForward() }
    }

    private(set) var isOpen = false

    /// A dictation now is the practice one: its words go in the window, not the clipboard.
    var isPracticing: Bool { isOpen && model.step == .tryIt && window?.isKeyWindow == true }

    func show(returning: Bool = false) {
        if !isOpen {
            isOpen = true
            model.restart(returning: returning)
            // Permissions change in System Settings, and macOS sends no notice.
            poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.model.refresh() }
            }
        }
        if window == nil { window = makeWindow() }
        bringForward()
    }

    func close() {
        endPolling()
        window?.orderOut(nil)
    }

    private func endPolling() {
        isOpen = false
        poll?.invalidate()
        poll = nil
    }

    private func bringForward() {
        guard isOpen else { return }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: SetupView.size),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "Set Up \(AppInfo.displayName)"
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView: SetupView(model: model))
        win.delegate = self
        win.center()
        return win
    }

    // Quitting does not come through here, so a relaunch halfway still counts as open.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        endPolling()
        onClose?()
        return true
    }
}

struct SetupView: View {
    static let size = NSSize(width: 480, height: 410)
    static let footerHeight: CGFloat = 56

    @ObservedObject var model: SetupModel
    var system = ProcessInfo.processInfo.operatingSystemVersion

    var body: some View {
        VStack(spacing: 0) {
            currentPage.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer.frame(height: Self.footerHeight)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    /// The step on screen, at its own height, so a test can check that it fits.
    var currentPage: some View {
        Group {
            switch model.step {
            case .welcome: welcome
            case .microphone: microphone
            case .hotkeys: hotkeys
            case .tryIt: tryIt
            case .ask: ask
            }
        }
        .padding(.horizontal, 36)
        .padding(.top, 24)
        .padding(.bottom, 12)
    }

    // MARK: Steps

    private var welcome: some View {
        page(symbol: "waveform", title: "Welcome to \(AppInfo.displayName)",
             text: "Hold a key, talk, and your words appear where you're typing. Setup takes about a minute.") {
            VStack(alignment: .leading, spacing: 8) {
                welcomeLine("mic", "Allow the microphone")
                welcomeLine("keyboard", "Turn on the hotkey")
                welcomeLine("text.bubble", "Try it once")
            }
        }
    }

    private var microphone: some View {
        page(symbol: "mic", title: "Allow the microphone",
             text: "\(AppInfo.displayName) listens only while you hold the hotkey, or after you start a hands-free recording.") {
            switch model.status.microphone {
            case .allowed:
                done("Microphone allowed")
            case .notAsked:
                Button("Allow Microphone…") { model.allowMicrophone() }
                    .controlSize(.large)
                    .disabled(model.askingForMicrophone)
            case .denied:
                Button("Open Microphone Settings") { model.openMicrophoneSettings() }
                    .controlSize(.large)
                hint("The microphone is turned off for \(AppInfo.displayName), and macOS won't ask again. Turn it on in Settings, then come back here.")
            }
        }
    }

    @ViewBuilder private var hotkeys: some View {
        switch model.status.hotkeys {
        case .ready:
            page(symbol: "keyboard", title: "Turn on the hotkey",
                 text: "Hold \(AppInfo.holdLabel) (Control and Command) in any app to talk.") {
                done("Hotkey is on")
            }
        case .starting:
            page(symbol: "keyboard", title: "Turn on the hotkey", text: "Permission is on. Starting the hotkey…") {
                ProgressView().controlSize(.small)
            }
        case .blocked(.accessibility):
            page(symbol: "keyboard", title: "Turn on the hotkey",
                 text: "\(model.isReturning ? "This is no longer on. " : "")Allow \(AppInfo.displayName) under \(HotkeyBlock.accessibilityName(on: system)), so it can notice the hotkey and type for you.") {
                permission(.accessibility, button: "Open Settings",
                           choice: HotkeyBlock.offersChosenApps(on: system) ? Self.everywhere : nil)
            }
        case .blocked(.inputMonitoring):
            page(symbol: "keyboard", title: "One more permission",
                 text: "Turn on \(AppInfo.displayName) under Input Monitoring too. Some hotkeys don't work without it.") {
                permission(.inputMonitoring, button: "Open Settings")
            }
        case .blocked(.needsRelaunch):
            page(symbol: "arrow.clockwise", title: "Reopen to finish",
                 text: "The permissions are on. \(AppInfo.displayName) needs to reopen before the hotkey works. You'll come back to this window.") {
                Button("Reopen \(AppInfo.displayName)") { model.reopenApp() }
                    .controlSize(.large)
            }
        }
    }

    private var tryIt: some View {
        page(symbol: model.heard.isEmpty ? "text.bubble" : "checkmark.circle",
             title: model.heard.isEmpty ? "Try it" : (model.isLastStep ? "You're all set" : "It works"),
             text: model.heard.isEmpty
                ? "Hold \(AppInfo.holdLabel) (Control and Command), say hello, then let go."
                : "It works the same in any app. Look for \(AppInfo.displayName) in the menu bar for modes and settings.") {
            ScrollView {
                Text(model.heard.isEmpty ? "Your words appear here." : model.heard)
                    .foregroundStyle(model.heard.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(height: 90)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
            if let problem = model.cleanupProblem {
                hint("\(problem) Dictation still works, without AI cleanup.")
            }
        }
    }

    private var ask: some View {
        page(symbol: model.askIsOn ? "checkmark.circle" : "questionmark.bubble",
             title: model.askIsOn ? "You're all set" : "Want to ask questions too?",
             text: model.askIsOn
                ? "Hold \(model.askOffer?.keys ?? "") and ask. Change it any time in Ask Settings, in the menu."
                : "Hold \(model.askOffer?.keys ?? "") and ask out loud. The answer opens in a small window. \(model.askOffer?.answers ?? "")") {
            if model.askIsOn {
                done("Ask is on")
            } else {
                Button("Turn On Ask") { model.turnOnAsk() }.controlSize(.large)
                hint("It's optional. You can turn it on later under Settings in the menu.")
            }
        }
    }

    // MARK: Pieces

    private func welcomeLine(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 22).accessibilityHidden(true)
            Text(text)
        }
    }

    private func page<Content: View>(symbol: String, title: String, text: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(height: 42)
                .accessibilityHidden(true)
            Text(title).font(.title2.weight(.semibold))
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            content().padding(.top, 4)
            Spacer(minLength: 0)
        }
    }

    /// What macOS 27.3 calls full access, in its own words.
    static let everywhere = "Control your entire Mac and all apps"

    /// `choice` is the option to pick where the page has more than a switch.
    @ViewBuilder private func permission(_ block: HotkeyBlock, button: String, choice: String? = nil) -> some View {
        // A picture of what to look for, not a control.
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(AppInfo.displayName)
                if let choice { Text(choice).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            if choice == nil {
                Capsule().fill(Color.accentColor)
                    .frame(width: 34, height: 20)
                    .overlay(alignment: .trailing) { Circle().fill(.white).padding(2) }
            }
        }
        .padding(10)
        .frame(width: 280)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(choice.map { "For \(AppInfo.displayName), choose \($0)" }
                            ?? "In the list, turn on the switch next to \(AppInfo.displayName)")

        Button(button) { model.open(block) }.controlSize(.large)

        if model.visited.contains(block) || model.isReturning {
            hint("Already allowed? Select \(AppInfo.displayName) in the list, remove it with the minus button, then add it again.")
        }
    }

    private func done(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .font(.headline)
            .foregroundStyle(.green)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        HStack {
            Text(model.isReturning ? "" : "Step \(model.step.rawValue + 1) of \(model.stepCount)")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            if model.step == .ask {
                Button(model.askIsOn ? "Done" : "Not Now") { model.finish() }
                    .keyboardShortcut(.defaultAction)
            } else if model.isLastStep {
                Button(model.heard.isEmpty ? "Finish Without Trying" : "Done") { model.finish() }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(model.step == .tryIt && model.heard.isEmpty ? "Skip" : "Continue") { model.goOn() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canContinue)
            }
        }
        .padding(.horizontal, 20)
    }
}
