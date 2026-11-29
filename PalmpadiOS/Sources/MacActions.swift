import AppIntents
import PalmpadKit

/// Runs `MacActionIntent` and `OpenTrackpadIntent` in the app (2026-11-29). iOS wakes the
/// app for them, often suspended, so the connection to the Mac may need to come back first.
enum MacActionHandler {
    @MainActor
    static func perform(_ action: MacQuickAction) async throws {
        let session = Session.shared
        guard let mac = session.currentMac else { throw MacActionError.noMac }
        guard await session.ensureConnected() else {
            if session.paused == .inUse { throw MacActionError.inUse(mac.displayName, session.otherPhone ?? "another iPhone") }
            throw MacActionError.unreachable(mac.displayName)
        }
        switch action {
        case .playPause: session.sendMedia(.togglePlayPause)
        case .nextTrack: session.sendMedia(.nextTrack)
        case .previousTrack: session.sendMedia(.previousTrack)
        case .lock: session.sendMac(.lock)
        case .displayOff: session.sendMac(.displayOff)
        case .sleep: session.sendMac(.sleep)
        }
        // Before iOS suspends the app again, make sure the command got there: the Mac answers
        // messages in order, so a heartbeat answered after it means it arrived.
        guard await session.confirmDelivery() else { throw MacActionError.unreachable(mac.displayName) }
    }

    @MainActor
    static func openTrackpad() async {
        Session.shared.showTrackpad()
    }
}

/// Siri phrases and the Shortcuts app's ready-made actions. (Only in the app target.)
///
/// Siri takes "pause" and "play" at the start of a request as its own media command for the
/// iPhone ("Nothing is playing"), so those lead with the app's name instead.
struct PalmpadShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenTrackpadIntent(),
                    phrases: ["Open the trackpad in \(.applicationName)", "Open \(.applicationName)"],
                    shortTitle: "Open Trackpad", systemImageName: "rectangle.and.hand.point.up.left")
        AppShortcut(intent: MacActionIntent(.playPause),
                    phrases: ["\(.applicationName) play pause", "\(.applicationName) pause", "\(.applicationName) play",
                              "Toggle playback on my Mac with \(.applicationName)"],
                    shortTitle: "Play/Pause Mac", systemImageName: "playpause.fill")
        AppShortcut(intent: MacActionIntent(.nextTrack),
                    phrases: ["\(.applicationName) next track", "Skip the song on my Mac with \(.applicationName)"],
                    shortTitle: "Next Track on Mac", systemImageName: "forward.fill")
        AppShortcut(intent: MacActionIntent(.lock),
                    phrases: ["Lock my Mac with \(.applicationName)", "\(.applicationName) lock"],
                    shortTitle: "Lock Mac", systemImageName: "lock.fill")
        AppShortcut(intent: MacActionIntent(.displayOff),
                    phrases: ["Turn off my Mac's display with \(.applicationName)", "\(.applicationName) display off"],
                    shortTitle: "Mac Display Off", systemImageName: "display")
        AppShortcut(intent: MacActionIntent(.sleep),
                    phrases: ["Put my Mac to sleep with \(.applicationName)", "\(.applicationName) sleep"],
                    shortTitle: "Sleep Mac", systemImageName: "moon.fill")
    }
}
