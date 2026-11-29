import ActivityKit
import AppIntents
import Foundation

// Compiled into both the app and the widget extension (design doc 5.7). The extension draws
// the Live Activity; the app starts and updates it and runs its buttons.

/// The Mac's Now Playing as a Live Activity on the Lock Screen and in the Dynamic Island.
///
/// `ActivityAttributes` splits the data in two: the struct's own properties are fixed for the
/// activity's life, and `ContentState` is what each update replaces.
struct MacNowPlayingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var subtitle: String
        var isPlaying: Bool
        /// Seconds into the item at `positionDate`.
        var elapsed: Double
        var positionDate: Date
        /// Nil for live streams: no progress bar.
        var duration: Double?
        var controls: Controls
        /// A file in the shared App Group folder (see `SharedArtwork`); the state itself is
        /// limited to 4 KB, too small for an image.
        var artworkFile: String?
        /// The artwork's average colour as RGB in 0...1, to tint the background like the card.
        var tint: [Double]?

        /// When playback was at 0 s, so iOS can run the progress bar on its own from here.
        var startDate: Date { positionDate.addingTimeInterval(-elapsed) }
    }

    /// Previous/next for a queue, back/forward 10 s for a video, as on the card.
    enum Controls: String, Codable, Hashable {
        case tracks, skip, none
    }

    var macName: String
}

/// A Live Activity button. iOS runs `LiveActivityIntent`s in the app's own process, waking
/// it in the background if needed, so `perform` can use the app's connection to the Mac.
struct MediaControlIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Control the Mac's playback" }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Action") var action: MediaAction

    init() {}

    init(_ action: MediaAction) {
        self.action = action
    }

    func perform() async throws -> some IntentResult {
        // Defined differently in each target: the app's sends the command, the extension's
        // does nothing (it never runs there).
        await MediaIntentHandler.perform(action)
        return .result()
    }
}

/// `AppEnum` lets an intent take one of these as a parameter.
enum MediaAction: String, AppEnum {
    case playPause, previousTrack, nextTrack, skipBack, skipForward

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Media action" }
    static var caseDisplayRepresentations: [MediaAction: DisplayRepresentation] {
        [.playPause: "Play or pause", .previousTrack: "Previous", .nextTrack: "Next",
         .skipBack: "Back 10 seconds", .skipForward: "Forward 10 seconds"]
    }
}

/// The App Group folder both targets can read; the app writes artwork there.
enum SharedArtwork {
    static var folder: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "PalmpadAppGroup") as? String else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("Artwork", isDirectory: true)
    }

    static func url(for file: String) -> URL? {
        folder?.appendingPathComponent(file)
    }

    /// The small copy written beside each artwork file, for the Dynamic Island's 24 pt spots.
    static func smallFile(for file: String) -> String {
        (file as NSString).deletingPathExtension + "-small.jpg"
    }
}
