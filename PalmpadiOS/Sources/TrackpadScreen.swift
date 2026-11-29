import PalmpadKit
import SwiftUI

/// The connected screen: an edge-to-edge trackpad with one floating Liquid Glass bar on top,
/// and the Now Playing card below the bar when it's switched on (the trackpad makes room).
struct TrackpadScreen: View {
    var session: Session
    var discovery: Discovery
    /// The control panel's Home button (D14).
    var goHome: () -> Void
    @State private var keyboard = KeyboardState()
    @State private var keyboardShown = false
    @State private var showingPanel = false
    @State private var touched = false
    /// The card's size. Follows the keyboard (compact while it's up, full when it closes);
    /// tapping the card's titles switches it in between.
    @State private var cardCompact = false
    /// The card's natural height, measured by `NowPlayingMorph`. The card is drawn above the
    /// bar (it is also the bar's pill), so a clear spacer of this height makes room for it.
    @State private var cardHeight: CGFloat = 0
    /// The bar's frame, from which the pill's slot is worked out.
    @State private var barRect: CGRect = .zero
    /// The trackpad's visible frame, so the landscape card can line up with its bottom edge.
    @State private var surfaceRect: CGRect = .zero
    /// The control panel's frame when open (it stays laid out while closed).
    @State private var panelRect: CGRect = .zero
    /// Distance from the key bar's top to the bottom of the screen, measured while it's up,
    /// so it can slide all the way off with the keyboard.
    @State private var keyBarDrop: CGFloat = 400
    /// The direct-link banner, closed for this connection.
    @State private var directBannerClosed = false
    /// The trackpad's look under the fingers (Settings, Trackpad, Surface).
    @State private var feel = SurfaceFeel()
    @State private var bridge: MacMediaBridge
    private var settings = AppSettings.shared

    // The bar's layout. The pill's slot and the panel's button are worked out from these,
    // so they move with the bar's buttons.
    private static let barHeight: CGFloat = 48
    private static let barButtonSize: CGFloat = 40
    /// Between the bar's buttons, and from the last one to the bar's end.
    private static let barGap: CGFloat = 4
    private static let barTop: CGFloat = 4
    /// Space the floating bar takes at the top: its inset, its height and an 8 pt gap.
    private static let barClearance = barTop + barHeight + 8
    private static let barIconFont = Font.system(size: 17, weight: .semibold)
    private static let panelSymbol = "switch.2"
    /// The trackpad's inset from the screen's edges. In landscape the card and the panel sit
    /// the same distance in from the trackpad's corners.
    private static let surfaceInset: CGFloat = 8
    private static let landscapeCardWidth: CGFloat = 340
    /// The coordinate space `NowPlayingMorph` is placed in.
    private static let space = "trackpadScreen"
    /// The iOS keyboard's own motion (UIKit's curve 7 is this spring), so the key bar moves
    /// with the keyboard.
    private static let keyboardCurve = Animation.interpolatingSpring(mass: 3, stiffness: 1000, damping: 500)

    init(session: Session, discovery: Discovery, goHome: @escaping () -> Void) {
        self.session = session
        self.discovery = discovery
        self.goHome = goHome
        _bridge = State(initialValue: MacMediaBridge(session: session))
    }

