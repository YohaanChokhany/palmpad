import AppKit
import IOKit.pwr_mgt
import os

/// Watches the Mac's lock, display sleep and system sleep transitions (D9, design doc 5.8),
/// logs them and reports lock and sleep to the server. Read the log with
/// `/usr/bin/log stream --level info --predicate 'subsystem == "com.palmpad.helper"'`.
///
/// Lock state comes from distributed notifications, which loginwindow posts to every process
/// in the session; sleep and display sleep come from `NSWorkspace`'s notification center (not
/// the default one: these are only posted there). Main thread only.
final class SystemStateMonitor {
    static let log = Logger.helper("power")
    /// The lock screen came up (true) or went away (false).
    var onLockChanged: ((Bool) -> Void)?
    /// The displays went to sleep (true) or woke (false).
    var onDisplaysAsleep: ((Bool) -> Void)?
    /// The Mac is about to sleep. Runs before the observer returns, which is what holds sleep
    /// back for a moment, so keep it short.
    var onWillSleep: (() -> Void)?
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    /// Whether the lock screen is up right now, from the window server's session dictionary.
    static var isLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let events: [(NotificationCenter, Notification.Name, String, (() -> Void)?)] = [
            (distributed, Notification.Name("com.apple.screenIsLocked"), "screen locked", { [weak self] in self?.onLockChanged?(true) }),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), "screen unlocked", { [weak self] in self?.onLockChanged?(false) }),
            (workspace, NSWorkspace.screensDidSleepNotification, "displays slept", { [weak self] in self?.onDisplaysAsleep?(true) }),
            (workspace, NSWorkspace.screensDidWakeNotification, "displays woke", { [weak self] in self?.onDisplaysAsleep?(false) }),
            (workspace, NSWorkspace.willSleepNotification, "system will sleep", { [weak self] in self?.onWillSleep?() }),
            (workspace, NSWorkspace.didWakeNotification, "system woke", nil),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, "session switched away", nil),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, "session active", nil),
        ]
        for (center, name, label, action) in events {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Self.log.info("Power: \(label, privacy: .public)")
                action?()
            }
            tokens.append((center, token))
        }
        Self.log.info("Power: monitor started, locked \(Self.isLocked, privacy: .public)")
    }
}

extension Logger {
    /// The helper's log, by area. Read it with the command in `SystemStateMonitor`'s comment.
    static func helper(_ category: String) -> Logger {
        Logger(subsystem: "com.palmpad.helper", category: category)
    }
}

/// Tells macOS that someone is using the Mac. Posted input events move the pointer and type,
/// but macOS doesn't count them as activity: the screen stays dark and a Mac woken in the
/// background goes back to sleep. Declaring activity turns the screens
/// on, finishes a background wake and resets the idle sleep timer, as a real touch would.
enum UserActivity {
    private static var assertion = IOPMAssertionID(0)
    private static var lastDeclared = Date.distantPast
    private static let lock = NSLock()
    /// At most once a second: each call is a round trip to powerd, and input arrives at 120 Hz.
    private static let interval: TimeInterval = 1

    static func declare(force: Bool = false) {
        lock.withLock { declareLocked(force: force) }
    }

    private static func declareLocked(force: Bool) {
        guard force || Date().timeIntervalSince(lastDeclared) >= interval else { return }
        lastDeclared = Date()
        // Passing the same assertion id back updates the existing assertion instead of
        // creating a new one each time (`&` hands Swift's variable to C as a pointer).
        let result = IOPMAssertionDeclareUserActivity("Palmpad input" as CFString, kIOPMUserActiveLocal, &assertion)
        if result != kIOReturnSuccess {
            SystemStateMonitor.log.error("Power: declaring user activity failed (\(result, privacy: .public))")
        }
    }
}
