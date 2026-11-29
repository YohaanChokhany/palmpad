import Foundation
import PalmpadKit
import Observation

/// User-tunable settings (design doc 5.6). Stored in UserDefaults; every change saves
/// immediately and takes effect on the next touch, with no reconnect. To add one: a property,
/// a `Key` and a `Defaults` entry, then a line in `init` and `resetToDefaults`.
///
/// One shared instance (`AppSettings.shared`) because these are app-wide preferences read
/// by the trackpad, the keyboard and the views alike.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    enum ModifierMode: String, CaseIterable, Identifiable {
        case sticky, oneKey
        var id: String { rawValue }
        var label: String {
            switch self {
            case .sticky: "Stay on until tapped again"
            case .oneKey: "Apply to one key or click"
            }
        }
    }

    /// What the trackpad looks like (2026-11-28). Independent of how it reacts.
    enum SurfaceAppearance: String, CaseIterable, Identifiable {
        case plain, silk, contours, aurora
        var id: String { rawValue }
        var label: String {
            switch self {
            case .plain: "Plain"
            case .silk: "Silk"
            case .contours: "Contours"
            case .aurora: "Aurora"
            }
        }
        /// The gel shader's `texture` argument (3: none).
        var shaderIndex: Int {
            switch self {
            case .silk: 0
            case .contours: 1
            case .aurora: 2
            case .plain: 3
            }
        }
    }

    /// How the trackpad reacts to the fingers (2026-11-28), over any appearance. The raw
    /// values are the old "surface style" ones, so the choice carries over.
    enum SurfaceInteraction: String, CaseIterable, Identifiable {
        case none = "plain"
        case glass, gel, cushion, gelCushion
        var id: String { rawValue }
        var label: String {
            switch self {
            case .none: "None"
            case .glass: "Liquid Glass"
            case .gel: "Gel"
            case .cushion: "Cushion"
            case .gelCushion: "Gel and Cushion"
            }
        }
        var gel: Bool { self == .gel || self == .gelCushion }
        var cushion: Bool { self == .cushion || self == .gelCushion }
    }

    /// Decided on the phone, never read from the Mac (2026-11-28): the helper used to follow
    /// the Mac's "Natural scrolling" setting, and vertical scrolling flipped between builds.
    /// The raw values are the old ones, so "Same as Mac" carries over as Natural.
    enum ScrollDirection: String, CaseIterable, Identifiable {
        case natural = "followMac"
        case classic = "reversed"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .natural: "Natural"
            case .classic: "Classic"
            }
        }
    }

    // Pointer
    var pointerSpeed: Double { didSet { save(pointerSpeed, .pointerSpeed) } }
    /// 0 = constant speed, 1 = full acceleration curve.
    var pointerAcceleration: Double { didSet { save(pointerAcceleration, .pointerAcceleration) } }
    // Scrolling
    var scrollSpeed: Double { didSet { save(scrollSpeed, .scrollSpeed) } }
    /// 0 = scroll distance proportional to finger travel, 1 = Mac-style acceleration.
    var scrollAcceleration: Double { didSet { save(scrollAcceleration, .scrollAcceleration) } }
    var scrollDirection: ScrollDirection { didSet { save(scrollDirection.rawValue, .scrollDirection) } }
    var momentumScrolling: Bool { didSet { save(momentumScrolling, .momentumScrolling) } }
    /// Sideways scrolling's own direction (2026-11-29); `scrollDirection` is vertical's.
    var horizontalScrollDirection: ScrollDirection {
        didSet { save(horizontalScrollDirection.rawValue, .horizontalScrollDirection) }
    }
    // Gestures
    var twoFingerRightClick: Bool { didSet { save(twoFingerRightClick, .twoFingerRightClick) } }
    var doubleTapDrag: Bool { didSet { save(doubleTapDrag, .doubleTapDrag) } }
    var threeFingerDrag: Bool { didSet { save(threeFingerDrag, .threeFingerDrag) } }
    /// Seconds the finger left behind after a two-finger gesture is ignored before it moves the
    /// cursor. Two fingers lift at most 17 ms apart in the recordings; 40 ms covers that with
    /// about 2x margin (0.1 s felt too long).
    var handoverDelay: Double { didSet { save(handoverDelay, .handoverDelay) } }
    var fourFingerSwipes: Bool { didSet { save(fourFingerSwipes, .fourFingerSwipes) } }
    var pinchZoom: Bool { didSet { save(pinchZoom, .pinchZoom) } }
    /// Two-finger double-tap. Makes a two-finger right-click wait for a possible second tap, as
    /// it does on a Mac with Smart zoom on. Off by default: even a 0.2 s wait made right-click
    /// feel slow.
    var smartZoom: Bool { didSet { save(smartZoom, .smartZoom) } }
    // Keyboard
    var modifierMode: ModifierMode { didSet { save(modifierMode.rawValue, .modifierMode) } }
    // Feedback and display
    var haptics: Bool { didSet { save(haptics, .haptics) } }
    var keepScreenAwake: Bool { didSet { save(keepScreenAwake, .keepScreenAwake) } }
    var showPing: Bool { didSet { save(showPing, .showPing) } }
    var surfaceAppearance: SurfaceAppearance { didSet { save(surfaceAppearance.rawValue, .surfaceAppearance) } }
    var surfaceInteraction: SurfaceInteraction { didSet { save(surfaceInteraction.rawValue, .surfaceInteraction) } }
    // Now Playing (design doc 5.7)
    /// Whether the Now Playing card is open; remembered between launches, and left alone by
    /// Reset to Defaults.
    var showNowPlaying: Bool { didSet { save(showNowPlaying, .showNowPlaying) } }
    var nowPlayingOnLockScreen: Bool { didSet { save(nowPlayingOnLockScreen, .nowPlayingOnLockScreen) } }
    var volumeButtonsControlMac: Bool { didSet { save(volumeButtonsControlMac, .volumeButtonsControlMac) } }

    /// Where each setting is stored (prefixed with "settings."). A changed meaning gets a new
    /// key, so values saved under the old one are dropped rather than misread.
    private enum Key: String {
        case pointerSpeed, pointerAcceleration
        case scrollSpeed = "scrollSpeed2"         // scroll gain cut to about a third
        case scrollAcceleration, scrollDirection, momentumScrolling, horizontalScrollDirection
        case twoFingerRightClick, doubleTapDrag, threeFingerDrag
        case handoverDelay = "handoverDelay3"
        case fourFingerSwipes, pinchZoom
        case smartZoom = "smartZoom2"             // the first build stored "on"
        case modifierMode, haptics, keepScreenAwake
        case showPing = "showPing2"               // now off by default (distracting)
        case showNowPlaying, nowPlayingOnLockScreen, volumeButtonsControlMac
        case surfaceInteraction = "surfaceStyle"
        case surfaceAppearance
        /// Before appearance and interaction were split: the gel's pattern.
        case surfaceTexture
    }

    /// Every default, used both for a fresh install and for Reset to Defaults.
    private enum Defaults {
        static let pointerSpeed: Double = 1.0
        static let pointerAcceleration: Double = 1.0
        static let scrollSpeed: Double = 1.0
        static let scrollAcceleration: Double = 1.0
        static let scrollDirection: AppSettings.ScrollDirection = .natural
        static let momentumScrolling: Bool = true
        static let horizontalScrollDirection: AppSettings.ScrollDirection = .natural
        static let twoFingerRightClick: Bool = true
        static let doubleTapDrag: Bool = true
        static let threeFingerDrag: Bool = true
        static let handoverDelay: Double = 0.04
        static let fourFingerSwipes: Bool = true
        static let pinchZoom: Bool = true
        static let smartZoom: Bool = false
        static let modifierMode: AppSettings.ModifierMode = .sticky
        static let haptics: Bool = true
        static let keepScreenAwake: Bool = true
        static let showPing: Bool = false
        static let surfaceAppearance: SurfaceAppearance = .contours
        static let surfaceInteraction: SurfaceInteraction = .gelCushion
        static let showNowPlaying: Bool = false
        static let nowPlayingOnLockScreen: Bool = true
        static let volumeButtonsControlMac: Bool = true
    }

    private init() {
        pointerSpeed = Self.load(.pointerSpeed, Defaults.pointerSpeed)
        pointerAcceleration = Self.load(.pointerAcceleration, Defaults.pointerAcceleration)
        scrollSpeed = Self.load(.scrollSpeed, Defaults.scrollSpeed)
        scrollAcceleration = Self.load(.scrollAcceleration, Defaults.scrollAcceleration)
        scrollDirection = Self.loadOption(.scrollDirection, Defaults.scrollDirection)
        momentumScrolling = Self.load(.momentumScrolling, Defaults.momentumScrolling)
        horizontalScrollDirection = Self.loadOption(.horizontalScrollDirection, Defaults.horizontalScrollDirection)
        twoFingerRightClick = Self.load(.twoFingerRightClick, Defaults.twoFingerRightClick)
        doubleTapDrag = Self.load(.doubleTapDrag, Defaults.doubleTapDrag)
        threeFingerDrag = Self.load(.threeFingerDrag, Defaults.threeFingerDrag)
        handoverDelay = Self.load(.handoverDelay, Defaults.handoverDelay)
        fourFingerSwipes = Self.load(.fourFingerSwipes, Defaults.fourFingerSwipes)
        pinchZoom = Self.load(.pinchZoom, Defaults.pinchZoom)
        smartZoom = Self.load(.smartZoom, Defaults.smartZoom)
        modifierMode = Self.loadOption(.modifierMode, Defaults.modifierMode)
        haptics = Self.load(.haptics, Defaults.haptics)
        keepScreenAwake = Self.load(.keepScreenAwake, Defaults.keepScreenAwake)
        showPing = Self.load(.showPing, Defaults.showPing)
        surfaceInteraction = Self.loadOption(.surfaceInteraction, Defaults.surfaceInteraction)
        // First run after the split: the old gel pattern becomes the appearance.
        surfaceAppearance = Self.loadOption(.surfaceAppearance,
                                            Self.loadOption(.surfaceTexture, Defaults.surfaceAppearance))
        showNowPlaying = Self.load(.showNowPlaying, Defaults.showNowPlaying)
        nowPlayingOnLockScreen = Self.load(.nowPlayingOnLockScreen, Defaults.nowPlayingOnLockScreen)
        volumeButtonsControlMac = Self.load(.volumeButtonsControlMac, Defaults.volumeButtonsControlMac)
    }

    func resetToDefaults() {
        pointerSpeed = Defaults.pointerSpeed
        pointerAcceleration = Defaults.pointerAcceleration
        scrollSpeed = Defaults.scrollSpeed
        scrollAcceleration = Defaults.scrollAcceleration
        scrollDirection = Defaults.scrollDirection
        momentumScrolling = Defaults.momentumScrolling
        horizontalScrollDirection = Defaults.horizontalScrollDirection
        twoFingerRightClick = Defaults.twoFingerRightClick
        doubleTapDrag = Defaults.doubleTapDrag
        threeFingerDrag = Defaults.threeFingerDrag
        handoverDelay = Defaults.handoverDelay
        fourFingerSwipes = Defaults.fourFingerSwipes
        pinchZoom = Defaults.pinchZoom
        smartZoom = Defaults.smartZoom
        modifierMode = Defaults.modifierMode
        haptics = Defaults.haptics
        keepScreenAwake = Defaults.keepScreenAwake
        showPing = Defaults.showPing
        surfaceAppearance = Defaults.surfaceAppearance
        surfaceInteraction = Defaults.surfaceInteraction
        nowPlayingOnLockScreen = Defaults.nowPlayingOnLockScreen
        volumeButtonsControlMac = Defaults.volumeButtonsControlMac
    }

    private static let prefix = "settings."

    private static func load<Value>(_ key: Key, _ fallback: Value) -> Value {
        UserDefaults.standard.object(forKey: prefix + key.rawValue) as? Value ?? fallback
    }

    private static func loadOption<Option: RawRepresentable>(_ key: Key, _ fallback: Option) -> Option where Option.RawValue == String {
        UserDefaults.standard.string(forKey: prefix + key.rawValue).flatMap(Option.init) ?? fallback
    }

    private func save(_ value: Any, _ key: Key) {
        UserDefaults.standard.set(value, forKey: Self.prefix + key.rawValue)
    }
}

extension AppSettings {
    /// The scroll engine's configuration from the Scrolling settings.
    var scrollConfig: ScrollConfig {
        var config = ScrollConfig()
        config.speed = scrollSpeed
        config.acceleration = scrollAcceleration
        config.reversed = scrollDirection == .classic
        config.momentum = momentumScrolling
        // The engine reverses both axes for Classic, then sideways again when the two differ.
        config.reversedHorizontal = horizontalScrollDirection != scrollDirection
        return config
    }
}
