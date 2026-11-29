import PalmpadKit
import SwiftUI
import UIKit

/// The Mac's Now Playing card's contents, modelled on the iOS Lock Screen and Notification
/// Center player (design doc 5.7): titles, a scrubber, transport controls, volume.
/// `compact` (while the keyboard is up) folds it to one row: titles and the transport
/// buttons. Its position shows as a lighter fill across the whole card, drawn by
/// `NowPlayingMorph` (no separate progress line).
///
/// The glass and the artwork belong to `NowPlayingMorph`, which is also the bar's pill: the
/// card leaves a space where the artwork goes.
struct NowPlayingCard: View {
    var session: Session
    var compact = false
    /// Tapping the titles: switch between the full and compact card.
    var onToggleSize: () -> Void = {}
    /// Set by `NowPlayingMorph`, which draws the title itself (so it can squeeze into the
    /// pill's waveform): the card leaves the title's space empty and reports where it is.
    var onTitleFrame: ((CGRect) -> Void)?
    private var settings = AppSettings.shared

    @State private var scrubbing: Double?        // position while the finger is on the scrubber
    @State private var volumeDrag: Double?       // volume while the finger is on the slider
    @State private var lastVolumeSent = Date.distantPast

    init(session: Session, compact: Bool = false, onToggleSize: @escaping () -> Void = {},
         onTitleFrame: ((CGRect) -> Void)? = nil) {
        self.session = session
        self.compact = compact
        self.onToggleSize = onToggleSize
        self.onTitleFrame = onTitleFrame
    }

    var title: String { session.nowPlayingTitle }

    private var item: NowPlaying? { session.nowPlaying }

    /// Where the artwork sits in the card, in the card's own coordinates.
    static func artworkFrame(compact: Bool) -> CGRect {
        compact ? CGRect(x: 12, y: 10.5, width: 40, height: 40) : CGRect(x: 18, y: 16, width: 56, height: 56)
    }

    var body: some View {
        VStack(spacing: 14) {
            header
            if !compact {
                Group {
                    scrubber
                    transport
                    volume
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, compact ? 12 : 18)
        .padding(.top, compact ? 10 : 16)
        .padding(.bottom, compact ? 10 : 14)
        .animation(.smooth(duration: 0.3), value: item?.title)
        .animation(Style.resize, value: compact)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            // The artwork is drawn over this space by `NowPlayingMorph`.
            let art = Self.artworkFrame(compact: compact)
            Color.clear.frame(width: art.width, height: art.height)
            VStack(alignment: .leading, spacing: 2) {
                // Same fonts in both sizes: a font change can't animate, and it changed the
                // title's width mid-transition, which threw the marquee around.
                if let onTitleFrame {
                    Color.clear
                        .frame(height: 21)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(NowPlayingMorph.space)) } action: { onTitleFrame($0) }
                } else {
                    MarqueeText(text: title, font: .system(size: 16, weight: .semibold))
                        .frame(height: 21)
                }
                Text(subtitle)
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // minWidth 0: without it a long title's natural width wins and the card overflows.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onTapGesture { onToggleSize() }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(compact ? "Shows the full player" : "Shows the compact player")
            if compact {
                compactTransport
                    .transition(.opacity)
            } else {
                OutputPicker(session: session)
                    .transition(.opacity)
            }
        }
    }

    private var subtitle: String {
        guard let item else { return session.hasNowPlayingReport ? "" : "Asking your Mac…" }
        return item.subtitle
    }

    // MARK: Scrubber

