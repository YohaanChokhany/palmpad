import Dispatch

/// Wire protocol shared by the iPhone app and the Mac helper.
public enum PalmpadKit {
    /// Bumped whenever the wire format changes incompatibly. 2: TLS and pairing. 3: pointer,
    /// button, scroll (M1). 4: keyboard (M2). 5: modifiers on clicks. 6: gestures (M3).
    /// 7: Now Playing and audio (M3c). 8: goodbye (idle disconnect, M4). 9: Mac state, sleep
    /// and lock (D9). 10: control panel (D13). 11: Mac info for the home page (D14).
    /// 12: momentum glides on the Mac (D16). 13: disconnect from the Mac, round trip in
    /// hello, one iPhone at a time with take over (D21, D22).
    public static let protocolVersion = 13

    /// Bonjour service type the helper advertises and the phone browses for.
    /// Must match `NSBonjourServices` in both Info.plists (see project.yml).
    public static let bonjourServiceType = "_palmpad._tcp"
}

/// Monotonic clock in nanoseconds, local to one device.
///
/// Use it for round-trip times measured on a single device. It is not comparable
/// across devices; cross-device latency needs the clock-offset ping from
/// design doc section 5.4.
public enum MonotonicClock {
    public static func nowNanoseconds() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }
}
