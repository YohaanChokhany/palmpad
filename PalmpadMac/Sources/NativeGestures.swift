import CoreGraphics
import Foundation
import IOKit
import PalmpadKit

/// M3b: the trackpad's own gesture events, built with undocumented CGEvent fields (D5).
///
/// Field numbers and values come from Mac Mouse Fix's TouchSimulator (open source),
/// which synthesizes the same events; this is our own implementation. They are private
/// and can change in any macOS release, which is why every gesture keeps its shortcut
/// fallback and a menu toggle to force it.
enum NativeGestureEvent {
    /// NSEventTypeGesture: the event type a trackpad's gesture stream arrives as.
    private static let gestureEventType: Int64 = 29
    /// IOHIDEventType values carried in field 110.
    private static let zoomSubtype: Int64 = 8
    private static let zoomToggleSubtype: Int64 = 22   // kIOHIDEventTypeZoomToggle: smart zoom

    enum Field {
        static let eventType: UInt32 = 55       // the event's type, settable as a field
        static let hidSubtype: UInt32 = 110     // which IOHID gesture this is
        static let magnification: UInt32 = 113  // per-event magnification (a double)
        static let phase: UInt32 = 132          // IOHIDEventPhaseBits
    }

    /// One magnify event. `amount` is this event's change, as in `NSEvent.magnification`:
    /// apps scale by (1 + amount) per event.
    static func postMagnify(amount: Double, phase: GesturePhase) {
        guard let event = CGEvent(source: nil) else { return }
        event.setIntegerValueField(.private(Field.eventType), value: gestureEventType)
        event.setIntegerValueField(.private(Field.hidSubtype), value: zoomSubtype)
        event.setIntegerValueField(.private(Field.phase), value: Int64(phase.hidPhaseBits))
        event.setDoubleValueField(.private(Field.magnification), value: amount)
        event.post(tap: .cghidEventTap)
    }

    /// Smart zoom, as a two-finger double-tap on a trackpad sends it. One event, no phase:
    /// the app decides what to zoom to (a column of text in Safari, the page in Preview).
    static func postSmartZoom() {
        guard let event = CGEvent(source: nil) else { return }
        event.setIntegerValueField(.private(Field.eventType), value: gestureEventType)
        event.setIntegerValueField(.private(Field.hidSubtype), value: zoomToggleSubtype)
        event.post(tap: .cghidEventTap)
    }
}

extension CGEventField {
    /// A private field by number. `CGEventField` is a Swift enum that only lists the public
    /// fields, so `init(rawValue:)` can't make one; both are 32-bit values underneath, and
    /// reinterpreting the bits is the standard way to reach the private ones.
    static func `private`(_ number: UInt32) -> CGEventField {
        unsafeBitCast(number, to: CGEventField.self)
    }
}

extension GesturePhase {
    /// IOHIDEventPhaseBits, as gesture events carry the phase.
    var hidPhaseBits: Int {
        switch self {
        case .began: 1
        case .changed: 2
        case .ended: 4
        case .cancelled: 8
        }
    }
}

/// Converts the phone's cumulative pinch progress into per-event magnification.
///
/// Progress p is (spread / starting spread) - 1, so the target zoom so far is 1 + p.
/// Apps multiply their scale by (1 + amount) for every event, so each event's amount is
/// the ratio of the new target to the previous one, minus 1. That makes the Mac's zoom
/// track the fingers' spread exactly, however many events it is split into.
struct MagnifyConverter {
    private var lastRatio = 1.0

    mutating func amount(for event: GestureEvent) -> Double {
        switch event.phase {
        case .began:
            lastRatio = 1
            return 0
        case .changed:
            let ratio = max(1 + event.progress, 0.05)
            defer { lastRatio = ratio }
            return ratio / lastRatio - 1
        case .ended, .cancelled:
            return 0
        }
    }
}

/// Native Space swipes (M3b): the Dock's own swipe events. Horizontal only: vertical events
/// built the same way (and matching a recorded trackpad swipe in type, motion, flavor,
/// progress sign, direction mask, options, velocity, field 110, sender and finger movement)
/// were ignored by the Dock on macOS 27.2.1, so Mission Control uses `DockNotification`.
///
/// On macOS 27 the Dock ignores the CGEvent fields older versions read and looks only at
/// a private IOHIDEvent carried inside the CGEvent. This builds that IOHIDEvent with IOKit's
/// exported (undocumented) functions and attaches it with SkyLight's `SLEventSetIOHIDEvent`.
/// Approach and field values from Mac Mouse Fix's TouchSimulator and FixDockSwipes (open
/// source); our own implementation. On macOS 27.2.1 the symbols exist, and an attached event
/// reads back with the same motion, flavor, progress and phase.
///
/// Everything is looked up at runtime with `dlsym`, so a macOS that drops a symbol turns
/// `isAvailable` false and the helper keeps using the shortcuts instead of crashing.
enum DockSwipeEvent {
    enum Motion: Int {
        case horizontal = 1   // Spaces and full-screen apps
        case vertical = 2     // Mission Control (up) and App Exposé (down)
    }