    private var scrubber: some View {
        // Redraw twice a second so the position advances between Mac reports.
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = item?.duration ?? 0
            let position = scrubbing ?? item?.elapsed(after: context.date.timeIntervalSince(session.nowPlayingReceivedAt)) ?? 0
            VStack(spacing: 6) {
                MediaSlider(
                    value: duration > 0 ? position / duration : 0,
                    enabled: item?.canSeek == true && duration > 0,
                    onChange: { fraction in scrubbing = fraction * duration },
                    onEnded: { fraction in
                        guard let fraction else { scrubbing = nil; return }
                        session.sendMedia(.seek(to: fraction * duration))
                        Haptics.tap()
                        // The session now shows the drop point itself (a predicted seek), so
                        // the finger's position can go as soon as that has drawn.
                        DispatchQueue.main.async { scrubbing = nil }
                    }
                )
                HStack {
                    Text(NowPlayingStyle.time(position))
                    Spacer()
                    Text(duration > 0 ? NowPlayingStyle.minus + NowPlayingStyle.time(duration - position) : (item == nil ? "" : "Live"))
                }
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .opacity(item?.duration == nil ? Style.unavailableOpacity : 1)
    }

    // MARK: Transport

    /// The buttons this item can use (`MediaAction.row`, shared with the Live Activity).
    /// With nothing loaded, the usual three, dimmed.
    private var row: [MediaAction] { MediaAction.row(for: item?.controls ?? .tracks) }

    private var compactTransport: some View {
        HStack(spacing: 0) {
            ForEach(row, id: \.self) { action in
                mediaButton(action, size: action.isMain ? 24 : 18, width: 38, height: 40)
            }
        }
        .disabled(item == nil)
        .opacity(item == nil ? Style.unavailableOpacity : 1)
    }

    private var transport: some View {
        HStack {
            Spacer()
            ForEach(row, id: \.self) { action in
                mediaButton(action, size: action.isMain ? 36 : 26, width: 64, height: 44)
                Spacer()
            }
        }
        .disabled(item == nil)
        .opacity(item == nil ? Style.unavailableOpacity : 1)
    }

    private func mediaButton(_ action: MediaAction, size: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        let playing = item?.isPlaying == true
        return Button {
            session.sendMedia(action.command)
            Haptics.tap()
        } label: {
            Image(systemName: action.symbol(playing: playing))
                .font(.system(size: size, weight: .regular))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: width, height: height)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.label(playing: playing))
    }

    // MARK: Volume

    private var volume: some View {
        let audio = session.audio
        let level = volumeDrag ?? audio?.volume ?? 0
        let muted = audio?.muted == true && volumeDrag == nil
        return HStack(spacing: 12) {
            Button {
                session.sendAudio(.setMuted(!(audio?.muted ?? false)))
                Haptics.tap()
            } label: {
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.fill")
                    .font(.system(size: 13))
                    .frame(width: 22, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(muted ? "Unmute" : "Mute")
            MediaSlider(
                value: muted ? 0 : level,
                enabled: audio?.volume != nil,
                onChange: { value in
                    volumeDrag = value
                    if Date().timeIntervalSince(lastVolumeSent) > Style.sliderSendInterval {
                        lastVolumeSent = Date()
                        session.sendAudio(.setVolume(value))
                    }
                },
                onEnded: { value in
                    if let value { session.sendAudio(.setVolume(value)) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + Style.sliderReleaseHold) { volumeDrag = nil }
                }
            )
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 13))
                .frame(width: 22)
        }
        .foregroundStyle(.secondary)
        .opacity(audio?.volume == nil ? Style.unavailableOpacity : 1)
    }
}

// MARK: - Pill and card

/// The Now Playing element in both of its forms: the bar's pill while closed, the card while
/// open. It is one view, so opening and closing is the same glass, artwork and waveform
/// moving and resizing. (Two views handing over with `matchedGeometryEffect` showed no
/// animation on the device.) `TrackpadScreen` places it: over the pill's slot in
/// the bar, or in the card's space below the bar.
struct NowPlayingMorph: View {
    var session: Session
    var expanded: Bool
    var compact: Bool
    /// The card's width. Its contents keep this width while the glass is smaller, clipped.
    var cardWidth: CGFloat
    var onOpen: () -> Void
    var onToggleSize: () -> Void
    /// The card's natural height at `cardWidth`, so the trackpad can make room for it.
    var onCardHeight: (CGFloat) -> Void
    /// Off while the control panel covers the card: interactive glass reacts to touches in
    /// its frame even when a view above takes them, so tapping the panel lit up the card too.
    var interactive = true

    @State private var tint: Color = .clear
    @State private var tintSource: ObjectIdentifier?
    /// Where the card's title goes, reported by the card (in `space`).
    @State private var titleFrame: CGRect = .zero

    static let pillSize = CGSize(width: 69, height: 36)
    static let space = "nowPlayingMorph"
    private static let pillArtwork = CGRect(x: 9, y: 6, width: 24, height: 24)
    private static let pillWaveform = CGRect(x: 40, y: 8, width: 20, height: 20)

