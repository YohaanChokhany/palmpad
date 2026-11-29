import Foundation

// Now Playing and audio (design doc 5.7, D12). The phone subscribes while its Now Playing
// card is open; the helper then sends what the Mac is playing, artwork, and its audio
// state, and carries out the phone's media and audio commands.

/// Mac to phone: what the Mac is playing. Sent when it changes, and once on subscribe.
public struct NowPlaying: Codable, Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    /// The app playing it, for its icon and to bring it forward.
    public var appBundleID: String?
    public var appName: String?
    /// Seconds; nil for live streams and players that don't say.
    public var duration: Double?
    /// Seconds into the item when this was sent. The phone animates from here using `rate`,
    /// timed from when it received this (one-way latency is a few milliseconds).
    public var elapsed: Double
    /// Playback speed: 0 paused, 1 normal.
    public var rate: Double
    /// Changes when the artwork changes; matches an `ImageAsset` id. Nil when there is none
    /// (the phone shows the app's icon instead).
    public var artworkID: String?
    /// What the playing app supports, from MediaRemote's supported-commands list. The card
    /// shows previous/next when the app can change tracks (a music queue), otherwise back
    /// and forward 10 s when it can seek or skip (a video or podcast); see `usesSkipButtons`.
    public var canSeek: Bool
    public var canSkip: Bool
    public var canChangeTrack: Bool

    public init(title: String, artist: String = "", album: String = "", appBundleID: String? = nil,
                appName: String? = nil, duration: Double? = nil, elapsed: Double = 0, rate: Double = 0,
                artworkID: String? = nil, canSeek: Bool = true, canSkip: Bool = false, canChangeTrack: Bool = true) {
        self.title = title
        self.artist = artist
        self.album = album
        self.appBundleID = appBundleID
        self.appName = appName
        self.duration = duration
        self.elapsed = elapsed
        self.rate = rate
        self.artworkID = artworkID
        self.canSeek = canSeek
        self.canSkip = canSkip
        self.canChangeTrack = canChangeTrack
    }

    public var isPlaying: Bool { rate > 0 }

    /// Skip ±10 s instead of previous/next: nothing to change track to, but somewhere to jump.
    public var usesSkipButtons: Bool { !canChangeTrack && (canSeek || canSkip) }

    /// Where playback is `secondsSinceReceived` after this arrived, clamped to the duration.
    public func elapsed(after secondsSinceReceived: Double) -> Double {
        let position = elapsed + rate * max(secondsSinceReceived, 0)
        guard let duration else { return max(position, 0) }
        return min(max(position, 0), duration)
    }
}

/// Mac to phone: an image the phone caches by `id` (album artwork, an app's icon).
public struct ImageAsset: Codable, Equatable, Sendable {
    public var id: String
    /// JPEG or PNG bytes. Artwork is resized to about 300 px before sending.
    public var data: Data

    public init(id: String, data: Data) {
        self.id = id
        self.data = data
    }

    /// The id under which an app's icon is sent.
    public static func appIconID(_ bundleID: String) -> String { "app:\(bundleID)" }

    /// The id of the Mac's picture of itself (its system icon: the model, in its colour),
    /// sent once per connection for the home page. Older phones just cache it unused.
    public static let macPictureID = "mac:picture"
}

/// Phone to Mac: transport controls for whatever is playing.
public enum MediaCommand: Codable, Equatable, Sendable {
    /// Start (true) or stop (false) sending `nowPlaying`, artwork and `audio` updates.
    case subscribe(Bool)
    case togglePlayPause
    case nextTrack
    case previousTrack
    /// Jump to an absolute position, in seconds.
    case seek(to: Double)
    /// Jump by a number of seconds; negative goes back.
    case skip(by: Double)
    /// Bring the playing app to the front.
    case showApp
}

/// Mac to phone: the Mac's output volume and devices.
public struct AudioState: Codable, Equatable, Sendable {
    /// 0...1. Nil when the current device has no volume control (some HDMI and USB outputs).
    public var volume: Double?
    public var muted: Bool
    public var outputs: [AudioOutput]
    /// `AudioOutput.id` of the current default output.
    public var currentOutputID: String?

    public init(volume: Double?, muted: Bool, outputs: [AudioOutput], currentOutputID: String?) {
        self.volume = volume
        self.muted = muted
        self.outputs = outputs
        self.currentOutputID = currentOutputID
    }
}

public struct AudioOutput: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case builtIn, headphones, bluetooth, airPlay, display, usb, other
    }

    /// CoreAudio's device UID: stable across reboots, unlike the numeric device id.
    public var id: String
    public var name: String
    public var kind: Kind

    public init(id: String, name: String, kind: Kind) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

/// Phone to Mac: change the Mac's audio.
public enum AudioCommand: Codable, Equatable, Sendable {
    case setVolume(Double)
    /// Up or down by one of macOS's volume-key steps (1/16), as the iPhone's volume buttons do.
    case stepVolume(up: Bool)
    case setMuted(Bool)
    case selectOutput(id: String)
}