    // C function types. `@convention(c)` makes a Swift closure type match a C function pointer.
    private typealias Create = @convention(c) (CFAllocator?, UInt32, UInt64, UInt32) -> Unmanaged<CFTypeRef>?
    private typealias CreateVelocity = @convention(c) (CFAllocator?, UInt64, Double, Double, Double, UInt32) -> Unmanaged<CFTypeRef>?
    private typealias SetInteger = @convention(c) (CFTypeRef, UInt32, Int) -> Void
    private typealias SetFloat = @convention(c) (CFTypeRef, UInt32, Double) -> Void
    private typealias Append = @convention(c) (CFTypeRef, CFTypeRef, UInt32) -> Void
    private typealias Attach = @convention(c) (CGEvent, CFTypeRef) -> Void
    private typealias SetPhase = @convention(c) (CFTypeRef, UInt16) -> Void
    private typealias SetSender = @convention(c) (CFTypeRef, UInt64) -> Void

    private struct Functions {
        var create: Create
        var createVelocity: CreateVelocity
        var setInteger: SetInteger
        var setFloat: SetFloat
        var append: Append
        var attach: Attach
        var setPhase: SetPhase
        var setSender: SetSender
    }

    private static let functions: Functions? = {
        // SkyLight isn't linked by default; loading it makes its symbols findable.
        _ = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
        func find<T>(_ name: String, _: T.Type) -> T? {
            // RTLD_DEFAULT (-2): search every loaded image.
            dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let create = find("IOHIDEventCreate", Create.self),
              let createVelocity = find("IOHIDEventCreateVelocityEvent", CreateVelocity.self),
              let setInteger = find("IOHIDEventSetIntegerValue", SetInteger.self),
              let setFloat = find("IOHIDEventSetFloatValue", SetFloat.self),
              let append = find("IOHIDEventAppendEvent", Append.self),
              let attach = find("SLEventSetIOHIDEvent", Attach.self),
              let setPhase = find("IOHIDEventSetPhase", SetPhase.self),
              let setSender = find("IOHIDEventSetSenderID", SetSender.self) else { return nil }
        return Functions(create: create, createVelocity: createVelocity, setInteger: setInteger,
                         setFloat: setFloat, append: append, attach: attach, setPhase: setPhase,
                         setSender: setSender)
    }()

    static var isAvailable: Bool { functions != nil }

    // IOHIDEventTypes.h values.
    private static let dockSwipeType: UInt32 = 23
    private static let fieldBase: UInt32 = dockSwipeType << 16
    private static let maskField = fieldBase | 0
    private static let motionField = fieldBase | 1
    private static let progressField = fieldBase | 2
    private static let positionXField = fieldBase | 3
    private static let positionYField = fieldBase | 4
    private static let flavorField = fieldBase | 5
    private static let flavorDockPrimary = 3

    /// Builds one dock-swipe event. `progress` is cumulative since the swipe began, in Space
    /// widths (or Mission Control's full travel); `velocity` goes on the final event only and
    /// lets a quick flick finish the transition. `mask` is the direction (`SwipeMask`), sent
    /// once, as a trackpad does. Returns nil if the functions are missing.
    /// `step` is this event's change in progress, which a trackpad also reports as finger
    /// movement (x for horizontal, minus y for vertical).
    static func make(motion: Motion, progress: Double, phase: GesturePhase, velocity: Double = 0,
                     mask: Int = 0, step: Double = 0) -> CGEvent? {
        // Options 0 here, phase set below: passing the phase to IOHIDEventCreate also writes it
        // into the event's outer options word, which a trackpad leaves at 0. (Byte dumps of a
        // real swipe and ours differed only there, in the sender and in the finger position.)
        guard let f = functions, let event = CGEvent(source: nil),
              let hid = f.create(nil, dockSwipeType, mach_absolute_time(), 0)?.takeRetainedValue() else { return nil }
        f.setPhase(hid, UInt16(phase.hidPhaseBits))
        if senderID != 0 { f.setSender(hid, senderID) }
        if mask != 0 { f.setInteger(hid, maskField, mask) }
        f.setInteger(hid, motionField, motion.rawValue)
        f.setInteger(hid, flavorField, flavorDockPrimary)
        f.setFloat(hid, progressField, progress)
        if motion == .horizontal { f.setFloat(hid, positionXField, step) } else { f.setFloat(hid, positionYField, -step) }
        if phase == .ended || phase == .cancelled,
           let child = f.createVelocity(nil, mach_absolute_time(), velocity, velocity, 0, 0)?.takeRetainedValue() {
            f.append(hid, child, 0)
        }
        event.type = CGEventType(rawValue: 30)!   // the event type dock swipes travel as
        // A trackpad's dock swipes also carry the IOHID type in CGEvent field 110.
        event.setIntegerValueField(.private(NativeGestureEvent.Field.hidSubtype), value: Int64(dockSwipeType))
        // Copies the IOHIDEvent into the CGEvent (checked: our reference count is unchanged),
        // so ARC releasing `hid` afterwards is correct.
        f.attach(event, hid)
        return event
    }

    /// IORegistry ID of a multitouch trackpad (the built-in one if any), named as the sender
    /// the way a trackpad's own events name it. 0 if none is found.
    private static let senderID: UInt64 = {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"),
                                           &iterator) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(iterator) }
        var chosen: UInt64 = 0
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS else { continue }
            let builtIn = IORegistryEntryCreateCFProperty(service, "MT Built-In" as CFString, nil, 0)?
                .takeRetainedValue() as? Bool ?? false
            if builtIn { return id }
            if chosen == 0 { chosen = id }
        }
        return chosen
    }()
}

