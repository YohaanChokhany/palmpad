import AppKit
import os
import Carbon.HIToolbox
import PalmpadKit

/// Starts the server and the monitors, and feeds `model`, which the menu bar panel shows
/// (D21: the panel replaced the old NSMenu). The SwiftUI app in `MenuPanel.swift` creates it.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = HelperModel()
    private let server = HelperServer()
    private let systemState = SystemStateMonitor()
    private lazy var preferences = HelperPreferences(server: server)
    private lazy var preferencesWindow = PreferencesWindowController(preferences: preferences, model: model)
    private var pairingWindow: PairingWindowController?
    private let pairingFlow = PairingFlow()
    private var setupGuide: SetupGuideController?
    private var checkTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.actions = HelperModel.Actions(
            setEnabled: { [weak self] on in self?.setEnabled(on) },
            pair: { [weak self] in self?.pair() },
            openSettings: { [weak self] in self?.openSettings() },
            disconnect: { [weak self] fingerprint in self?.server.disconnect(fingerprint) },
            openSetupGuide: { [weak self] in self?.openSetupGuide() }
        )
        server.onStatus = { [weak self] text in self?.model.listenerStatus = text }
        server.onActivity = { text in
            Logger.helper("activity").notice("\(text, privacy: .public)")
        }
        server.onPairedDevicesChanged = { [weak self] devices in
            self?.model.paired = devices
            self?.preferences.pairedChanged(devices)
        }
        server.onConnectedChanged = { [weak self] connected in
            self?.model.connected = connected
            self?.preferences.connectedChanged(connected)
        }
        server.onPhonesChanged = { [weak self] phones in
            if self?.model.phones != phones { self?.model.phones = phones }
        }
        server.onFingerprint = { [weak self] fingerprint in self?.model.fingerprint = fingerprint }
        preferences.onOpenPanel = { Self.openPanel() }
        server.onVersionMismatch = { [weak self] name, version in
            self?.model.noteVersionMismatch(name: name, phoneVersion: version)
        }
        server.onPhoneConnected = { [weak self] name, fingerprint in
            self?.preferences.phoneConnected(name: name, fingerprint: fingerprint)
        }
        _ = preferences  // pushes saved settings to the server before it starts
        server.onPairingClosed = { [weak self] pairedName in self?.pairingClosed(pairedName) }
        server.start()
        systemState.onLockChanged = { [weak self] locked in self?.server.setLocked(locked) }
        systemState.onWillSleep = { [weak self] in self?.server.macWillSleep() }
        systemState.onDisplaysAsleep = { [weak self] asleep in self?.server.setDisplaysAsleep(asleep) }
        systemState.start()

        // Keyboard: map characters to keys on the current layout, and rebuild on a switch.
        server.update(keyMap: .current())
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in self?.server.update(keyMap: .current()) }

        // First launch: the setup guide, which asks for Accessibility with an explanation.
        // Later launches ask directly if it was revoked; the panel shows the state.
        if !SetupGuideController.completed {
            openSetupGuide()
        } else if !InputInjector.isTrusted {
            InputInjector.requestTrust()
        }
        // The menu bar icon shows problems even while the panel is closed.
        checkTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.model.refreshChecks()
        }
    }

    private func openSetupGuide() {
        if setupGuide == nil {
            let guide = SetupGuideController(model: model, preferences: preferences, pairing: pairingFlow,
                                             startPairing: { [weak self] in self?.beginPairing(showWindow: false) })
            guide.onClose = { [weak self] in
                guard let self else { return }
                // A code still up in the guide stops working with it.
                if case .waiting = pairingFlow.phase, pairingWindow == nil { server.cancelPairing() }
                setupGuide = nil
            }
            setupGuide = guide
        }
        setupGuide?.show()
    }

    /// Opens the pairing window with a fresh code, or puts a new code in the open one.
    private func pair() {
        beginPairing(showWindow: true)
    }

    /// A fresh pairing code, in the pairing window or (`showWindow` false) the setup guide.
    private func beginPairing(showWindow: Bool) {
        server.beginPairing { [weak self] invite in
            guard let self, let invite else { return }
            pairingFlow.phase = .waiting(invite, expires: Date().addingTimeInterval(HelperServer.pairingWindow))
            pairingFlow.newCode = { [weak self] in self?.beginPairing(showWindow: showWindow) }
            guard showWindow else { return }
            if pairingWindow == nil {
                let controller = PairingWindowController(flow: pairingFlow)
                controller.onUserClose = { [weak self] in
                    self?.server.cancelPairing()
                    self?.pairingWindow = nil
                }
                pairingWindow = controller
            }
            pairingWindow?.show()
        }
    }

    /// Opens the menu bar panel as if its icon were clicked. `MenuBarExtra` has no API for
    /// it, so this finds the app's status bar button and clicks it.
    static func openPanel() {
        func button(in view: NSView) -> NSButton? {
            if let button = view as? NSButton, String(describing: type(of: button)).contains("StatusBarButton") { return button }
            for subview in view.subviews {
                if let found = button(in: subview) { return found }
            }
            return nil
        }
        for window in NSApp.windows where String(describing: type(of: window)).contains("StatusBarWindow") {
            if let content = window.contentView, let found = button(in: content) {
                found.performClick(nil)
                return
            }
        }
    }

    /// Quitting while a phone is connected leaves it unable to reach the Mac until Palmpad
    /// is opened again here, so ask first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let names = model.phones.map(\.name)
        guard !names.isEmpty else { return .terminateNow }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Quit Palmpad?"
        alert.informativeText = "\(names.formatted(.list(type: .and))) will be disconnected and can't reach this Mac until you open Palmpad again."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    private func openSettings() {
        preferencesWindow.show()
    }

    private func setEnabled(_ on: Bool) {
        if on { server.start() } else { server.stop() }
    }

    /// The server closed pairing: an iPhone paired (a tick, then the window closes), or the
    /// code ran out (the window offers a new one).
    private func pairingClosed(_ pairedName: String?) {
        if let name = pairedName {
            pairingFlow.phase = .paired(name)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, case .paired = pairingFlow.phase else { return }
                pairingWindow?.dismiss()
                pairingWindow = nil
            }
        } else if case .waiting = pairingFlow.phase {
            pairingFlow.phase = .expired
        }
    }
}