    private var item: NowPlaying? { session.nowPlaying }
    private var title: String { session.nowPlayingTitle }
    private var art: UIImage? { item?.artworkID.flatMap { session.mediaImages[$0] } }
    private var icon: UIImage? { item?.appBundleID.flatMap { session.mediaImages[ImageAsset.appIconID($0)] } }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: expanded ? 30 : Self.pillSize.height / 2, style: .continuous)
        let artFrame = expanded ? NowPlayingCard.artworkFrame(compact: compact) : Self.pillArtwork
        // The title and the waveform trade places: closing, the title squeezes from its
        // leading edge into the waveform's spot and fades, while the waveform, stretched
        // across the title, shrinks into the pill and appears. Opening is the reverse. Both
        // ride the glass's spring, so they cross over halfway.
        let wave = Self.pillWaveform
        let titleWidth = max(titleFrame.width, 1)
        // `Color.clear` takes exactly the size it's given, and an overlay can't change its
        // parent's size, so the glass is the pill's size or the card's as told, never the
        // contents'. (A `.frame(maxWidth: .infinity)` grew to the card's width even in the
        // bar.)
        Color.clear
          .overlay(alignment: .topLeading) { compactProgress }
          .overlay(alignment: .topLeading) {
          ZStack(alignment: .topLeading) {
            // (`space` is set on this stack, so the card reports its title in it.)
            NowPlayingCard(session: session, compact: compact, onToggleSize: onToggleSize,
                           onTitleFrame: { frame in
                               guard frame != titleFrame else { return }
                               withAnimation(Style.resize) { titleFrame = frame }
                           })
                .frame(width: cardWidth)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onCardHeight($0) }
                // In after the glass has mostly opened; out first when it closes.
                .opacity(expanded ? 1 : 0)
                .animation(Style.contentFade(open: expanded), value: expanded)
                .allowsHitTesting(expanded)
                .accessibilityHidden(!expanded)
            artwork(size: artFrame.width)
                .offset(x: artFrame.minX, y: artFrame.minY)
            MarqueeText(text: title, font: .system(size: 16, weight: .semibold))
                .frame(width: titleWidth, height: 21)
                .scaleEffect(x: expanded ? 1 : wave.width / titleWidth, y: expanded ? 1 : 0.75, anchor: .leading)
                .offset(x: expanded ? titleFrame.minX : wave.minX,
                        y: expanded ? titleFrame.minY : wave.midY - 10.5)
                .opacity(expanded ? 1 : 0)
                .blur(radius: expanded ? 0 : 2)
                .allowsHitTesting(false)   // taps reach the card's title space underneath
            Image(systemName: NowPlayingStyle.indicatorSymbol(playing: item?.isPlaying == true))
                .font(.system(size: 15, weight: .semibold))
                .symbolEffect(.variableColor.iterative, isActive: item?.isPlaying == true)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: wave.width, height: wave.height)
                .scaleEffect(x: expanded ? titleWidth / wave.width : 1, y: 1, anchor: .leading)
                .offset(x: expanded ? titleFrame.minX : wave.minX,
                        y: expanded ? titleFrame.midY - wave.height / 2 : wave.minY)
                .opacity(expanded ? 0 : 1)
                .blur(radius: expanded ? 2 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
          }
          .coordinateSpace(.named(Self.space))
        }
        .clipShape(shape)
        .contentShape(shape)
        .onTapGesture { if !expanded { onOpen() } }
        // The card's original glass; the pill is the same glass, smaller. The tint's
        // strength is shared with the Live Activity (`NowPlayingStyle`).
        .glassEffect(.regular.tint(tint.opacity(NowPlayingStyle.tintStrength)).interactive(interactive), in: shape)
        .animation(.smooth(duration: 0.4), value: tint)
        .onChange(of: (art ?? icon).map(ObjectIdentifier.init), initial: true) { _, key in
            // The average is a draw of the whole image, so only when the image changes.
            guard key != tintSource else { return }
            tintSource = key
            tint = (art ?? icon)?.averageColor.map(Color.init) ?? .clear
        }
    }

    /// The compact card's position: the whole card is the progress bar, filled from the left
    /// edge in the full card's scrubber colour. No seeking from
    /// here; the full card has the scrubber. Switching sizes it simply crossfades: a morph out
    /// of the scrubber was tried and looked wrong on the device.
    private var compactProgress: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = item?.duration ?? 0
            let position = item?.elapsed(after: context.date.timeIntervalSince(session.nowPlayingReceivedAt)) ?? 0
            let fraction = duration > 0 ? min(max(position / duration, 0), 1) : 0
            GeometryReader { geo in
                Rectangle()
                    // The scrubber's own fill. A notch darker (black at 0.25 over it) read as
                    // too faint against the card's faint tint.
                    .fill(MediaSlider.fillStyle)
                    .frame(width: geo.size.width * fraction)
                    // Linear over the redraw interval, so the edge glides instead of stepping.
                    .animation(.linear(duration: 0.5), value: fraction)
            }
        }
        .opacity(expanded && compact && item?.duration != nil ? 1 : 0)
        .animation(Style.resize, value: compact)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The artwork (or the app's icon, the way iOS falls back) at either size. In the pill it
    /// is shown as it is; in the card it gets rounded corners and the app's icon as a badge.
    private func artwork(size: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: expanded ? (compact ? 8 : 10) : 0, style: .continuous)
        return ZStack(alignment: .bottomTrailing) {
            if let art {
                Image(uiImage: art).resizable().scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(shape)
            } else if let icon {
                Image(uiImage: icon).resizable().scaledToFit()
                    .frame(width: size, height: size)
            } else {
                Image(systemName: NowPlayingStyle.placeholderSymbol)
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: size, height: size)
                    .background(expanded ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: shape)
            }
            if art != nil, let icon {
                Image(uiImage: icon).resizable().scaledToFit()
                    .frame(width: size * 0.4, height: size * 0.4)
                    .shadow(radius: 2)
                    .offset(x: size * 0.11, y: size * 0.11)
                    .opacity(expanded ? 1 : 0)
            }
        }
        .frame(width: size, height: size)
        .contentShape(.rect)
        .onTapGesture {
            if expanded {
                session.sendMedia(.showApp)
                Haptics.tap()
            } else {
                onOpen()
            }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(expanded ? "Show \(item?.appName ?? "app") on the Mac" : "Show Now Playing, \(item?.title ?? "")")
    }
}