    private var cardShown: Bool { settings.showNowPlaying }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack(alignment: .top) {
                // One layout for both orientations, so rotating keeps the same trackpad view.
                // (Two branches made SwiftUI build a new one on every rotation, and the pointer
                // stopped: its stroke numbers restarted below the Mac's last one.) In landscape
                // the trackpad keeps the full height and the card floats over its bottom-left
                // corner; touches on the card go to the card.
                VStack(spacing: 0) {
                    if cardShown && !landscape { Color.clear.frame(height: Self.barClearance + cardHeight) }
                    surface
                }
                topBar
                    .padding(.horizontal, 16)
                    .padding(.top, Self.barTop)
                if cardShown || session.nowPlaying != nil {
                    let card = cardRect(in: geo, landscape: landscape)
                    let rect = cardShown ? card : pillRect
                    NowPlayingMorph(session: session, expanded: cardShown, compact: cardCompact, cardWidth: card.width,
                                    onOpen: { settings.showNowPlaying = true },
                                    onToggleSize: { cardCompact.toggle() },
                                    onCardHeight: { height in
                                        guard height != cardHeight else { return }
                                        withAnimation(Style.resize) { cardHeight = height }
                                    }, interactive: !showingPanel)
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .transition(.opacity)
                }
                if showingPanel {
                    // Taps outside close the panel instead of clicking on the Mac.
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .onTapGesture { showingPanel = false }
                        .transition(.identity)
                }
                if session.isDirect, !directBannerClosed, !keyboardShown {
                    AirDropPill(session: session, close: { directBannerClosed = true })
                        .frame(maxWidth: 420)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                controlPanel(in: geo, landscape: landscape)
            }
            .coordinateSpace(.named(Self.space))
            // The panel and the card grow out of the bar with the same spring.
            .animation(Style.morphSpring, value: showingPanel)
        }
        .animation(Style.morphSpring, value: cardShown)
        .animation(.smooth, value: session.isDirect)
        // A new direct connection shows the banner again.
        .onChange(of: session.isDirect) { _, direct in if !direct { directBannerClosed = false } }
        .animation(Style.resize, value: cardCompact)
        .background(Color(.systemBackground))
        .background { HiddenVolumeView(view: bridge.volumeView).frame(width: 1, height: 1) }
        .onAppear { applyNowPlaying() }
        .onChange(of: settings.showNowPlaying) { _, _ in applyNowPlaying() }
        .onChange(of: settings.nowPlayingOnLockScreen) { _, _ in applyNowPlaying() }
        .onChange(of: settings.volumeButtonsControlMac) { _, _ in applyNowPlaying() }
        // Only the volume buttons stop here. The subscription and the Live Activity outlive
        // this screen, which goes away whenever the connection drops (often while locked).
        .onDisappear { bridge.deactivate() }
        // Keep iOS edge swipes (Home indicator, Control Center) from firing mid-gesture.
        .defersSystemGestures(on: .all)
        .persistentSystemOverlays(.hidden)
        // Modifiers belong to the keyboard: closing it (button, key bar, or swipe) turns them all off,
        // so a forgotten ⌘ can't turn later trackpad clicks into ⌘-clicks.
        .onChange(of: keyboardShown) { _, shown in
            if !shown { keyboard.armed = [] }
            // The card folds to one row while the keyboard is up, so the trackpad keeps its room.
            cardCompact = shown
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = settings.keepScreenAwake }
        .onChange(of: settings.keepScreenAwake) { _, awake in UIApplication.shared.isIdleTimerDisabled = awake }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    /// Keeps the Mac's Now Playing coming whenever connected, card open or not: the bar's
    /// button shows what's playing and the Live Activity starts on playback.
    /// The volume buttons control the Mac only while the card is open.
    private func applyNowPlaying() {
        session.setMediaSubscribed(true)
        NowPlayingActivity.shared.sync()
        if cardShown && settings.volumeButtonsControlMac {
            bridge.activate()
        } else {
            bridge.deactivate()
        }
    }

    // MARK: Now Playing

    /// Where the open card goes: under the bar, centred up to 440 pt wide. In landscape it
    /// floats over the trackpad's bottom-left corner, in from its edges, and never under
    /// the bar (hanging from the bar beside the trackpad it looked off).
    private func cardRect(in geo: GeometryProxy, landscape: Bool) -> CGRect {
        let size = geo.size
        guard landscape else {
            let width = min(size.width - 16, 440)
            return CGRect(x: (size.width - width) / 2, y: Self.barClearance, width: width, height: cardHeight)
        }
        // The trackpad runs under the Home indicator (its inset above the screen's edge);
        // the measured frame also follows the keyboard. The cap guards against a frame that
        // hasn't caught up with a rotation yet.
        let inset = Self.surfaceInset
        let screenBottom = size.height + geo.safeAreaInsets.bottom - inset
        let trackpadBottom = surfaceRect.isEmpty ? screenBottom : min(surfaceRect.maxY, screenBottom)
        let y = max(trackpadBottom - inset - cardHeight, Self.barClearance)
        return CGRect(x: 2 * inset, y: y, width: Self.landscapeCardWidth, height: cardHeight)
    }

    /// The pill's slot in the bar: left of the keyboard and controls buttons, centred
    /// vertically.
    private var pillRect: CGRect {
        let size = NowPlayingMorph.pillSize
        let maxX = barRect.maxX - 3 * Self.barGap - 2 * Self.barButtonSize
        return CGRect(x: maxX - size.width, y: barRect.midY - size.height / 2, width: size.width, height: size.height)
    }

    // MARK: Control panel

