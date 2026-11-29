import Foundation

/// Every message on the wire is wrapped in an envelope.
///
/// `seq` increases by one per message per connection, so the receiver can drop
/// stale motion samples (design doc section 5.4). `sentAt` is the sender's
/// `MonotonicClock` reading at send time.
public struct Envelope: Codable, Equatable, Sendable {
    public var seq: UInt64
    public var sentAt: UInt64
    public var message: Message

    public init(seq: UInt64, sentAt: UInt64, message: Message) {
        self.seq = seq
        self.sentAt = sentAt
        self.message = message
    }
}

/// All message types.
///
/// Swift synthesizes `Codable` for enums with associated values, so JSON looks like
/// `{"hello": {"_0": {...}}}`. JSON is fine for M0; the motion path may move to a
/// compact binary encoding later without changing this type.
public enum Message: Codable, Equatable, Sendable {
    case hello(Hello)
    case helloAck(HelloAck)
    case pairRequest(PairRequest)
    case pairResult(PairResult)
    case pointer(PointerMotion)
    case button(ButtonEvent)
    case scroll(ScrollMotion)
    case text(TextInput)
    case keyPress(KeyStroke)
    case gesture(GestureEvent)
    // Now Playing and audio (protocol 7, design doc 5.7)
    case nowPlaying(NowPlaying?)       // nil: nothing is playing
    case image(ImageAsset)
    case media(MediaCommand)
    case audio(AudioState)
    case audioCommand(AudioCommand)
    // Protocol 8
    case goodbye(Goodbye)
    // Protocol 9 (D9 sleep and lock, design doc 5.8)
    case macState(MacState)
    case macCommand(MacCommand)
    // Protocol 11 (D14 home page)
    case macInfo(MacInfo)
}

/// Mac to phone: the Mac's state, sent after the first hello and whenever it changes.
/// Fields added later are optional, so an older message still decodes.
public struct MacState: Codable, Equatable, Sendable {
    /// The lock screen is up; typed input goes to the password field.
    public var locked: Bool
    // Control panel (protocol 10, design doc 5.9)
    /// The helper is holding the Mac awake (no idle sleep; the display may still sleep).
    public var keepAwake: Bool?
    /// Built-in display brightness, 0...1. Nil when there is none to control (clamshell
    /// with an external display, or a desktop Mac).
    public var brightness: Double?
    public var darkMode: Bool?
    /// The displays are asleep (Display Off, or idle); the Mac is awake.
    public var displayOff: Bool?

    public init(locked: Bool, keepAwake: Bool? = nil, brightness: Double? = nil, darkMode: Bool? = nil,
                displayOff: Bool? = nil) {
        self.locked = locked
        self.keepAwake = keepAwake
        self.brightness = brightness
        self.darkMode = darkMode
        self.displayOff = displayOff
    }
}

/// Phone to Mac: commands for the Mac itself.
public enum MacCommand: Codable, Equatable, Sendable {
    /// Turn the screens on and finish waking. Sent after reconnecting to a Mac that said it
    /// was going to sleep; the connection attempt alone only wakes it in the background.
    case wake
    // Control panel (protocol 10, design doc 5.9)
    case sleep
    case lock
    /// Screens off, Mac awake.
    case displayOff
    case setKeepAwake(Bool)
    /// 0...1, through the brightness keys so the Mac shows its indicator.
    case setBrightness(Double)
    /// One brightness-key step (1/16).
    case stepBrightness(up: Bool)
    case setDarkMode(Bool)
}

/// Mac to phone, just before the helper closes a connection on purpose. The phone uses the
/// reason to decide whether to reconnect on its own.
public struct Goodbye: Codable, Equatable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// No input for `idleMinutes` (helper setting). The phone waits for the user before
        /// reconnecting, or the connection would come straight back.
        case idle
        /// The Mac is going to sleep. The phone stops reconnecting (each attempt would wake
        /// the Mac in the background) until the user asks for it.
        case sleep
        /// Someone at the Mac disconnected this phone from the menu bar or a notification
        /// (protocol 13). The phone stays off until the user asks to reconnect.
        case disconnectedByMac
        /// One iPhone at a time (protocol 13): another one, `otherPhone`, is connected. The
        /// phone waits, offering to take over.
        case inUse
        /// Another iPhone, `otherPhone`, took over. The phone stays off until asked.
        case takenOver
    }

    public var reason: Reason
    public var idleMinutes: Int?
    /// For `inUse` and `takenOver`: the other iPhone's name, as paired on the Mac.
    public var otherPhone: String?

    public init(reason: Reason, idleMinutes: Int? = nil, otherPhone: String? = nil) {
        self.reason = reason
        self.idleMinutes = idleMinutes
        self.otherPhone = otherPhone
    }
}

/// Phone to Mac, first message on a connection made from a scanned QR invite.
/// The helper accepts it only while its pairing window is open and the token matches.
public struct PairRequest: Codable, Equatable, Sendable {
    public var token: Data
    public var deviceName: String

    public init(token: Data, deviceName: String) {
        self.token = token
        self.deviceName = deviceName
    }
}

/// Mac to phone, answer to `pairRequest`. On `accepted == false` the helper closes the connection.
public struct PairResult: Codable, Equatable, Sendable {
    public var accepted: Bool
    public var macName: String

    public init(accepted: Bool, macName: String) {
        self.accepted = accepted
        self.macName = macName
    }
}

/// Phone to Mac, first message on a connection.
public struct Hello: Codable, Equatable, Sendable {
    public var protocolVersion: Int
    public var deviceName: String
    /// The phone's median heartbeat round trip, for the Mac's menu bar to show (protocol 13).
    public var roundTripMs: Double?
    /// On a connection's first hello: disconnect any other iPhone and take over (the user
    /// tapped Use Here Instead). Without it, a second iPhone is turned away (protocol 13).
    public var takeOver: Bool?

    public init(protocolVersion: Int = PalmpadKit.protocolVersion, deviceName: String, roundTripMs: Double? = nil,
                takeOver: Bool? = nil) {
        self.protocolVersion = protocolVersion
        self.deviceName = deviceName
        self.roundTripMs = roundTripMs
        self.takeOver = takeOver
    }
}

/// Mac to phone, reply to `hello`.
///
/// `echoSentAt` copies the `sentAt` of the hello's envelope, so the phone can compute
/// the round-trip time on its own clock: `now - echoSentAt`.
public struct HelloAck: Codable, Equatable, Sendable {
    public var protocolVersion: Int
    public var deviceName: String
    public var echoSentAt: UInt64
    /// The connection runs over the direct link between the devices (AWDL, the AirDrop link,
    /// D15), as the Mac sees it: its end is on awdl0. The phone's own view of its path
    /// proved unreliable. Nil from helpers before protocol 12.
    public var direct: Bool?

    public init(protocolVersion: Int = PalmpadKit.protocolVersion, deviceName: String, echoSentAt: UInt64,
                direct: Bool? = nil) {
        self.protocolVersion = protocolVersion
        self.deviceName = deviceName
        self.echoSentAt = echoSentAt
        self.direct = direct
    }
}

/// Turns envelopes into framed bytes and back.
public enum MessageCodec {
    public static func encodeFramed(_ envelope: Envelope) throws -> Data {
        try Framing.frame(JSONEncoder().encode(envelope))
    }

    public static func decode(payload: Data) throws -> Envelope {
        try JSONDecoder().decode(Envelope.self, from: payload)
    }
}