// MARK: - On its own

/// The Now Playing card away from the trackpad: compact on the home page's Mac card, full on
/// the Mac's detail page. The same view as the trackpad's card (glass, artwork tint and
/// controls), always open, as wide as it's placed and as tall as its contents.
struct NowPlayingPanel: View {
    var session: Session
    var compact: Bool
    @State private var width: CGFloat = 0
    @State private var height: CGFloat

    init(session: Session, compact: Bool) {
        self.session = session
        self.compact = compact
        // Close to the real height, so the first layout doesn't jump.
        _height = State(initialValue: compact ? 61 : 214)
    }

    var body: some View {
        Color.clear
            .frame(height: height)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay(alignment: .topLeading) {
                if width > 0 {
                    NowPlayingMorph(session: session, expanded: true, compact: compact, cardWidth: width,
                                    onOpen: {}, onToggleSize: {},
                                    onCardHeight: { if $0 != height { height = $0 } })
                }
            }
            .onAppear { session.setMediaSubscribed(true) }
    }
}

// MARK: - Slider

/// The capsule slider iOS uses in its media controls: thin, thicker while held, and
/// relative. Dragging moves the value by how far the finger travels from wherever it
/// touched down, the way Apple's scrubbers work; touching down alone changes nothing.
struct MediaSlider: View {
    var value: Double
    var enabled = true
    var onChange: (Double) -> Void
    /// The final value, or nil when the finger lifted without moving (no change to apply).
    var onEnded: (Double?) -> Void
    /// The value when the finger touched down; the drag is added to this.
    @State private var startValue: Double?
    @State private var moved = false

    private var dragging: Bool { startValue != nil }

    var body: some View {
        GeometryReader { geo in
            let fraction = min(max(value, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.18))
                Capsule().fill(dragging ? AnyShapeStyle(.primary.opacity(0.95)) : Self.fillStyle)
                    .frame(width: max(geo.size.width * fraction, dragging ? 12 : 7))
            }
            .frame(height: dragging ? 12 : 7)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard enabled, geo.size.width > 0 else { return }
                        if startValue == nil {
                            startValue = fraction
                            moved = false
                            Haptics.tap()
                        }
                        guard let start = startValue else { return }
                        if abs(drag.translation.width) > 2 { moved = true }
                        guard moved else { return }
                        onChange(Self.clamp(start + drag.translation.width / geo.size.width))
                    }
                    .onEnded { drag in
                        defer { startValue = nil }
                        guard enabled, let start = startValue, geo.size.width > 0 else { return }
                        onEnded(moved ? Self.clamp(start + drag.translation.width / geo.size.width) : nil)
                    }
            )
            .animation(.spring(duration: 0.25), value: dragging)
        }
        .frame(height: 24)
        .allowsHitTesting(enabled)
    }

    private static func clamp(_ value: Double) -> Double { min(max(value, 0), 1) }

    /// The filled part's colour; the compact Now Playing card's progress fill uses it too,
    /// and the Live Activity's bar the same strength (`NowPlayingStyle`).
    static let fillStyle = AnyShapeStyle(.primary.opacity(NowPlayingStyle.progressFillOpacity))
}

