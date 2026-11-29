import AppIntents
import Foundation

// One-tap Mac actions from outside the app (2026-11-29): Shortcuts, Siri, the Action
// button, Control Center and the Lock Screen (controls), and the Home Screen widget.
// Compiled into the app and the widget extension. iOS runs a `LiveActivityIntent` in the
// app's process (any button or control may use one, not only Live Activities), waking the
// app, which reconnects to the current Mac and sends the command. The extension's copy of
// each handler does nothing; it never runs there.

/// What a Mac action does.
enum MacQuickAction: String, AppEnum {
    case playPause, nextTrack, previousTrack, lock, displayOff, sleep

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Mac Action" }

    static var caseDisplayRepresentations: [MacQuickAction: DisplayRepresentation] {
        [
            .playPause: DisplayRepresentation(title: "Play or Pause", image: .init(systemName: "playpause.fill")),
            .nextTrack: DisplayRepresentation(title: "Next Track", image: .init(systemName: "forward.fill")),
            .previousTrack: DisplayRepresentation(title: "Previous Track", image: .init(systemName: "backward.fill")),
            .lock: DisplayRepresentation(title: "Lock", image: .init(systemName: "lock.fill")),
            .displayOff: DisplayRepresentation(title: "Turn Display Off", image: .init(systemName: "display")),
            .sleep: DisplayRepresentation(title: "Sleep", image: .init(systemName: "moon.fill")),
        ]
    }

    /// For the controls and the widget.
    var shortTitle: String {
        switch self {
        case .playPause: "Play/Pause"
        case .nextTrack: "Next"
        case .previousTrack: "Previous"
        case .lock: "Lock"
        case .displayOff: "Display Off"
        case .sleep: "Sleep"
        }
    }

    var symbol: String {
        switch self {
        case .playPause: "playpause.fill"
        case .nextTrack: "forward.fill"
        case .previousTrack: "backward.fill"
        case .lock: "lock.fill"
        case .displayOff: "display"
        case .sleep: "moon.fill"
        }
    }
}

/// Sends one action to the Mac this iPhone last used.
struct MacActionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Control Mac" }
    static var description: IntentDescription {
        IntentDescription("Plays or pauses, skips, locks, turns off the display of, or sleeps the Mac this iPhone last used.")
    }

    @Parameter(title: "Action") var action: MacQuickAction

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$action) on the Mac")
    }

    init() {}

    init(_ action: MacQuickAction) {
        self.action = action
    }

    func perform() async throws -> some IntentResult {
        try await MacActionHandler.perform(action)
        return .result()
    }
}

/// Opens the app on the current Mac's trackpad.
struct OpenTrackpadIntent: AppIntent {
    static var title: LocalizedStringResource { "Open Trackpad" }
    static var description: IntentDescription {
        IntentDescription("Opens Palmpad on the trackpad of the Mac this iPhone last used.")
    }
    static var openAppWhenRun: Bool { true }

    func perform() async throws -> some IntentResult {
        await MacActionHandler.openTrackpad()
        return .result()
    }
}

/// Why an action didn't reach the Mac, as Shortcuts and Siri show it.
enum MacActionError: Error, CustomLocalizedStringResourceConvertible {
    case noMac
    case unreachable(String)
    /// The Mac, and the other iPhone using it (one at a time).
    case inUse(String, String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noMac: "Pair a Mac in Palmpad first."
        case .unreachable(let name): "Couldn't reach \(name). Is it awake, with the helper running, and nearby?"
        case .inUse(let mac, let other): "\(mac) is in use by \(other). Open Palmpad to use it here instead."
        }
    }
}

/// What the widget shows: the current Mac's name, written by the app to the App Group.
enum SharedMacName {
    private static let key = "currentMacName"

    private static var defaults: UserDefaults? {
        (Bundle.main.object(forInfoDictionaryKey: "PalmpadAppGroup") as? String).flatMap(UserDefaults.init(suiteName:))
    }

    static var value: String? { defaults?.string(forKey: key) }

    static func set(_ name: String?) {
        defaults?.set(name, forKey: key)
    }
}
