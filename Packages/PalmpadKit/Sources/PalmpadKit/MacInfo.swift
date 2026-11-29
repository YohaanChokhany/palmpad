/// Mac to phone: what the phone's home page and Mac detail page show (protocol 11, D14).
/// Sent after the first hello and whenever it changes. Fields added later should be
/// optional, so an older message still decodes.
public struct MacInfo: Codable, Equatable, Sendable {
    /// Marketing name when the Mac has one ("MacBook Air (M2, 2022)"), else the identifier.
    public var model: String
    /// "Mac14,2".
    public var modelIdentifier: String
    /// "macOS 27.2 (27C55)".
    public var systemVersion: String
    /// The helper's "version (build)".
    public var helperVersion: String
    /// Nil on a Mac without a battery.
    public var battery: Battery?
    /// What the helper needs from macOS, in the order to show them.
    public var permissions: [Permission]

    public init(model: String, modelIdentifier: String, systemVersion: String, helperVersion: String,
                battery: Battery?, permissions: [Permission]) {
        self.model = model
        self.modelIdentifier = modelIdentifier
        self.systemVersion = systemVersion
        self.helperVersion = helperVersion
        self.battery = battery
        self.permissions = permissions
    }

    public struct Battery: Codable, Equatable, Sendable {
        /// 0...1.
        public var level: Double
        public var charging: Bool
        public var pluggedIn: Bool

        public init(level: Double, charging: Bool, pluggedIn: Bool) {
            self.level = level
            self.charging = charging
            self.pluggedIn = pluggedIn
        }
    }

    /// One thing the helper needs, worded by the helper so the phone only displays it.
    public struct Permission: Codable, Equatable, Sendable, Identifiable {
        public var name: String
        public var state: State
        /// What it's for, or how to fix it when it isn't granted.
        public var detail: String

        public var id: String { name }

        public init(name: String, state: State, detail: String) {
            self.name = name
            self.state = state
            self.detail = detail
        }

        public enum State: String, Codable, Sendable {
            case granted, denied
            /// macOS hasn't asked yet, or the helper can't tell right now.
            case unknown
        }
    }
}