// MARK: - Output picker

/// The AirPlay-style button: which of the Mac's outputs plays the sound.
struct OutputPicker: View {
    var session: Session

    var body: some View {
        let audio = session.audio
        let current = audio?.outputs.first { $0.id == audio?.currentOutputID }
        Menu {
            if let audio {
                Picker("Output", selection: Binding(
                    get: { audio.currentOutputID ?? "" },
                    set: { id in session.sendAudio(.selectOutput(id: id)); Haptics.tap() }
                )) {
                    ForEach(audio.outputs) { output in
                        Label(output.name, systemImage: Self.symbol(for: output)).tag(output.id)
                    }
                }
            }
        } label: {
            Image(systemName: current.map(Self.symbol(for:)) ?? "airplay.audio")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .contentShape(.circle)
        }
        .disabled(audio == nil)
        .accessibilityLabel("Output: \(current?.name ?? "unknown")")
    }

    static func symbol(for output: AudioOutput) -> String {
        if output.name.localizedCaseInsensitiveContains("AirPods Pro") { return "airpods.pro" }
        if output.name.localizedCaseInsensitiveContains("AirPods") { return "airpods" }
        switch output.kind {
        case .builtIn: return "laptopcomputer"
        case .headphones, .bluetooth: return "headphones"
        case .airPlay: return "airplay.audio"
        case .display: return "tv"
        case .usb: return "cable.connector"
        case .other: return "hifispeaker.fill"
        }
    }
}

// MARK: - Marquee

/// A single line that slides sideways when it doesn't fit, like long titles on iOS.
struct MarqueeText: View {
    var text: String
    var font: Font
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    /// Bumped by every restart, so only the last one in a burst starts scrolling.
    @State private var generation = 0

    var body: some View {
        Text(text)
            .font(font)
            .lineLimit(1)
            .fixedSize()
            .background(GeometryReader { Color.clear.preference(key: WidthKey.self, value: $0.size.width) })
            .onPreferenceChange(WidthKey.self) { textWidth = $0; restart() }
            .modifier(Scroll(offset: offset, fades: overflow > 0))
            .background(GeometryReader { geo in Color.clear.onAppear { boxWidth = geo.size.width; restart() }
                .onChange(of: geo.size.width) { _, width in boxWidth = width; restart() } })
            .onChange(of: text) { _, _ in restart() }
    }

    private var overflow: CGFloat { max(textWidth - boxWidth, 0) }

    /// Slides the text and fades the edges it runs past. `Animatable`, so SwiftUI redraws it
    /// at every in-between offset: the leading fade follows where the text is on screen, not
    /// where the animation is headed. (Keyed to the target, the fade stayed on at rest while
    /// the scroll looped, half-hiding the first letter, and dropped out while a restart
    /// slid the text back, clipping it hard.)
    private struct Scroll: ViewModifier, Animatable {
        var offset: CGFloat
        var fades: Bool
        var animatableData: CGFloat {
            get { offset }
            set { offset = newValue }
        }
        private static let fadeWidth: CGFloat = 10

        func body(content: Content) -> some View {
            content
                .offset(x: offset)
                // minWidth 0 lets this be narrower than the text; the text slides inside it.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: fades ? min(max(-offset, 0), Self.fadeWidth) : 0)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: fades ? Self.fadeWidth : 0)
                    }
                }
        }
    }

    /// Eases back to the start, then scrolls again once the width has settled. The box
    /// resizes on every frame while the card changes size; restarting each time made the
    /// text jump.
    private func restart() {
        generation &+= 1
        let current = generation
        withAnimation(.smooth(duration: 0.3)) { offset = 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard current == generation, overflow > 0 else { return }
            let travel = overflow + 24
            withAnimation(.linear(duration: Double(travel) / 30).delay(1.6).repeatForever(autoreverses: true)) {
                offset = -travel
            }
        }
    }

    private struct WidthKey: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
    }
}
