import ActivityKit
import PalmpadKit
import UIKit

/// Shows the Mac's Now Playing as a Live Activity while the card is open (design doc 5.7).
///
/// Replaced the silent-audio Lock Screen player: owning the iPhone's Now
/// Playing needs a non-mixable audio session, and that made AirPods switch to the phone and
/// pause the Mac. A Live Activity needs no audio at all.
///
/// The catch: iOS suspends the app soon after the phone locks, so changes made on the Mac
/// only reach the activity when the app next runs (a button tap wakes it, as does opening
/// the app). Keeping the app awake with mixable silence was tried and dropped:
/// the app stayed awake and sent every update, but iOS refuses Live Activity updates from an
/// app that is in the background only for audio (liveactivitiesd: "only playing background
/// media so is forbidden to update activity"), even inside a background task. Push updates
/// would work but need a paid developer account.
///
/// `@MainActor` keeps every use on the main thread, where `Session` lives.
@MainActor
final class NowPlayingActivity {
    static let shared = NowPlayingActivity()

    private var activity: Activity<MacNowPlayingAttributes>?
    private var lastState: MacNowPlayingAttributes.ContentState?
    private var stateTask: Task<Void, Never>?
    /// Set when the user swipes the activity away; it stays away until the card or the
    /// setting is turned off and on again.
    private var dismissedByUser = false
    /// The image last written, by identity: a redrawn app icon arrives under the same id.
    private var artworkImage: UIImage?
    private var artworkFile: String?
    private var artworkTint: [Double]?
    private var pending: (playing: Bool, until: Date)?
    private static let pendingTimeout: TimeInterval = 3

    /// Starts or ends the activity to match the settings and playback; called on every Now
    /// Playing change too. iOS lets an app start a Live Activity only in the foreground.
    ///
    /// Shown while the card is open (it says "Not Playing" when idle), and with the card
    /// closed from the moment something plays until nothing is loaded on the Mac. A pause
    /// keeps it, so playback can be resumed from the Lock Screen.
    func sync() {
        let settings = AppSettings.shared
        let session = Session.shared
        let item = session.nowPlaying
        let media = item?.isPlaying == true || (activity != nil && item != nil)
        let wanted = settings.nowPlayingOnLockScreen && session.currentMac != nil
            && (settings.showNowPlaying || media)
        guard wanted else {
            dismissedByUser = false
            end()
            return
        }
        if activity == nil, !dismissedByUser { start() }
        Task { await refresh() }
    }

    /// Called whenever Now Playing or artwork changes. `playingOverride` shows a tapped
    /// play/pause at once and holds it until the Mac agrees or `pendingTimeout` passes;
    /// otherwise a report sent before the command took effect flips the button back and
    /// forth.
    func refresh(playingOverride: Bool? = nil) async {
        guard let activity else { return }
        if let playingOverride { pending = (playingOverride, Date().addingTimeInterval(Self.pendingTimeout)) }
        var state = makeState()
        if let held = pending {
            if state.isPlaying == held.playing || Date() > held.until {
                pending = nil
            } else {
                state.elapsed = Session.shared.currentElapsed
                state.positionDate = Date()
                state.isPlaying = held.playing
            }
        }
        guard state != lastState else { return }
        lastState = state
        await activity.update(ActivityContent(state: state, staleDate: nil))
    }

    // MARK: Lifecycle

