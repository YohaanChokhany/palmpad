import AppKit
import IOKit.pwr_mgt
import PalmpadKit
import os

/// The control panel's Mac side (D13, design doc 5.9): sleep, lock, display off, keep awake,
/// brightness and Dark Mode. Runs on the server queue; UI-bound work hops to main.
final class MacControls {
    private static let log = Logger.helper("controls")
    /// Something in the state changed on the Mac's side (brightness keys, Dark Mode switched
    /// in System Settings): send it to the phones.
    var onChange: (() -> Void)?

    private let queue: DispatchQueue
    /// Brightness keys are posted from here, not the server queue: posting can block while
    /// macOS works through earlier keys, and that must not hold up pointer input.
    private let keyQueue = DispatchQueue(label: "palmpad.helper.brightness", qos: .userInteractive)
    private var keepAwakeAssertion: IOPMAssertionID?
    private var brightnessCheck: DispatchWorkItem?
    private var lastBrightness: Double?
    private var lastDarkMode: Bool?
    private var poll: DispatchSourceTimer?

    init(queue: DispatchQueue) {
        self.queue = queue
        // Dark Mode switched anywhere (System Settings, Control Center, this helper).
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: nil
        ) { [weak self] _ in
            self?.queue.async { self?.checkForChanges() }
        }
    }

    var keepAwake: Bool { keepAwakeAssertion != nil }

    var brightness: Double? { Brightness.get() }

    var darkMode: Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        return (CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication) as? String) == "Dark"
    }

    func perform(_ command: MacCommand) {
        Self.log.info("Command: \(String(describing: command), privacy: .public)")
        switch command {
        case .wake:
            break   // the server declares user activity
        case .sleep:
            // A moment's delay so the phone sees its tap land before the goodbye arrives.
            queue.asyncAfter(deadline: .now() + 0.3) { Self.run("/usr/bin/pmset", "sleepnow") }
        case .lock:
            Self.lockScreen()
        case .displayOff:
            Self.run("/usr/bin/pmset", "displaysleepnow")
        case .setKeepAwake(let on):
            setKeepAwake(on)
        case .setBrightness(let level):
            keyQueue.async { [self] in setBrightness(level) }
        case .stepBrightness(let up):
            // A real key step, with macOS's own animation and indicator.
            keyQueue.async { MediaKeys.press(up ? .brightnessUp : .brightnessDown) }
        case .setDarkMode(let on):
            DispatchQueue.main.async {
                let script = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(on)"
                var error: NSDictionary?
                NSAppleScript(source: script)?.executeAndReturnError(&error)
                if let error { Self.log.error("Dark Mode failed: \(error, privacy: .public)") }
            }
        }
    }

    /// While a phone is connected: look for brightness changed on the Mac (its keys, or
    /// automatic brightness) once a second. One DisplayServices call; cheap.
    func setWatching(_ on: Bool) {
        if on, poll == nil {
            lastBrightness = brightness
            lastDarkMode = darkMode
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: 1)
            timer.setEventHandler { [weak self] in self?.checkForChanges() }
            timer.resume()
            poll = timer
        } else if !on {
            poll?.cancel()
            poll = nil
        }
    }

    private func checkForChanges() {
        let level = brightness
        let dark = darkMode
        let moved = switch (level, lastBrightness) {
        case let (now?, before?): abs(now - before) > 0.005
        case (nil, nil): false
        default: true
        }
        guard moved || dark != lastDarkMode else { return }
        lastBrightness = level
        lastDarkMode = dark
        onChange?()
    }

    // MARK: Keep awake

    /// Like `caffeinate -i`: no idle system sleep while on. The display may still sleep
    /// (and on most Macs that locks it); the Mac stays reachable. Not saved: it ends when
    /// the helper quits.
    private func setKeepAwake(_ on: Bool) {
        if on, keepAwakeAssertion == nil {
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                     IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     "Palmpad: Keep Awake" as CFString, &id)
            if result == kIOReturnSuccess { keepAwakeAssertion = id }
        } else if !on, let id = keepAwakeAssertion {
            IOPMAssertionRelease(id)
            keepAwakeAssertion = nil
        }
    }

    // MARK: Brightness

    /// Where the slider wants brightness, and where the keys pressed so far will leave it.
    ///
    /// Only real brightness keys bring up macOS's current (Liquid Glass) indicator. Don't
    /// draw it through the OSD framework (that shows the old pre-26 one), and don't set the
    /// level directly while pressing keys (each key animates from wherever the last set left
    /// it, which flickers). So the slider is followed with keys
    /// alone, pressed in quick succession the way a held key repeats: a full step (1/16)
    /// while far off, fine Shift-Option steps (1/64) for the last stretch. macOS animates
    /// each one, which is what makes it smooth. All of it runs on `keyQueue`.
    private var brightnessTarget: Double?
    private var keyLevel: Double = 0
    private var keyRepeat: DispatchSourceTimer?

    private func setBrightness(_ target: Double) {
        let target = min(max(target, 0), 1)
        if keyRepeat == nil {
            guard let current = Brightness.get() else { return }
            keyLevel = current
        }
        brightnessTarget = target
        brightnessCheck?.cancel()
        guard keyRepeat == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: keyQueue)
        // About the rate a held brightness key repeats.
        timer.schedule(deadline: .now(), repeating: 1.0 / 30)
        timer.setEventHandler { [weak self] in self?.keyStep() }
        timer.resume()
        keyRepeat = timer
    }

    private func keyStep() {
        guard let target = brightnessTarget else { return stopKeys() }
        let gap = target - keyLevel
        let full = 1.0 / 16, fine = 1.0 / 64
        if abs(gap) >= full {
            MediaKeys.press(gap > 0 ? .brightnessUp : .brightnessDown)
            keyLevel += gap > 0 ? full : -full
        } else if abs(gap) >= fine / 2 {
            MediaKeys.press(gap > 0 ? .brightnessUp : .brightnessDown, fine: true)
            keyLevel += gap > 0 ? fine : -fine
        } else {
            stopKeys()
        }
    }

    private func stopKeys() {
        keyRepeat?.cancel()
        keyRepeat = nil
        guard let target = brightnessTarget else { return }
        brightnessTarget = nil
        // Once the keys' animations have finished: if one went astray (focus changed, a key
        // dropped), set the exact level so the slider and the screen agree.
        let check = DispatchWorkItem { [weak self] in
            if let now = Brightness.get(), abs(now - target) > 1.0 / 64 { Brightness.set(target) }
            let level = Brightness.get()
            self?.queue.async { self?.lastBrightness = level }
        }
        brightnessCheck = check
        keyQueue.asyncAfter(deadline: .now() + 0.6, execute: check)
    }

    // MARK: Helpers

    private static func run(_ path: String, _ arguments: String...) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        do { try process.run() } catch { log.error("\(path, privacy: .public) failed: \(error, privacy: .public)") }
    }

    /// loginwindow's own "lock now" (what the Lock Screen menu item uses), from the private
    /// login framework; Control-Command-Q as a fallback.
    private static func lockScreen() {
        typealias Lock = @convention(c) () -> Int32
        if let framework = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let symbol = dlsym(framework, "SACLockScreenImmediate") {
            _ = unsafeBitCast(symbol, to: Lock.self)()
            return
        }
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 12, keyDown: down)   // Q
            event?.flags = [.maskCommand, .maskControl]
            event?.post(tap: .cghidEventTap)
        }
    }
}