/// Turns the phone's swipe progress into dock-swipe progress and decides how a swipe ends.
struct DockSwipeConverter {
    /// Dock progress per unit of phone progress (fraction of the trackpad's width or height).
    /// 2.0 means half the trackpad's width moves one full Space. A first guess, to tune.
    static let gain = 2.0
    /// Signs and masks from recording the MacBook's own trackpad: left is
    /// negative progress with mask 4, right positive with 8, up *positive* with 1, down
    /// negative with 2. The phone's progress is negative for left and for up.
    static let horizontalSign = 1.0
    static let verticalSign = -1.0

    /// IOHIDSwipeMask. Mission Control and App Exposé do nothing without it; Spaces work
    /// either way.
    enum SwipeMask {
        static let up = 1, down = 2, left = 4, right = 8
    }

    private var last = 0.0
    private var lastDelta = 0.0
    private var maskSent = false

    /// The dock progress, phase, exit velocity and direction mask for one phone event.
    mutating func convert(_ event: GestureEvent) -> (progress: Double, phase: GesturePhase, velocity: Double, mask: Int, step: Double) {
        let horizontal = event.kind == .spaceSwipe
        let progress = event.progress * Self.gain * (horizontal ? Self.horizontalSign : Self.verticalSign)
        switch event.phase {
        case .began:
            last = progress
            lastDelta = 0
            maskSent = false
            return (progress, .began, 0, 0, progress)
        case .changed:
            let step = progress - last
            if step != 0 { lastDelta = step }
            last = progress
            // Like a trackpad: the direction goes on the first event that has one.
            var mask = 0
            if !maskSent, progress != 0 {
                maskSent = true
                mask = horizontal ? (progress < 0 ? SwipeMask.left : SwipeMask.right)
                                  : (progress > 0 ? SwipeMask.up : SwipeMask.down)
            }
            return (progress, .changed, 0, mask, step)
        case .ended, .cancelled:
            // Moving back toward the start when the fingers lift cancels, as on a trackpad.
            let reversed = lastDelta != 0 && (lastDelta > 0) != (last > 0)
            let phase: GesturePhase = event.phase == .cancelled || reversed ? .cancelled : .ended
            // Mac Mouse Fix's scale: the last per-event change times 100.
            return (last, phase, lastDelta * 100, 0, 0)
        }
    }
}

/// Mission Control and App Exposé, opened by the Dock's own notifications (the private
/// `CoreDockSendNotification` in ApplicationServices, which tools like Hammerspoon also use).
/// Unlike the Control-arrow shortcuts this doesn't depend on keyboard settings. Each call
/// toggles: sending Mission Control while it's open closes it.
enum DockNotification {
    private typealias Send = @convention(c) (CFString, UnsafeMutableRawPointer?) -> Void

    private static let send: Send? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification")
        .map { unsafeBitCast($0, to: Send.self) }

    static var isAvailable: Bool { send != nil }

    static func missionControl() { send?("com.apple.expose.awake" as CFString, nil) }
    static func appExpose() { send?("com.apple.expose.front.awake" as CFString, nil) }
}
