import SwiftUI

// Compiled into both the app and the widget extension, like the rest of this folder. Every
// place the Mac's Now Playing is drawn reads these: the card and its pill in the app, and
// the Live Activity on the Lock Screen and in the Dynamic Island. A look decided for one of
// them goes here, so the others follow.

/// How the Mac's Now Playing looks, wherever it is drawn.
enum NowPlayingStyle {
    /// How strongly the artwork's average colour tints the player. 0.35 was too bright on
    /// the card.
    static let tintStrength = 0.2
    /// The filled part of a progress bar: the card's scrubber, its compact fill, the Live
    /// Activity's bar.
    static let progressFillOpacity = 0.75
    /// Secondary text (subtitle, times) on the Live Activity's dark background. The app
    /// uses the system's `.secondary` instead, which adapts to light and dark.
    static let activitySecondaryOpacity = 0.6
    /// The Live Activity's background with no artwork: a dark wash over the Lock Screen.
    static let activityBaseOpacity = 0.45
    /// Shown where artwork would be when there is none.
    static let placeholderSymbol = "music.note"

    /// Bars while playing, a pause sign while paused: the pill and the Dynamic Island.
    static func indicatorSymbol(playing: Bool) -> String {
        playing ? "waveform" : "pause.fill"
    }

    /// The Live Activity's background: the artwork's colour at `tintStrength` laid over the
    /// dark base, the way the card's glass lays it over its material. Worked out here because
    /// `activityBackgroundTint` takes a single colour. Colour c at opacity s laid over
    /// black at opacity b gives opacity a = s + b(1 - s) and colour c * s / a.
    static func activityBackground(tint: [Double]?) -> Color {
        let base = activityBaseOpacity
        guard let tint, tint.count == 3 else { return Color.black.opacity(base) }
        let strength = tintStrength
        let alpha = strength + base * (1 - strength)
        let scale = strength / alpha
        return Color(red: tint[0] * scale, green: tint[1] * scale, blue: tint[2] * scale).opacity(alpha)
    }

    /// 1:05 or 1:02:05, like iOS's timer texts.
    static func time(_ seconds: Double) -> String {
        let total = max(Int(seconds.rounded(.down)), 0)
        let (hours, minutes, secs) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs)
                         : String(format: "%d:%02d", minutes, secs)
    }

    /// Before the time left: a real minus sign, as iOS's own players use, not a hyphen.
    static let minus = "\u{2212}"
}

extension MediaAction {
    /// How far the skip buttons jump. The symbols below say 10, so change them with it.
    static let skipSeconds: Double = 10

    /// The transport row, left to right. Buttons that can't do anything are left out, on
    /// the card and the Live Activity alike.
    static func row(for controls: MacNowPlayingAttributes.Controls) -> [MediaAction] {
        switch controls {
        case .tracks: [.previousTrack, .playPause, .nextTrack]
        case .skip: [.skipBack, .playPause, .skipForward]
        case .none: [.playPause]
        }
    }

    func symbol(playing: Bool) -> String {
        switch self {
        case .playPause: playing ? "pause.fill" : "play.fill"
        case .previousTrack: "backward.fill"
        case .nextTrack: "forward.fill"
        case .skipBack: "gobackward.10"
        case .skipForward: "goforward.10"
        }
    }

    func label(playing: Bool) -> String {
        switch self {
        case .playPause: playing ? "Pause" : "Play"
        case .previousTrack: "Previous"
        case .nextTrack: "Next"
        case .skipBack: "Back \(Int(Self.skipSeconds)) seconds"
        case .skipForward: "Forward \(Int(Self.skipSeconds)) seconds"
        }
    }

    /// The middle button is drawn larger.
    var isMain: Bool { self == .playPause }
}