/// The built-in display's brightness through the private DisplayServices framework (what
/// Control Center uses). External displays don't take it; those would need DDC.
///
/// Called from the server queue and the brightness key queue, hence the lock.
enum Brightness {
    private typealias Getter = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Setter = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let log = Logger.helper("controls")
    private static let framework = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let getter = dlsym(framework, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: Getter.self) }
    private static let setter = dlsym(framework, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: Setter.self) }

    private static let lock = NSLock()
    /// The last level read successfully, shown through a read that fails while the panel is
    /// still there (asleep, waking, mid-animation) instead of blanking the slider.
    private static var lastGood: Double?
    private static var lastProblem: String?

    /// The built-in display, if it's on (none in clamshell mode). Searched among online
    /// displays, not active ones: while mirroring (a projector over HDMI, say) only the
    /// mirror set's main display is active, so the built-in panel went missing and the
    /// phone's brightness slider was blank.
    private static var builtIn: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    static func get() -> Double? {
        lock.withLock {
            guard let getter else {
                note("DisplayServices unavailable")
                return nil
            }
            guard let display = builtIn else {
                lastGood = nil
                note("no built-in display online")
                return nil
            }
            var level: Float = -1
            let result = getter(display, &level)
            let asleep = CGDisplayIsAsleep(display) != 0
            // An asleep panel can read as 0; the level it wakes to is the last one seen.
            if result == 0, level >= 0, !(asleep && lastGood != nil) {
                lastGood = Double(level)
                lastProblem = nil
                return lastGood
            }
            note("read failed: result \(result), level \(level), asleep \(asleep), mirrored \(CGDisplayIsInMirrorSet(display) != 0)")
            return lastGood
        }
    }

    static func set(_ level: Double) {
        guard let setter, let display = lock.withLock({ builtIn }) else { return }
        _ = setter(display, Float(min(max(level, 0), 1)))
    }

    /// Logs a new reason the level can't be read, once (the poll asks every second).
    private static func note(_ problem: String) {
        guard problem != lastProblem else { return }
        lastProblem = problem
        log.error("Brightness: \(problem, privacy: .public)")
    }
}