    /// The panel comes out of the bar's Mac Controls button. A glass
    /// block fades in over the button as it starts to grow and move into the panel's frame;
    /// a copy of the button's icon in it fades straight away, and the controls fade in once
    /// it has mostly opened. The button stays behind, highlighted. Closing runs it
    /// backwards, the block fading as it lands on the button. The way the Now Playing pill
    /// becomes the card, the block's frame is animated directly. (First version: the block
    /// popped in at full strength and the icon rode along visibly; both looked choppy.)
    /// The panel stays laid out while closed, so its size is known before it opens.
    private func controlPanel(in geo: GeometryProxy, landscape: Bool) -> some View {
        let open = showingPanel
        let button = panelButtonRect
        let target = panelRect.isEmpty ? button : panelRect
        let block = open ? target : button
        let shape = RoundedRectangle(cornerRadius: open ? ControlPanel.corner : button.height / 2, style: .continuous)
        return ZStack(alignment: .topLeading) {
            ZStack(alignment: .topTrailing) {
                Color.clear
                Image(systemName: Self.panelSymbol)
                    .font(Self.barIconFont)
                    .frame(width: button.width, height: button.height)
                    // Gone at once when opening; only back at the very end of closing.
                    .animation(open ? .easeOut(duration: 0.1) : .easeIn(duration: 0.12).delay(0.25)) {
                        $0.opacity(open ? 0 : 1)
                    }
            }
            .frame(width: block.width, height: block.height)
            // Interactive like the bar: the panel swells and lights under the finger.
            .glassEffect(.regular.interactive(open), in: shape)
            .offset(x: block.minX, y: block.minY)
            // Fades in quickly as it leaves the button; fades out as it lands back on it.
            .animation(open ? .easeOut(duration: 0.15) : .easeIn(duration: 0.18).delay(0.2)) {
                $0.opacity(open ? 1 : 0)
            }
            .allowsHitTesting(false)
            ControlPanel(session: session, discovery: discovery, close: { showingPanel = false }, goHome: goHome)
                // Measured as laid out, before the height cap below: the cap's frame takes
                // all the height it's offered, which made the glass full-screen in portrait.
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { panelRect = $0 }
                // Only the part inside the moving block shows.
                .mask(alignment: .topLeading) {
                    shape
                        .frame(width: block.width, height: block.height)
                        .offset(x: block.minX - target.minX, y: block.minY - target.minY)
                }
                // In after the block has mostly opened; out first when it closes.
                .animation(Style.contentFade(open: open)) { $0.opacity(open ? 1 : 0) }
                .allowsHitTesting(open)
                .accessibilityHidden(!open)
                .frame(maxHeight: geo.size.height - Self.barClearance - Self.surfaceInset, alignment: .top)
                .padding(.top, Self.barClearance)
                // Under the bar's end in portrait. In landscape the bar is centred, which
                // put the panel mid-screen: it goes to the trackpad's top-right corner,
                // mirroring the card at bottom-left.
                .padding(.trailing, landscape ? 2 * Self.surfaceInset : max(geo.size.width - barRect.maxX, Self.surfaceInset))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The Mac Controls button: the bar's last circle.
    private var panelButtonRect: CGRect {
        let size = Self.barButtonSize
        return CGRect(x: barRect.maxX - Self.barGap - size, y: barRect.midY - size / 2, width: size, height: size)
    }

    // MARK: Surface

    private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: 34, style: .continuous)
        return TrackpadSurface(
            clickModifiers: { keyboard.consume() },
            onTouch: { if !touched { withAnimation(.easeOut(duration: 0.3)) { touched = true } } },
            feel: feel,
            showsDots: false,
            glass: settings.surfaceInteraction == .glass,
            clearGlass: settings.surfaceAppearance != .plain,
            send: { session.send($0) }
        )
        // The touch view keeps its place and shape; only the look behind it moves.
        .background {
            TrackpadVisual(feel: feel, appearance: settings.surfaceAppearance,
                           interaction: settings.surfaceInteraction, corner: 34)
        }
        .overlay { if !touched { hint.allowsHitTesting(false).transition(.opacity) } }
        .overlay(alignment: .bottom) {
            if session.macLocked && !keyboardShown {
                lockedBanner
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.3), value: session.macLocked)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { rect in
            // A keyboard change (same width) follows the keyboard's curve; a first value or a
            // rotation just lands.
            if rect.width == surfaceRect.width {
                withAnimation(Self.keyboardCurve) { surfaceRect = rect }
            } else {
                surfaceRect = rect
            }
        }
        .padding(Self.surfaceInset)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // The Mac key bar sits on the keyboard as part of this screen, not as the
            // keyboard's accessory view: iOS counts an accessory in the keyboard's height
            // until the very end of its slide, so the trackpad stopped 52 pt short and then
            // jumped.
            if keyboardShown {
                MacKeyBar(state: keyboard, send: { session.send(.keyPress($0)) }, dismiss: { keyboardShown = false })
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top in
                        let screen = UIApplication.shared.connectedScenes
                            .compactMap { ($0 as? UIWindowScene)?.screen.bounds.height }.first ?? 0
                        if screen > top { keyBarDrop = screen - top }
                    }
                    // Slides off the bottom of the screen with the keyboard (no fade).
                    .transition(.offset(y: keyBarDrop))
            }
        }
        // Fill down to the Home indicator; the keyboard still pushes the trackpad up.
        .ignoresSafeArea(.container, edges: .bottom)
        .animation(Self.keyboardCurve, value: keyboardShown)
        // Zero-size view that owns the iOS keyboard.
        .background { KeyboardCapture(isShown: $keyboardShown, state: keyboard) { session.send($0) }.frame(width: 0, height: 0) }
    }

    /// The Mac's lock screen is up (D9): typing from here goes to its password field.
    private var lockedBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.fill")
                .foregroundStyle(.secondary)
            Text("Mac is locked")
                .font(.subheadline.weight(.semibold))
            Button("Type Password") { keyboardShown = true }
                .buttonStyle(.glassProminent)
                .font(.subheadline.weight(.semibold))
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
    }

    private var hint: some View {
        VStack(spacing: 10) {
            Image(systemName: "hand.point.up.left")
                .font(.system(size: 34, weight: .light))
                .symbolEffect(.wiggle, options: .repeat(.periodic(delay: 2)))
            Text("Move one finger to point")
                .font(.headline)
            Text("Tap to click · Two fingers to scroll")
                .font(.subheadline)
        }
        .foregroundStyle(.tertiary)
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: Self.barGap) {
            status
                .padding(.leading, 16)
            Spacer(minLength: 8)
            nowPlayingButton
            barButton(keyboardShown ? "keyboard.chevron.compact.down" : "keyboard",
                      label: keyboardShown ? "Hide keyboard" : "Show keyboard",
                      active: keyboardShown) { keyboardShown.toggle() }
            barButton(Self.panelSymbol, label: "Mac Controls", active: showingPanel) { showingPanel.toggle() }
                .padding(.trailing, Self.barGap)
        }
        .frame(height: Self.barHeight)
        .frame(maxWidth: 440)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { barRect = $0 }
        // `.interactive()`: the glass reacts to touch like system controls do (it swells,
        // lights up under the finger and stretches as you drag across it).
        .glassEffect(.regular.interactive(), in: .capsule)
        .animation(.smooth(duration: 0.25), value: keyboard.armed)
        .animation(.smooth(duration: 0.25), value: session.isResponsive)
        .animation(.smooth(duration: 0.3), value: showsArtwork)
    }

    /// With the card hidden and something loaded on the Mac, the button becomes a pill with
    /// its artwork, so it's clear there is something to open.
    private var showsArtwork: Bool { !cardShown && session.nowPlaying != nil }

    /// With the card open, a button to close it. Closed with something loaded, an empty slot:
    /// `NowPlayingMorph` draws the pill over it (it is the card, folded up). Closed with
    /// nothing loaded, a plain button to open the card.
    @ViewBuilder private var nowPlayingButton: some View {
        if cardShown {
            barButton("play.circle.fill", label: "Hide Now Playing", active: true) { settings.showNowPlaying = false }
                .transition(.opacity)
        } else if session.nowPlaying != nil {
            Color.clear
                .frame(width: NowPlayingMorph.pillSize.width, height: NowPlayingMorph.pillSize.height)
        } else {
            barButton("play.circle", label: "Show Now Playing") { settings.showNowPlaying = true }
                .transition(.opacity)
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            ConnectionDot(responsive: session.isResponsive, direct: session.isDirect)
            Text(session.currentMac?.displayName ?? "Mac")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            if !session.isReady {
                Text("Reconnecting…").font(.subheadline).foregroundStyle(.secondary)
            } else if !session.isResponsive {
                Text("No reply").font(.subheadline).foregroundStyle(.orange)
            } else if settings.showPing, let rtt = session.lastRoundTripMs {
                // Median of the last 2 s of heartbeat pings.
                Text(String(format: "%.0f ms", rtt))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            if !keyboard.armed.isEmpty {
                Text(keyboard.armed.symbols)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.tint, in: .capsule)
                    .transition(.scale.combined(with: .opacity))
            }
        }
    }

    private func barButton(_ symbol: String, label: String, active: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Self.barIconFont)
                .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Self.barButtonSize, height: Self.barButtonSize)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

extension KeyModifiers {
    /// "⌃⌥⇧⌘", in the order macOS menus print them.
    var symbols: String {
        [(KeyModifiers.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            .filter { contains($0.0) }
            .map(\.1)
            .joined()
    }
}
