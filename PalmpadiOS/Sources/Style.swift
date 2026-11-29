import PalmpadKit
import SwiftUI
import UIKit

/// Values the app's screens share, so a decision made for one screen reaches the others.
/// The Now Playing look shared with the Live Activity is in `NowPlayingStyle`.
enum Style {
    /// Controls that can't be used right now (nothing loaded, the Mac not reporting).
    static let unavailableOpacity = 0.45

    /// Things that grow out of the top bar: the Now Playing card out of its pill, the control
    /// panel out of its button. Low bounce; more read as choppy.
    static let morphSpring = Animation.spring(duration: 0.45, bounce: 0.12)

    /// The contents of something morphing open: in once the glass has mostly opened, out
    /// first when it closes.
    static func contentFade(open: Bool) -> Animation {
        open ? .easeIn(duration: 0.2).delay(0.15) : .easeOut(duration: 0.1)
    }

    /// The Now Playing card switching between full and compact, and the space it takes.
    static let resize = Animation.smooth(duration: 0.35)

    /// Sliders that drive the Mac send at most 20 updates a second: smooth on the Mac, light
    /// on the connection.
    static let sliderSendInterval: TimeInterval = 0.05
    /// How long a slider keeps the finger's value after release, so it doesn't jump back
    /// before the Mac's report of the new level arrives.
    static let sliderReleaseHold: TimeInterval = 0.5

    /// The direct link (D15). SF Symbols has no "airdrop" (the name draws nothing); this dot
    /// with waves fanning out is the closest to AirDrop's own icon.
    static let airDropSymbol = "dot.radiowaves.up.forward"
}

/// The connection at a glance: green while the Mac replies, orange when it doesn't, and
/// the AirDrop symbol instead of the dot while it runs over the direct link (D15). The bar
/// and the control panel both show it.
struct ConnectionDot: View {
    var responsive: Bool
    var direct = false
    var size: CGFloat = 8

    var body: some View {
        if direct {
            Image(systemName: Style.airDropSymbol)
                .font(.system(size: size * 1.75, weight: .semibold))
                .foregroundStyle(responsive ? Color.accentColor : Color.orange)
                .accessibilityLabel("Connected over AirDrop")
        } else {
            Circle()
                .fill(responsive ? Color.green : Color.orange)
                .frame(width: size, height: size)
        }
    }
}

/// Settings, for joining the Mac's network from the direct link (D17). iOS 26 lets an app
/// link only to app settings pages: `prefs:root=WIFI` and `settings-navigation://` do
/// nothing from an app, and every `App-prefs:<key>` (WIFI, BLUETOOTH) lands on the Apps
/// list. Bare `App-prefs:` opens Settings' main page, where Wi-Fi is the second row (tested
/// on the phone 2026-11-28). A private link: fine for a sideloaded app, not the App Store.
enum WiFiSettings {
    static func open(failed: @escaping () -> Void) {
        guard let url = URL(string: "App-prefs:") else { return failed() }
        UIApplication.shared.open(url) { opened in
            if !opened { failed() }
        }
    }
}

/// A sheet's page: its own navigation bar, with a close button.
struct SheetPage<Content: View>: View {
    var close: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        NavigationStack {
            content.toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(role: .close, action: close) }
            }
        }
    }
}

extension PairedMac {
    /// The SF Symbol for its kind of Mac, from the model it last reported.
    var symbol: String {
        let model = info?.model ?? ""
        if model.hasPrefix("iMac") { return "desktopcomputer" }
        if model.hasPrefix("Mac mini") { return "macmini" }
        if model.hasPrefix("Mac Studio") { return "macstudio" }
        if model.hasPrefix("Mac Pro") { return "macpro.gen3" }
        return "laptopcomputer"
    }
}

/// A Mac as the app draws it: the picture its helper sent (its model, in its colour), or
/// until one has arrived, the SF Symbol for its kind. Fills the frame it's given.
struct MacImage: View {
    var mac: PairedMac?
    var session: Session

    var body: some View {
        if let mac, let picture = session.pictures[mac.id] {
            Image(uiImage: picture)
                .resizable()
                .scaledToFit()
                .accessibilityHidden(true)
        } else {
            Image(systemName: mac?.symbol ?? "laptopcomputer")
                .resizable()
                .scaledToFit()
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .padding(4)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// The grouped panels of the pairing screen and the home page.
    func groupedCard(corner: CGFloat = 24) -> some View {
        background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: corner, style: .continuous))
    }

    /// "Forget this Mac?", wherever it's offered.
    func forgetMacConfirmation(isPresented: Binding<Bool>, name: String, forget: @escaping () -> Void) -> some View {
        confirmationDialog("Forget \(name)?", isPresented: isPresented, titleVisibility: .visible) {
            Button("Forget Mac", role: .destructive, action: forget)
        } message: {
            Text("To connect again, pair from the Palmpad menu on your Mac.")
        }
    }
}

// MARK: - Now Playing rules

// What to show, worked out once for the card, the pill and the Live Activity. (The widget
// extension can't see `NowPlaying`, so the app puts the results in the activity's state.)

extension NowPlaying {
    /// "Artist — Album", or the app's name when neither is known; everywhere.
    var subtitle: String {
        let parts = [artist, album].filter { !$0.isEmpty }
        return parts.isEmpty ? (appName ?? "") : parts.joined(separator: " — ")
    }

    /// Previous and next for a queue, back and forward for a video or podcast, play and
    /// pause alone when it can do neither.
    var controls: MacNowPlayingAttributes.Controls {
        canChangeTrack ? .tracks : (usesSkipButtons ? .skip : .none)
    }
}

extension Session {
    /// The title the card and the pill show: blank until the Mac's first report.
    var nowPlayingTitle: String {
        nowPlaying?.title ?? (hasNowPlayingReport ? Self.notPlaying : " ")
    }

    static let notPlaying = "Not Playing"
}

extension MediaAction {
    var command: MediaCommand {
        switch self {
        case .playPause: .togglePlayPause
        case .previousTrack: .previousTrack
        case .nextTrack: .nextTrack
        case .skipBack: .skip(by: -Self.skipSeconds)
        case .skipForward: .skip(by: Self.skipSeconds)
        }
    }
}

// MARK: - Haptics and images

/// The app's haptics, all behind the Haptics setting.
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)

    /// A tap, a click, a slider grabbed.
    static func tap() {
        guard AppSettings.shared.haptics else { return }
        light.impactOccurred()
    }

    /// A drag picked up on the trackpad.
    static func drag() {
        guard AppSettings.shared.haptics else { return }
        medium.impactOccurred()
    }

    /// Readies the engine when a tap is likely, so the first one isn't late.
    static func prepare() { light.prepare() }
}

extension UIImage {
    /// The image's average colour, by drawing it into a single pixel.
    var averageColor: UIColor? {
        guard let cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                       blue: CGFloat(pixel[2]) / 255, alpha: 1)
    }
}
