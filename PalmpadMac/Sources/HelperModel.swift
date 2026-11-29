import AppKit
import PalmpadKit
import Observation

/// What the menu bar panel shows (D21, 2026-11-29): the helper's state in the iPhone app's
/// words, gathered from `HelperServer`'s callbacks by `AppDelegate`. Main thread only.
///
/// `@Observable`: SwiftUI views that read a property redraw when it changes.
@Observable
final class HelperModel {
    /// What the panel's buttons do, wired by `AppDelegate`, which owns the server.
    struct Actions {
        var setEnabled: (Bool) -> Void = { _ in }
        var pair: () -> Void = {}
        var openSettings: () -> Void = {}
        var disconnect: (CertificateFingerprint) -> Void = { _ in }
        var openSetupGuide: () -> Void = {}
    }

    @ObservationIgnored var actions = Actions()

    /// Remote control is allowed (the panel's switch); off, the helper doesn't listen.
    private(set) var enabled = true
    /// The listener's last report, for telling a failure from normal running.
    var listenerStatus = "Starting…"
    var paired: [PairedDevice] = []
    var connected: Set<CertificateFingerprint> = []
    /// The connected phones in detail, for the cards.
    var phones: [ConnectedPhone] = []
    /// Remote control is off until this time (Pause for 1 Hour), then comes back on.
    private(set) var pausedUntil: Date?
    @ObservationIgnored private var resumeTimer: Timer?
    /// A phone on another version tried to connect: its name, and whether it's newer.
    private(set) var versionMismatch: (name: String, phoneIsNewer: Bool)?
    private(set) var accessibilityTrusted = InputInjector.isTrusted
    private(set) var shortcutProblems: [String] = MissionControlShortcuts.problems()

    /// This Mac's certificate fingerprint: the one a paired iPhone trusts.
    var fingerprint: CertificateFingerprint?
    let macName = Host.current().localizedName ?? "This Mac"
    /// macOS's own picture of this Mac, the one the iPhone shows too.
    let macPicture = NSImage(named: NSImage.computerName)

    enum State {
        case paused, failed, connected, ready
    }

    var state: State {
        if !enabled { return .paused }
        if listenerStatus.hasPrefix("Listener failed") { return .failed }
        return connected.isEmpty ? .ready : .connected
    }

    var connectedNames: [String] {
        paired.filter { connected.contains($0.fingerprint) }.map(\.name)
    }

    /// Every connected phone is on the direct link.
    var allDirect: Bool { !phones.isEmpty && phones.allSatisfy(\.direct) }

    /// Something stopping the helper from working fully, with how to fix it.
    struct Problem: Identifiable {
        let id: String
        let text: String
        let fixTitle: String
        let fix: () -> Void
    }

    var problems: [Problem] {
        var list: [Problem] = []
        if !accessibilityTrusted {
            list.append(Problem(id: "accessibility", text: "Accessibility is off, so the iPhone can't move the pointer or type.",
                                fixTitle: "Fix", fix: { SystemSettings.accessibility.open() }))
        }
        if !shortcutProblems.isEmpty {
            list.append(Problem(id: "shortcuts", text: "Gestures limited: " + shortcutProblems.joined(separator: ", ") + ".",
                                fixTitle: "Fix", fix: { SystemSettings.keyboard.open() }))
        }
        if let mismatch = versionMismatch {
            let text = mismatch.phoneIsNewer
                ? "\(mismatch.name) has a newer Palmpad. Rebuild and reinstall this helper from the project."
                : "\(mismatch.name) has an older Palmpad. Rebuild and reinstall the iPhone app from Xcode."
            list.append(Problem(id: "version", text: text, fixTitle: "OK", fix: { [weak self] in
                self?.versionMismatch = nil
            }))
        }
        if state == .failed {
            list.append(Problem(id: "listener", text: listenerStatus, fixTitle: "Retry", fix: { [weak self] in
                self?.setEnabled(false)
                self?.setEnabled(true)
            }))
        }
        return list
    }

    func setEnabled(_ on: Bool) {
        resumeTimer?.invalidate()
        resumeTimer = nil
        pausedUntil = nil
        guard on != enabled else { return }
        enabled = on
        actions.setEnabled(on)
    }

    /// Remote control off for a while, then back on by itself.
    func pause(for interval: TimeInterval) {
        setEnabled(false)
        let until = Date().addingTimeInterval(interval)
        pausedUntil = until
        resumeTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            self?.setEnabled(true)
        }
    }

    func noteVersionMismatch(name: String, phoneVersion: Int) {
        versionMismatch = (name, phoneVersion > PalmpadKit.protocolVersion)
    }

    /// Permissions and shortcuts can change in System Settings at any time; checked when the
    /// panel opens, every few seconds while it's open, and now and then otherwise.
    func refreshChecks() {
        let trusted = InputInjector.isTrusted
        if trusted != accessibilityTrusted { accessibilityTrusted = trusted }
        let problems = MissionControlShortcuts.problems()
        if problems != shortcutProblems { shortcutProblems = problems }
    }
}