    private func start() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // One left over from before the app was last closed: take it over.
        let existing = Activity<MacNowPlayingAttributes>.activities
        if let first = existing.first {
            for extra in existing.dropFirst() { Task { await extra.end(nil, dismissalPolicy: .immediate) } }
            adopt(first)
            return
        }
        let attributes = MacNowPlayingAttributes(macName: Session.shared.currentMac?.displayName ?? "Mac")
        let state = makeState()
        do {
            let activity = try Activity.request(attributes: attributes,
                                                content: ActivityContent(state: state, staleDate: nil))
            lastState = state
            adopt(activity)
        } catch {
            NSLog("Live Activity: \(error)")
        }
    }

    private func adopt(_ activity: Activity<MacNowPlayingAttributes>) {
        self.activity = activity
        stateTask?.cancel()
        // `for await` runs once per state change, for as long as the activity exists.
        stateTask = Task { [weak self] in
            for await state in activity.activityStateUpdates {
                guard let self, self.activity?.id == activity.id else { return }
                if state == .dismissed || state == .ended {
                    // Dismissed is a swipe on the Lock Screen; ended is iOS's 8-hour limit.
                    if state == .dismissed { self.dismissedByUser = true }
                    self.activity = nil
                    self.lastState = nil
                }
            }
        }
    }

    private func end() {
        stateTask?.cancel()
        stateTask = nil
        lastState = nil
        let activities = Activity<MacNowPlayingAttributes>.activities
        activity = nil
        for activity in activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    // MARK: State

    private func makeState() -> MacNowPlayingAttributes.ContentState {
        let session = Session.shared
        guard let item = session.nowPlaying else {
            return .init(title: session.hasNowPlayingReport ? Session.notPlaying : "Palmpad",
                         subtitle: session.currentMac?.displayName ?? "", isPlaying: false, elapsed: 0,
                         positionDate: Date(), duration: nil, controls: .none, artworkFile: nil, tint: nil)
        }
        updateArtwork(for: item)
        // The card's own rules (Style.swift), so the two always agree.
        return .init(title: item.title,
                     subtitle: item.subtitle,
                     isPlaying: item.isPlaying,
                     // Anchored to when the Mac sent it, so repeat refreshes give equal states.
                     elapsed: item.elapsed, positionDate: session.nowPlayingReceivedAt,
                     duration: item.duration, controls: item.controls,
                     artworkFile: artworkFile, tint: artworkTint)
    }

    /// Writes the current artwork (or the app's icon) to the shared folder when it changes.
    private func updateArtwork(for item: NowPlaying) {
        let session = Session.shared
        let image = item.artworkID.flatMap { session.mediaImages[$0] }
            ?? item.appBundleID.flatMap { session.mediaImages[ImageAsset.appIconID($0)] }
        guard image !== artworkImage else { return }
        artworkImage = image
        guard let image, let folder = SharedArtwork.folder else {
            artworkFile = nil
            artworkTint = nil
            return
        }
        // A new name each time, so the extension can't show a cached old image.
        let file = "artwork-\(UUID().uuidString).jpg"
        do {
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Live Activities refuse large images and draw a grey placeholder instead. The
            // renderer used the screen's 3x scale, so "160" was 480 px: the expanded island
            // took it but the compact one showed grey. Sizes are now in pixels:
            // 160 px for the 44 to 48 pt tiles, and a 72 px copy for the 24 pt compact and
            // minimal ones (`SharedArtwork.smallFile`).
            for (name, pixels) in [(file, 160.0), (SharedArtwork.smallFile(for: file), 72.0)] {
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let size = CGSize(width: pixels, height: pixels)
                let scaled = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    image.draw(in: CGRect(origin: .zero, size: size))
                }
                guard let data = scaled.jpegData(compressionQuality: 0.8) else { return }
                try data.write(to: folder.appendingPathComponent(name))
            }
            artworkFile = file
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            if let average = image.averageColor, average.getRed(&red, green: &green, blue: &blue, alpha: nil) {
                artworkTint = [red, green, blue].map(Double.init)
            } else {
                artworkTint = nil
            }
        } catch {
            NSLog("Live Activity artwork: \(error)")
            artworkFile = nil
        }
    }
}

/// Runs the Live Activity's buttons (`MediaControlIntent`). iOS wakes the app for these even
/// when it was suspended, so the connection to the Mac may need to come back first.
enum MediaIntentHandler {
    @MainActor
    static func perform(_ action: MediaAction) async {
        let session = Session.shared
        let activity = NowPlayingActivity.shared
        let before = session.nowPlaying
        let predicted = session.currentElapsed
        let wantPlaying = !(before?.isPlaying ?? false)
        if action == .playPause { await activity.refresh(playingOverride: wantPlaying) }

        guard await session.ensureConnected() else {
            await activity.refresh()
            return
        }
        let sentAt = Date()
        session.sendMedia(action.command)

        // Wait for the Mac to report the result, so the activity shows it before iOS
        // suspends the app again. A report from before the command took effect (the
        // snapshot sent on reconnect) doesn't count.
        _ = await poll(timeout: 2) {
            guard session.nowPlayingReceivedAt > sentAt, let now = session.nowPlaying else { return false }
            switch action {
            case .playPause:
                return now.isPlaying == wantPlaying
            case .previousTrack, .nextTrack:
                return now.title != before?.title || abs(session.currentElapsed - predicted) > 3
            case .skipBack, .skipForward:
                return abs(session.currentElapsed - predicted) > 5
            }
        }
        await activity.refresh()
    }
}

/// Checks `condition` every 50 ms until it holds or `timeout` seconds pass.
@MainActor
func poll(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return condition()
}
