import Foundation
import PalmpadKit

/// Performs the phone's gestures (design doc 5.3, D5). Native gesture events where they are
/// implemented and enabled (M3b), keyboard shortcuts otherwise (M3a).
///
/// Status: pinch uses native magnify and Space swipes native dock-swipe events, each with a
/// menu toggle back to the shortcuts. Mission Control and App Exposé open through the Dock's
/// notifications (native vertical dock swipes are ignored on macOS 27), shortcuts if missing.
final class GesturePerformer {
    /// Helper menu toggle "Native Pinch Zoom". Set from the main thread via HelperServer.
    var nativeMagnify = true
    /// Helper menu toggle "Native Space Swipes".
    var nativeSwipes = true

    private var stepper = GestureStepper()
    private var magnify = MagnifyConverter()
    private var nativeMagnifyActive = false   // which path the current pinch started on
    private var dockSwipe = DockSwipeConverter()
    private var nativeSwipeActive = false     // which path the current swipe started on
    /// Bumped by every swipe, so a late resend from an old swipe can't end a new one.
    private var swipeGeneration = 0
    private let keys: KeyInjector
    private let queue: DispatchQueue

    init(keys: KeyInjector, queue: DispatchQueue) {
        self.keys = keys
        self.queue = queue
    }

    func handle(_ event: GestureEvent) {
        if event.kind == .smartZoom {
            // No shortcut does this, so there is no fallback to switch to.
            NativeGestureEvent.postSmartZoom()
            return
        }
        if event.kind == .magnify {
            // Decide once per pinch, so flipping the toggle mid-pinch can't mix the two paths.
            if event.phase == .began { nativeMagnifyActive = nativeMagnify }
            if nativeMagnifyActive {
                NativeGestureEvent.postMagnify(amount: magnify.amount(for: event), phase: event.phase)
                return
            }
        }
        if event.kind == .spaceSwipe {
            if event.phase == .began { nativeSwipeActive = nativeSwipes && DockSwipeEvent.isAvailable }
            if nativeSwipeActive {
                postDockSwipe(event)
                return
            }
        }
        for step in stepper.steps(for: event) {
            switch step {
            case .up where DockNotification.isAvailable: DockNotification.missionControl()
            case .down where DockNotification.isAvailable: DockNotification.appExpose()
            default: keys.press(Self.shortcut(for: step))
            }
        }
    }

    private func postDockSwipe(_ event: GestureEvent) {
        let motion: DockSwipeEvent.Motion = event.kind == .spaceSwipe ? .horizontal : .vertical
        let (progress, phase, velocity, mask, step) = dockSwipe.convert(event)
        if phase == .began { swipeGeneration &+= 1 }
        guard let cgEvent = DockSwipeEvent.make(motion: motion, progress: progress, phase: phase,
                                                velocity: velocity, mask: mask, step: step) else { return }
        cgEvent.post(tap: .cghidEventTap)
        guard phase == .ended || phase == .cancelled else { return }
        // The Dock sometimes misses the final event when the Mac is busy and the transition
        // sticks halfway; Mac Mouse Fix sends it again after 0.2 s and 0.5 s, and so do we.
        let generation = swipeGeneration
        for delay in [0.2, 0.5] {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.swipeGeneration == generation else { return }
                cgEvent.post(tap: .cghidEventTap)
            }
        }
    }

    private static func shortcut(for step: GestureStepper.Step) -> KeyStroke {
        switch step {
        case .left: KeyStroke(.special(.left), modifiers: .control)     // Move left a space
        case .right: KeyStroke(.special(.right), modifiers: .control)   // Move right a space
        case .up: KeyStroke(.special(.up), modifiers: .control)         // Mission Control
        case .down: KeyStroke(.special(.down), modifiers: .control)     // Application windows
        case .zoomIn: KeyStroke(.character("="), modifiers: .command)
        case .zoomOut: KeyStroke(.character("-"), modifiers: .command)
        }
    }
}

/// Checks that the Mission Control shortcuts the fallbacks rely on are on and unchanged
/// (System Settings, Keyboard, Keyboard Shortcuts, Mission Control).
enum MissionControlShortcuts {
    /// Symbolic hot key IDs with their default arrow keycodes. The default modifier value
    /// 8650752 is Control plus the fn flag macOS sets on arrow keys.
    private static let expected: [(id: String, name: String, key: SpecialKey)] = [
        ("79", "Move left a space", .left),
        ("81", "Move right a space", .right),
        ("32", "Mission Control", .up),
        ("33", "Application windows", .down),
    ]
    private static let controlWithFunctionFlag = 8_650_752

    /// Names of shortcuts that are off or remapped; empty when all is well.
    static func problems() -> [String] {
        let hotKeys = UserDefaults.standard.persistentDomain(forName: "com.apple.symbolichotkeys")?["AppleSymbolicHotKeys"]
            as? [String: Any] ?? [:]
        return expected.compactMap { item in
            // Absent from the prefs means the system default, which is on.
            guard let entry = hotKeys[item.id] as? [String: Any] else { return nil }
            if entry["enabled"] as? Bool == false { return "\(item.name) is off" }
            if let parameters = (entry["value"] as? [String: Any])?["parameters"] as? [Int], parameters.count == 3,
               parameters[1] != Int(item.key.keyCode) || parameters[2] != controlWithFunctionFlag {
                return "\(item.name) is remapped"
            }
            return nil
        }
    }
}
