import AppKit
import PalmpadKit
import Observation
import ServiceManagement
import UserNotifications
import os

/// The helper's settings (Settings v3, design doc 5.6), read by the preferences window and
/// pushed to the server. Main thread only.
///
/// `@Observable` makes SwiftUI views that read a property redraw when it changes, the same
/// macro the iPhone app's `AppSettings` uses.
@Observable
final class HelperPreferences {
    private let server: HelperServer
    private let notifier = ConnectNotifier()

    var nativeMagnify: Bool {
        didSet { save(nativeMagnify, Keys.nativeMagnify); server.setNativeMagnify(nativeMagnify) }
    }
    var nativeSwipes: Bool {
        didSet { save(nativeSwipes, Keys.nativeSwipes); server.setNativeSwipes(nativeSwipes) }
    }
    var notifyOnConnect: Bool {
        didSet {
            save(notifyOnConnect, Keys.notifyOnConnect)
            if notifyOnConnect { notifier.requestPermission { [weak self] in self?.refreshNotificationStatus() } }
        }
    }
    /// Minutes without input before the helper hangs up on a phone; 0 is never.
    var idleMinutes: Int {
        didSet { save(idleMinutes, Keys.idleMinutes); server.setIdleMinutes(idleMinutes) }
    }

    /// Opens the menu bar panel (set by `AppDelegate`).
    @ObservationIgnored var onOpenPanel: (() -> Void)?
    private(set) var paired: [PairedDevice] = []
    private(set) var connected: Set<CertificateFingerprint> = []
    private(set) var loginStatus: SMAppService.Status = .notRegistered
    private(set) var loginError: String?
    /// Whether macOS lets the helper post notifications, for the window to explain.
    private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined

    static let idleChoices = [0, 5, 15, 30, 60]

    /// The Mac's Wake for network access setting (`womp`) for each power source; nil when
    /// pmset doesn't list it (a desktop has no battery profile). Shown, never changed (D9).
    private(set) var wakeOnNetwork: (power: Bool?, battery: Bool?) = (nil, nil)

    private enum Keys {
        static let nativeMagnify = "nativeMagnify"
        static let nativeSwipes = "nativeSwipes"
        static let notifyOnConnect = "notifyOnConnect"
        static let idleMinutes = "idleMinutes"
    }

    init(server: HelperServer) {
        self.server = server
        let defaults = UserDefaults.standard
        nativeMagnify = defaults.object(forKey: Keys.nativeMagnify) as? Bool ?? true
        nativeSwipes = defaults.object(forKey: Keys.nativeSwipes) as? Bool ?? true
        notifyOnConnect = defaults.object(forKey: Keys.notifyOnConnect) as? Bool ?? true
        idleMinutes = defaults.object(forKey: Keys.idleMinutes) as? Int ?? 0
        // `didSet` doesn't run during init, so push the starting values once here.
        server.setNativeMagnify(nativeMagnify)
        server.setNativeSwipes(nativeSwipes)
        server.setIdleMinutes(idleMinutes)
        refreshLoginStatus()
        if notifyOnConnect { notifier.requestPermission { [weak self] in self?.refreshNotificationStatus() } }
        notifier.onDisconnect = { [weak server] fingerprint in server?.disconnect(fingerprint) }
        notifier.onOpen = { [weak self] in self?.onOpenPanel?() }
    }

    /// Everything the Settings window shows that can change outside it.
    func refreshAll() {
        refreshLoginStatus()
        refreshNotificationStatus()
        refreshWakeOnNetwork()
    }

    func refreshNotificationStatus() {
        notifier.status { [weak self] status in self?.notificationStatus = status }
    }

    /// Reads `pmset -g custom`, which prints a block per power source ("Battery Power:",
    /// "AC Power:") with a `womp` line in each.
    func refreshWakeOnNetwork() {
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            process.arguments = ["-g", "custom"]
            let pipe = Pipe()
            process.standardOutput = pipe
            guard (try? process.run()) != nil else { return }
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            var section = ""
            var result: (power: Bool?, battery: Bool?) = (nil, nil)
            for line in output.split(separator: "\n") {
                if line.hasSuffix(":") { section = String(line) }
                let fields = line.split(separator: " ")
                guard fields.first == "womp", let value = fields.last else { continue }
                if section.hasPrefix("Battery") { result.battery = value == "1" }
                if section.hasPrefix("AC") { result.power = value == "1" }
            }
            DispatchQueue.main.async { self.wakeOnNetwork = result }
        }
    }

    private func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }

    // MARK: Server events

    func pairedChanged(_ devices: [PairedDevice]) {
        paired = devices
    }

    func connectedChanged(_ fingerprints: Set<CertificateFingerprint>) {
        if notifyOnConnect {
            let names = Dictionary(paired.map { ($0.fingerprint, $0.name) }, uniquingKeysWith: { first, _ in first })
            notifier.connectedChanged(fingerprints, names: names)
        }
        connected = fingerprints
    }

    func phoneConnected(name: String, fingerprint: CertificateFingerprint) {
        if notifyOnConnect { notifier.connected(name: name, fingerprint: fingerprint) }
    }

    func forget(_ device: PairedDevice) {
        server.forget(device.fingerprint)
    }

    func forgetAll() {
        server.forgetAllDevices()
    }

    // MARK: Open at login

    /// `SMAppService.mainApp` registers this app bundle as a login item; the user can still
    /// switch it off in System Settings, General, Login Items. It registers whichever copy is
    /// running, so it is only offered from /Applications (a DerivedData build would register
    /// a folder Xcode later wipes).
    var canOpenAtLogin: Bool { Bundle.main.bundlePath.hasPrefix("/Applications/") }

    var openAtLogin: Bool {
        get { loginStatus == .enabled }
        set {
            loginError = nil
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                loginError = error.localizedDescription
            }
            refreshLoginStatus()
            if loginStatus == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        }
    }

    func refreshLoginStatus() {
        loginStatus = SMAppService.mainApp.status
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// System Settings panes the helper sends people to.
enum SystemSettings: String {
    case accessibility = "com.apple.preference.security?Privacy_Accessibility"
    case automation = "com.apple.preference.security?Privacy_Automation"
    case keyboard = "com.apple.Keyboard-Settings.extension"
    case battery = "com.apple.Battery-Settings.extension"
    case notifications = "com.apple.Notifications-Settings.extension"

    func open() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:" + rawValue)!)
    }
}

