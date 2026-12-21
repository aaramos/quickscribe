import AppKit

/// Tracks the most recently active non-QuickScribe application so Ask mode's
/// "Insert at cursor" pastes into whichever app the user is actively using.
@MainActor
final class ActiveAppTracker {
    private(set) var lastExternalApp: NSRunningApplication?
    private var observer: NSObjectProtocol?

    init() {
        let myPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != myPID {
            lastExternalApp = front
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != myPID else { return }
            MainActor.assumeIsolated {
                self?.lastExternalApp = app
            }
        }
    }

    deinit {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    /// Inserts text into the active external app. If QuickScribe currently owns focus,
    /// reactivates `lastExternalApp` first and waits briefly for focus to settle.
    func insertText(_ text: String, completion: @escaping (Bool, Bool) -> Void) {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication
        let performInsert: () -> Void = {
            switch InsertionTarget.current() {
            case .textField:
                Insertion.insert(text) { ok, _ in
                    completion(ok, false)
                }
            case .unsure:
                let ok = Insertion.pasteAndKeep(text)
                completion(ok, true)
            case .notText:
                let ok = Insertion.copy(text)
                completion(ok, true)
            }
        }

        if front?.processIdentifier == myPID, let target = lastExternalApp, !target.isTerminated {
            target.activate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                performInsert()
            }
        } else {
            performInsert()
        }
    }
}
