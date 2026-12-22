import AppKit
import ApplicationServices
import AVFoundation
import IOKit.hid
import QuickScribeCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let prompts = PromptLibrary(fileURL: AppInfo.dataFolder.appendingPathComponent("prompts.json"))
    private lazy var endpointStore = EndpointSettingsStore(secrets: KeychainSecrets(service: AppInfo.bundleID + ".endpoint"))
    private lazy var askStore = AskSettingsStore(secrets: KeychainProfileSecrets(servicePrefix: AppInfo.bundleID))
    private lazy var activeAppTracker = ActiveAppTracker()
    private lazy var askController = AskController(store: askStore, endpointStore: endpointStore, appTracker: activeAppTracker)
    private lazy var askPane = AskPaneController(controller: askController)
    private lazy var askSettingsWindow = AskSettingsWindow(askController: askController)
    private lazy var session = SessionController(prompts: prompts, endpointStore: endpointStore)
    /// What the two model submenus show, and the background refresh behind them.
    private lazy var modelStore = MenuModelStore(endpointStore: endpointStore)
    /// Builds the menu bar menu. Owns nothing itself, so it can be read in a test.
    private let menuAssembly = MainMenuAssembly()
    /// A menu is on screen. A refresh that lands now waits for the close, so
    /// the list never changes under the person reading it.
    private var menuIsOpen = false
    private var rebuildAfterClose = false
    private lazy var settingsWindow = SettingsWindow(
        library: prompts,
        endpointStore: endpointStore,
        askStore: askStore,
        onAskSettingsChanged: { [weak self] in self?.syncAskConfig() },
        onOpenAskSettings: { [weak self] in self?.askSettingsWindow.show() }
    )

    /// Icon A equalizer animation — runs ONLY while recording.
    /// Static template glyph at rest so idle CPU is zero.
    private var iconTimer: Timer?
    private var iconPhase: Double = 0
    /// Why AI cleanup can't run right now. Dictation still works without it.
    private var cleanupProblem: String?
    /// A release newer than this app, when GitHub says so. The menu carries
    /// it until the next check says we are level again; the pill says it
    /// once per version, kept in UserDefaults under this key.
    private var availableUpdate: (version: String, page: URL, archive: UpdateChecker.Archive?)?
    /// This copy as an update target, or why it cannot install over itself
    /// (built from source, or run from a translocated copy). Read once.
    private lazy var updateTarget = UpdateInstaller.target(bundle: .main, appName: AppInfo.displayName,
                                                           currentVersion: AppInfo.version)
    private var updateInstalling = false
    private static let updateNotifiedKey = "UpdateNoticeVersion"
    /// One session for the whole life of the app. Ephemeral stores nothing
    /// on disk; keeping it alive lets the connection wind down on its own
    /// instead of building and abandoning a stack every day.
    private let updateSession = URLSession(configuration: .ephemeral)
    private var cleanupDown: Bool { cleanupProblem != nil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)  // LSUIElement belt-and-suspenders
        SettingsWindow.installEditMenuIfNeeded()

        // 2.3.0 left an IP location answer in the shared web cache. Nothing uses that cache now.
        URLCache.shared.removeAllCachedResponses()

        // Keep the default Ask server synced with QuickScribe's configured Inference server.
        askStore.syncWithConfiguredEndpoint(endpointStore.load())
        _ = askPane

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = MenuBarIcon.image()
        statusItem.button?.image?.size = NSSize(width: 22, height: 22)
        statusItem.button?.toolTip = AppInfo.displayName

        wireMenuActions()
        wireAskMode()
        // The store is told where answers go and starts fetching before the
        // first menu is built, or that menu shows a false empty list.
        MenuLaunch.start(store: modelStore,
                         onRefreshFinished: { [weak self] in self?.refreshLanded() },
                         buildMenu: { [weak self] in self?.rebuildMenu() })
        settingsWindow.onConnectionChanged = { [weak self] addressChanged, keyChanged in
            guard let self else { return }
            if addressChanged { self.modelStore.addressChanged() }
            if keyChanged { self.modelStore.keyChanged() }
            self.askStore.syncWithConfiguredEndpoint(self.endpointStore.load())
            self.askController.reloadSettings()
            self.modelStore.refreshIfUseful()
            self.rebuildMenu()
        }
        session.onProfileChange = { [weak self] in self?.rebuildMenu() }
        session.onPhaseChange = { [weak self] recording in
            guard let self = self else { return }
            if recording {
                self.startIconAnimation()
            } else {
                self.stopIconAnimation()
            }
            self.rebuildMenu()   // keep the hands-free toggle label truthful
        }

        wireSetup()
        if setupMemory.opensAtLaunch(setupStatus()) {
            // Setup asks for each permission when the person gets to it.
            setupMemory.progress = .open
            setupWindow.show()
            startReadinessMonitor()
            ensureHotkeyPermissions()
        } else {
            requestMic { [weak self] in
                guard let self = self else { return }
                self.startReadinessMonitor()
                self.ensureHotkeyPermissions()
            }
        }
        startUpdateChecks()
    }

    // MARK: - Update notice and install

    /// A question to GitHub at launch and once a day. It runs beside
    /// dictation, never before it: nothing here gates a recording, and every
    /// failure is a silent no, logged in one short line with no URL in it.
    private func startUpdateChecks() {
        runUpdateCheck()
        Timer.scheduledTimer(withTimeInterval: 24 * 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.runUpdateCheck() }
        }
    }

    private func runUpdateCheck() {
        Task { [weak self] in
            guard let self else { return }
            guard let feed = AppInfo.updateFeed else {
                NSLog("QuickScribe: update feed address refused; no update check")
                return
            }
            let answer = await UpdateChecker.check(feed: feed,
                                                   appName: AppInfo.displayName,
                                                   appVersion: AppInfo.version,
                                                   session: updateSession)
            guard !self.updateInstalling else { return }   // the menu keeps what is being installed
            switch answer {
            case .newer(let version, let page, let archive):
                self.availableUpdate = (version, page, archive)
                let busy = !self.session.pillIsFree
                if let notice = Self.updateNotice(answer,
                                                  lastNotified: UserDefaults.standard
                                                      .string(forKey: Self.updateNotifiedKey),
                                                  sessionBusy: busy) {
                    UserDefaults.standard.set(notice, forKey: Self.updateNotifiedKey)
                    self.overlayWarn("Version \(notice) is out. Open the \(AppInfo.displayName) menu.",
                                     autoHideAfter: 5)
                }
                self.rebuildMenu()
            case .current:
                if self.availableUpdate != nil {
                    self.availableUpdate = nil
                    self.rebuildMenu()
                }
            case .malformed:
                NSLog("QuickScribe: update check got an answer it could not read")
            case .failed:
                NSLog("QuickScribe: update check did not reach GitHub")
            }
        }
    }

    /// A notice only goes on an empty pill. It would otherwise bury whatever
    /// the person is reading, dictation or a permission warning alike, and
    /// hide again before anyone could. A skipped notice is not a told one:
    /// the version stays unmarked so a later check announces into a quiet
    /// screen. The menu item still appears now; a menu opens when the person
    /// chooses, interrupting nothing.
    nonisolated static func updateNotice(_ answer: UpdateChecker.Check, lastNotified: String?,
                                         sessionBusy: Bool) -> String? {
        guard !sessionBusy else { return nil }
        return UpdateChecker.noticeVersion(for: answer, lastNotified: lastNotified)
    }

    @objc private func openReleasePage() {
        if let page = availableUpdate?.page { NSWorkspace.shared.open(page) }
    }

    /// The menu offers one-click install only when it can finish the job:
    /// the release has an archive, and this copy has a real signature to
    /// hold the download to.
    private var updateInstallable: Bool {
        guard availableUpdate?.archive != nil, case .success = updateTarget else { return false }
        return true
    }

    /// One click: download, check the signature, swap the app, relaunch.
    /// Never during a dictation, and never twice at once. Any failure leaves
    /// the installed app untouched and opens the release page, so the person
    /// can still update by hand.
    private func installUpdate() {
        guard !updateInstalling, let update = availableUpdate, let archive = update.archive,
              let feed = AppInfo.updateFeed else { return }
        guard case .success(let target) = updateTarget else { openReleasePage(); return }
        guard !session.isDictating else {
            overlayWarn("Finish the dictation first, then choose Install again.", autoHideAfter: 4)
            return
        }
        updateInstalling = true
        rebuildMenu()
        overlayWarn("Downloading version \(update.version)…")
        let agent = "\(AppInfo.displayName)/\(AppInfo.version)"
        Task { [weak self] in
            do {
                let installed = try await UpdateInstaller.install(
                    archive: archive, version: update.version, target: target, feed: feed,
                    userAgent: agent, download: UpdateInstaller.urlSessionDownload)
                NSLog("QuickScribe: installed version %@; relaunching", update.version)
                try UpdateInstaller.startRelauncher(pid: ProcessInfo.processInfo.processIdentifier, app: installed)
                self?.overlayWarn("Version \(update.version) installed. Relaunching…")
                try? await Task.sleep(for: .milliseconds(600))
                NSApp.terminate(nil)
            } catch {
                guard let self else { return }
                let reason = (error as? UpdateInstaller.Failure)?.description ?? "unexpected error"
                NSLog("QuickScribe: update install stopped: %@", reason)
                self.updateInstalling = false
                self.rebuildMenu()
                self.overlayWarn("Couldn't update: \(reason). Opening the release page.", autoHideAfter: 6)
                self.openReleasePage()
            }
        }
    }

    /// True only when the global event tap is live (hotkeys actually work).
    private var hotkeysLive: Bool { session.hotkeys.tapLive }

    // MARK: - Menu-bar icon states

    private func applyIcon(animated: Bool, dimmed: Bool = false) {
        guard let button = statusItem.button else { return }
        let img = (animated || cleanupDown)
            ? (animated ? MenuBarIcon.animatedImage(phase: iconPhase, dimmed: dimmed)
                        : MenuBarIcon.image(dimmed: true))
            : MenuBarIcon.image(dimmed: dimmed)
        img.size = NSSize(width: 22, height: 22)
        button.image = img
    }

    /// ~12.5 fps equalizer micro-motion — visible life, negligible CPU.
    /// Stopped the moment recording ends (static glyph at rest).
    private func startIconAnimation() {
        iconPhase = 0
        applyIcon(animated: true)
        iconTimer?.invalidate()
        iconTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, self.session.isRecording else { return }
                self.iconPhase += 0.55
                self.applyIcon(animated: true)
            }
        }
    }

    private func stopIconAnimation() {
        iconTimer?.invalidate(); iconTimer = nil
        applyIcon(animated: false, dimmed: cleanupDown)
    }

    // MARK: - Permissions onboarding (requested once, explained clearly)

    /// Accessibility can NEVER prompt (tccd: "Service kTCCServiceAccessibility
    /// does not allow prompting") — AXIsProcessTrustedWithOptions shows no
    /// dialog, it only registers the app in the settings list. Old code
    /// assumed a dialog and silently activated a dead tap. Now: open the
    /// page for whichever permission is in the way ONCE, poll, and show honest
    /// state throughout (icon + overlay).
    private func ensureHotkeyPermissions() {
        // Setup logging: a re-granted Accessibility grant once went unconfirmed on
        // screen, so each step leaves a short trace. No personal details.
        NSLog("QuickScribe: accessibility at launch: \(AXIsProcessTrusted() ? "granted" : "not granted")")
        // While setup is open, nothing is tried until the permissions are in place:
        // trying without them can make macOS ask about Input Monitoring by itself.
        if !setupWindow.isOpen || HotkeyBlock.missingPermission() == nil, session.activate() {
            NSLog("QuickScribe: hotkeys started at launch")
            applyIcon(animated: false, dimmed: cleanupDown)
            statusItem.button?.toolTip = readyTip
            rebuildMenu()
            return
        }
        // With no permission missing, the timer below tries once more before
        // anyone is asked to relaunch.
        if let missing = HotkeyBlock.missingPermission() { showHotkeyBlock(missing) }
        NSLog("QuickScribe: waiting timer started (checks every 2 s)")
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            Task { @MainActor in
                guard let self = self else { t.invalidate(); return }
                if let missing = HotkeyBlock.missingPermission() {
                    // While the SAME permission is missing nothing has changed — do
                    // NOT rebuildMenu() every 2s (swapping statusItem.menu yanks a
                    // menu the user may be reading shut, and the poll ran forever).
                    // Granting one can uncover the other, and that is worth saying.
                    if missing != self.hotkeyBlock { self.showHotkeyBlock(missing) }
                    return
                }
                // Already tried without Input Monitoring: wait for it, don't retry.
                if self.awaitingInputMonitoring,
                   HotkeyBlock.inputMonitoringAccess != kIOHIDAccessTypeGranted { return }
                NSLog("QuickScribe: no permission refused, starting hotkeys")
                if self.session.activate() {
                    t.invalidate()
                    NSLog("QuickScribe: hotkeys started after grant")
                    self.applyIcon(animated: false, dimmed: self.cleanupDown)
                    self.statusItem.button?.toolTip = self.readyTip
                    if !self.setupWindow.isOpen {
                        self.overlayWarn("Hotkeys live ✓  Hold \(AppInfo.holdLabel) to talk", autoHideAfter: 3)
                    }
                    self.rebuildMenu()
                } else {
                    let block = HotkeyBlock.afterFailedStart()
                    if block == .needsRelaunch {
                        // Trusted but tap refused (tccd cache race): force an
                        // app relaunch so the grant is re-evaluated fresh.
                        t.invalidate()
                        NSLog("QuickScribe: hotkeys did NOT start after grant — relaunch needed")
                    }
                    self.awaitingInputMonitoring = block == .inputMonitoring
                    self.showHotkeyBlock(block)
                }
            }
        }
    }

    /// What keeps the hotkeys off, as last shown. Only read while they are off.
    private var hotkeyBlock: HotkeyBlock?
    /// The hotkeys were tried and stayed off with Input Monitoring never granted.
    private var awaitingInputMonitoring = false

    /// Says what is in the way on the pill and in the menu, and the first time it
    /// is seen opens its settings page, or lets macOS ask when it never has.
    private func showHotkeyBlock(_ block: HotkeyBlock) {
        NSLog("QuickScribe: hotkeys blocked by \(block)")
        hotkeyBlock = block
        rebuildMenu()
        guard !setupWindow.isOpen else { return }   // the window says it, and opens the page on a click
        overlayWarn(block.notice)
        guard openedPermissionPages.insert(block).inserted else { return }
        if block == .inputMonitoring, HotkeyBlock.inputMonitoringAccess == kIOHIDAccessTypeUnknown {
            HotkeyBlock.requestInputMonitoring()   // its prompt has its own way to Settings
        } else {
            openPermissionSettings(block)
        }
    }

    private var openedPermissionPages: Set<HotkeyBlock> = []

    private func openPermissionSettings(_ block: HotkeyBlock) {
        // Asking is what puts the app in the list, so there is a switch to turn on.
        if block == .inputMonitoring { HotkeyBlock.requestInputMonitoring() }
        if let url = block.settingsURL { NSWorkspace.shared.open(url) }
    }

    // MARK: - Setup window

    private let setupMemory = SetupMemory(defaults: .standard)
    private lazy var setupWindow: SetupWindow = SetupWindow(actions: SetupModel.Actions(
        status: { [weak self] in
            self?.setupStatus() ?? SetupStatus(microphone: .notAsked, hotkeys: .starting)
        },
        askForMicrophone: { done in
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                Task { @MainActor in done() }
            }
        },
        openMicrophoneSettings: {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        },
        openPermissionSettings: { [weak self] block in
            if block == .accessibility {
                // Puts the app in the Accessibility list, so there is a switch to turn on.
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
            self?.openPermissionSettings(block)
        },
        reopenApp: { [weak self] in self?.reopenForSetup() },
        askOffer: { [weak self] in
            guard let self else { return nil }
            self.askController.ensureDefaultServerSynced()   // a server set up for dictation answers here too
            return AskOffer(settings: self.askController.settings, appleProblem: self.askController.appleProblem)
        },
        turnOnAsk: { [weak self] in
            guard let self else { return }
            var ask = self.askController.settings
            ask.enabled = true
            self.askController.updateSettings(ask)
        },
        finish: { [weak self] in
            self?.setupMemory.progress = .finished
            self?.setupWindow.close()
        }))

    /// What a start that was tried and failed is waiting for, or nil.
    private var failedStart: HotkeyBlock? {
        if awaitingInputMonitoring { return .inputMonitoring }
        return hotkeyBlock == .needsRelaunch ? .needsRelaunch : nil
    }

    private func setupStatus() -> SetupStatus {
        SetupStatus(microphone: SetupStatus.currentMicrophone(),
                    hotkeys: SetupStatus.hotkeys(missing: HotkeyBlock.missingPermission(), live: hotkeysLive,
                                                 failedStart: failedStart))
    }

    private func wireSetup() {
        setupWindow.onClose = { [weak self] in
            guard let self else { return }
            self.setupMemory.progress = .finished
            // Closed early: say what is still off, as the app does without setup.
            if !self.hotkeysLive, let block = self.hotkeyBlock { self.overlayWarn(block.notice) }
        }
        // The practice dictation goes in the setup window, not through the clipboard.
        session.targetReader = { [weak self] in
            self?.setupWindow.isPracticing == true ? .textField : InsertionTarget.current()
        }
        session.textInserter = { [weak self] text, done in
            guard let self, self.setupWindow.isPracticing else {
                Insertion.insert(text, completion: done)
                return
            }
            self.setupWindow.model.received(text)
            done(true, false)
        }
    }

    private func reopenForSetup() {
        do {
            try UpdateInstaller.startRelauncher(pid: ProcessInfo.processInfo.processIdentifier, app: Bundle.main.bundleURL)
            setupMemory.progress = .open
            NSApp.terminate(nil)
        } catch {
            NSLog("QuickScribe: could not start the relauncher")
            overlayWarn("Couldn't reopen. Quit \(AppInfo.displayName) from its menu, then open it again.", autoHideAfter: 6)
        }
    }

    private func overlayWarn(_ msg: String, autoHideAfter: TimeInterval? = nil) {
        session.showOverlay(.error(msg), autoHide: autoHideAfter)
    }

    private func requestMic(done: @escaping () -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            done()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async { done() }
            }
        default:
            // Denied previously — mic prompt will NOT re-appear; say so.
            overlayWarn("Mic denied. Enable it in System Settings → Privacy → Microphone.", autoHideAfter: 5)
            done()
        }
    }

    // MARK: - Readiness

    /// Apple Intelligence can be turned on or finish downloading at any time, so this
    /// keeps checking. Also makes sure the speech model is there and warmed up.
    private var readinessTimer: Timer?

    private func startReadinessMonitor() {
        session.prepare()
        checkReadiness()
        readinessTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkReadiness() }
        }
    }

    private func checkReadiness() {
        let problem = AppleCleaner.unavailableReason()
        guard problem != cleanupProblem else { return }
        cleanupProblem = problem
        setupWindow.model.cleanupProblem = problem
        if !session.isRecording { applyIcon(animated: false, dimmed: cleanupDown) }
        statusItem.button?.toolTip = problem.map { "\(AppInfo.displayName): \($0)" } ?? readyTip
        rebuildMenu()
    }

    private var readyTip: String { "\(AppInfo.displayName): ready, hold \(AppInfo.holdLabel)" }

    // MARK: - Menu

    private func rebuildMenu() {
        // The menu is a value: everything it shows is read now, and a menu
        // already open keeps what it was given.
        let settings = endpointStore.load()
        let askSettings = askStore.load()
        let state = MainMenuAssembly.State(
            hotkeysOff: !hotkeysLive,
            hotkeyBlock: hotkeyBlock ?? HotkeyBlock.missingPermission() ?? .needsRelaunch,
            cleanupProblem: cleanupProblem,
            recording: session.isRecording,
            profile: session.defaultProfile,
            snapshot: modelStore.snapshot(),
            updateVersion: availableUpdate?.version,
            speechModel: settings.speechModel,
            cleanupModel: settings.cleanupModel,
            askEnabled: askSettings.enabled,
            askQuickShortcutLabel: askSettings.quickChord.plainLabel,
            askServerName: askSettings.activeServer?.name,
            askServers: askSettings.choices.map { ($0.id, $0.name) },
            askActiveServerID: askSettings.activeServer?.id,
            updateInstallable: updateInstallable,
            updateInstalling: updateInstalling)
        statusItem.menu = menuAssembly.build(state)
    }

    /// A refresh finished. The menu is rebuilt so the fresh list is actually
    /// seen, unless a menu is on screen: rebuilding then would yank it from
    /// under the person reading it, so the rebuild waits for the close.
    private func refreshLanded() {
        if menuIsOpen {
            rebuildAfterClose = true
        } else {
            rebuildMenu()
        }
    }

    /// Where the assembly's clicks land: each one changes the app and rebuilds
    /// the menu, so the next open shows the new choice.
    private func wireMenuActions() {
        menuAssembly.actions = MainMenuAssembly.Actions(
            selectProfile: { [weak self] id in self?.session.selectProfile(id) },
            chooseApple: { [weak self] label in self?.setModelChoice(label: label, apple: true) },
            chooseModel: { [weak self] label, model in
                self?.setModelChoice(label: label, apple: false, model: model)
            },
            toggleHandsFree: { [weak self] in self?.session.toggleHandsFree() },
            openPermissionSettings: { [weak self] block in self?.openPermissionSettings(block) },
            openReleasePage: { [weak self] in self?.openReleasePage() },
            showSettings: { [weak self] in self?.showSettings() },
            refreshModels: { [weak self] in self?.modelStore.refreshIfUseful() },
            menuDidOpen: { [weak self] in self?.menuIsOpen = true },
            menuDidClose: { [weak self] in
                guard let self else { return }
                self.menuIsOpen = false
                guard self.rebuildAfterClose else { return }
                self.rebuildAfterClose = false
                // Every open starts a refresh, so nearly every click comes
                // through here. AppKit's order between this and the clicked
                // item's action is not certain, so the rebuild waits for the
                // next main-queue turn rather than racing that action.
                DispatchQueue.main.async { [weak self] in self?.rebuildMenu() }
            },
            openAskSettings: { [weak self] in self?.askSettingsWindow.show() },
            selectAskServer: { [weak self] id in self?.askController.selectServer(id) },
            askAboutScreen: { [weak self] choice in self?.askController.addScreen(choice) },
            installUpdate: { [weak self] in self?.installUpdate() },
            showAbout: { [weak self] in self?.showAbout() },
            showSetup: { [weak self] in self?.setupWindow.show() })
    }

    private func wireAskMode() {
        askController.onOpenSettings = { [weak self] in self?.askSettingsWindow.show() }
        askController.onSettingsChanged = { [weak self] in self?.syncAskConfig() }
        session.onAskWillStart = { [weak self] in self?.askController.handleWillStartSpokenAsk() }
        session.onAskTranscript = { [weak self] raw, isReview in
            self?.askController.handleSpokenRequest(transcript: raw, isReview: isReview)
        }
        syncAskConfig()
        askController.warmContext()
    }

    private func syncAskConfig() {
        askController.reloadSettings()
        let ask = askStore.load()
        session.hotkeys.askConfig = HotkeyManager.AskHotkeyConfig(
            enabled: ask.enabled,
            quick: ask.quickChord,
            review: ask.reviewChord
        )
        rebuildMenu()
    }

    /// Apple Native, or a server model, on one route only: speech and cleanup
    /// are independent. A choice applies from the next dictation, because every
    /// session reads the settings when it starts.
    private func setModelChoice(label: String, apple: Bool, model: String? = nil) {
        endpointStore.save(MainMenuAssembly.applied(endpointStore.load(), label: label, apple: apple, model: model))
        // The Settings page, if it is open, may now be describing a route that
        // no longer sends words, or miss one that does.
        settingsWindow.connectionChangedOutside()
        rebuildMenu()
    }

    @objc private func showSettings() { settingsWindow.show() }

    /// The standard About panel, saying which version and build this is. A
    /// menu bar app has no window of its own, so it comes to the front first.
    private func showAbout() {
        let lines = AppInfo.aboutLines(version: AppInfo.version, build: AppInfo.build, commit: AppInfo.commit)
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: AppInfo.displayName,
            .applicationVersion: lines.version,
            .version: lines.build,
            .credits: NSAttributedString(string: "Releases: github.com/\(AppInfo.githubRepo)",
                                         attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                                                      .foregroundColor: NSColor.secondaryLabelColor])
        ])
    }
}