/// A notification when a paired phone connects, so a connection you didn't make stands out.
/// Quiet for a phone seen in the last 10 minutes: the app reconnects every time it comes back
/// to the foreground, and a banner each time would be noise.
final class ConnectNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// How long a phone must stay gone before its disconnect notifies (2026-11-29). A drop
    /// and reconnect inside it (the heartbeat restarting, the iPhone app reopening) is a blip
    /// and notifies neither way.
    private static let disconnectGrace: TimeInterval = 5
    /// The "connected" notification's Disconnect button: a surprise connection, one click.
    var onDisconnect: ((CertificateFingerprint) -> Void)?
    /// Clicking a notification itself: open the menu bar panel, whose phone card has
    /// Disconnect (macOS shows a banner's buttons only under the pointer).
    var onOpen: (() -> Void)?
    private static let phoneCategory = "phone-connected"
    private static let disconnectAction = "disconnect"
    /// Phones notified as connected and not yet as gone.
    private var present: Set<CertificateFingerprint> = []
    private var pendingDisconnects: [CertificateFingerprint: DispatchWorkItem] = [:]
    private var center: UNUserNotificationCenter { .current() }
    private static let log = Logger.helper("notifications")

    override init() {
        super.init()
        center.delegate = self
        let disconnect = UNNotificationAction(identifier: Self.disconnectAction, title: "Disconnect",
                                              options: [.destructive])
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.phoneCategory,
                                                                 actions: [disconnect], intentIdentifiers: [])])
    }

    /// Asks once; macOS remembers the answer and later calls return it without asking.
    func requestPermission(then done: @escaping () -> Void = {}) {
        center.requestAuthorization(options: [.alert]) { granted, error in
            Self.log.info("Notification permission: granted \(granted, privacy: .public), error \(String(describing: error), privacy: .public)")
            DispatchQueue.main.async(execute: done)
        }
    }

    func status(_ result: @escaping (UNAuthorizationStatus) -> Void) {
        center.getNotificationSettings { settings in
            DispatchQueue.main.async { result(settings.authorizationStatus) }
        }
    }

    /// A phone finished its first hello on a new connection.
    func connected(name: String, fingerprint: CertificateFingerprint) {
        if let pending = pendingDisconnects.removeValue(forKey: fingerprint) {
            pending.cancel()
            Self.log.info("\(name, privacy: .public) back within the grace period; no notifications")
            return
        }
        // Already present: a second connection replacing the first (the Wi-Fi and AirDrop
        // handover opens the new one before closing the old).
        guard present.insert(fingerprint).inserted else { return }
        post(title: "\(name) connected",
             body: "It can now control this Mac. If this wasn't you, click Disconnect.",
             fingerprint: fingerprint, connected: true)
    }

    /// The phones connected now, after any change. A phone gone for `disconnectGrace`
    /// notifies as disconnected.
    func connectedChanged(_ connected: Set<CertificateFingerprint>, names: [CertificateFingerprint: String]) {
        for fingerprint in connected {
            pendingDisconnects.removeValue(forKey: fingerprint)?.cancel()
        }
        for gone in present.subtracting(connected) where pendingDisconnects[gone] == nil {
            let name = names[gone] ?? "An iPhone"
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingDisconnects[gone] = nil
                self.present.remove(gone)
                self.post(title: "\(name) disconnected", body: "It can no longer control this Mac.",
                          fingerprint: gone, connected: false)
            }
            pendingDisconnects[gone] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.disconnectGrace, execute: work)
        }
    }

    /// One notification per phone: each replaces that phone's last, so they don't pile up.
    private func post(title: String, body: String, fingerprint: CertificateFingerprint, connected: Bool) {
        center.getNotificationSettings { [center] settings in
            Self.log.info("\(title, privacy: .public); notification status \(settings.authorizationStatus.rawValue, privacy: .public)")
            let send = {
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                if connected {
                    content.categoryIdentifier = Self.phoneCategory
                    content.userInfo = ["fingerprint": fingerprint.base64URL]
                }
                let request = UNNotificationRequest(identifier: "phone-\(fingerprint.base64URL)", content: content, trigger: nil)
                center.add(request) { error in
                    if let error { Self.log.error("Notification failed: \(error.localizedDescription, privacy: .public)") }
                }
            }
            switch settings.authorizationStatus {
            case .notDetermined:
                center.requestAuthorization(options: [.alert]) { granted, _ in if granted { send() } }
            case .authorized, .provisional:
                send()
            default:
                break
            }
        }
    }

    /// The Disconnect button on a "connected" notification.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            DispatchQueue.main.async { self.onOpen?() }
        }
        if response.actionIdentifier == Self.disconnectAction,
           let id = response.notification.request.content.userInfo["fingerprint"] as? String,
           let fingerprint = CertificateFingerprint(base64URL: id) {
            DispatchQueue.main.async { self.onDisconnect?(fingerprint) }
        }
        completionHandler()
    }

    // Show the banner even if the helper happens to be the active app (its window is open).
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}
