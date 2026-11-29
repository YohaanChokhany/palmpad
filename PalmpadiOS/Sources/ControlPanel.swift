import PalmpadKit
import SwiftUI

/// The Mac's control panel (D13, design doc 5.9): a Liquid Glass panel that drops from the
/// top bar's Control Center button, in the style of Apple TV's Control Center. Power and
/// display buttons, brightness and volume sliders in the iOS Control Center style, audio
/// output and Dark Mode, then Settings, the gesture guide, Reconnect and Home (D14). The
/// header's info button opens the Mac's detail page.
struct ControlPanel: View {
    var session: Session
    var discovery: Discovery
    var close: () -> Void
    var goHome: () -> Void
    @State private var sheet: Sheet?

    enum Sheet: String, Identifiable {
        case settings, gestures, details
        var id: String { rawValue }
    }

    static let width: CGFloat = 330
    static let corner: CGFloat = 32

    private var state: MacState? { session.macState }

    var body: some View {
        // As tall as its contents, scrolling only when the screen is shorter (landscape).
        ViewThatFits(in: .vertical) {
            contents
            ScrollView { contents }
        }
        .frame(width: Self.width)
        // The whole panel takes touches, gaps included, so none reach what's beneath it.
        // Its glass is drawn by `TrackpadScreen`, which grows it out of the bar's button.
        .contentShape(.rect(cornerRadius: Self.corner, style: .continuous))
        .sheet(item: $sheet) { sheet in
            SheetPage(close: { self.sheet = nil }) {
                switch sheet {
                case .settings: SettingsView()
                case .gestures: GestureGuideView()
                case .details:
                    if let id = session.currentID {
                        MacDetailView(session: session, discovery: discovery, id: id)
                    }
                }
            }
        }
    }

    private var contents: some View {
        VStack(spacing: 16) {
            header
            if session.isDirect { AirDropPill(session: session).transition(.opacity) }
            // iOS Control Center's arrangement: round buttons in a grid on the left, two thin
            // tall sliders on the right (full-width sliders were far too thick).
            HStack(alignment: .center, spacing: 12) {
                powerButtons
                sliders
            }
            // Full width, one above the other: room for the whole
            // output name.
            VStack(spacing: 10) {
                outputTile
                darkModeTile
            }
            footer
        }
        .padding(16)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            MacImage(mac: session.currentMac, session: session)
                .frame(width: 46, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.currentMac?.displayName ?? "Mac")
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    ConnectionDot(responsive: session.isResponsive, direct: session.isDirect, size: 7)
                    Text(statusText).contentTransition(.numericText())
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { sheet = .details } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 20))
                    .frame(width: 40, height: 40)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .accessibilityLabel("Mac Details")
        }
        .padding(.leading, 4)
    }

    private var statusText: String {
        guard session.isResponsive else { return "No reply" }
        if state?.displayOff == true { return "Display off" }
        if state?.locked == true { return "Locked" }
        if let rtt = session.lastRoundTripMs { return String(format: "Connected · %.0f ms", rtt) }
        return "Connected"
    }

    // MARK: Power

    private var powerButtons: some View {
        Grid(horizontalSpacing: 4, verticalSpacing: 10) {
            GridRow {
                RoundControl(symbol: "moon.fill", title: "Sleep") {
                    session.sendMac(.sleep)
                    close()
                }
                RoundControl(symbol: "lock.fill", title: "Lock") {
                    session.sendMac(.lock)
                }
            }
            GridRow {
                // A toggle: while the displays are off it turns them back on (the same wake a
                // touch on the trackpad gives), tinted so the state shows.
                let displayOff = state?.displayOff == true
                RoundControl(symbol: "display",
                             title: displayOff ? "Display On" : "Display Off", on: displayOff) {
                    session.sendMac(displayOff ? .wake : .displayOff)
                }
                RoundControl(symbol: "cup.and.heat.waves.fill", title: "Keep Awake", on: state?.keepAwake == true) {
                    session.sendMac(.setKeepAwake(!(state?.keepAwake ?? false)))
                }
                .disabled(state?.keepAwake == nil)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Sliders

    private var sliders: some View {
        HStack(spacing: 10) {
            TallSlider(
                value: state?.brightness ?? 0,
                symbols: ["sun.min.fill", "sun.max.fill"],
                // Saturated, fixed colours: the system yellow and cyan go pale in dark mode
                // and washed out on the white fill.
                color: Color(red: 1.0, green: 0.68, blue: 0.0),
                enabled: state?.brightness != nil,
                label: "Brightness",
                onChange: { session.sendMac(.setBrightness($0)) }
            )
            TallSlider(
                value: session.audio?.muted == true ? 0 : session.audio?.volume ?? 0,
                symbols: ["speaker.fill", "speaker.wave.1.fill", "speaker.wave.2.fill", "speaker.wave.3.fill"],
                color: Color(red: 0.0, green: 0.56, blue: 0.95),
                enabled: session.audio?.volume != nil,
                label: "Volume",
                onChange: { session.sendAudio(.setVolume($0)) }
            )
        }
        .frame(width: 2 * TallSlider.width + 10, height: 164)
    }

    // MARK: Tiles

    /// iOS Control Center's wide tiles ("Personal", "Orientation Unlocked"): a glass capsule
    /// with a round icon on the left and two lines of text.
    private var outputTile: some View {
        let audio = session.audio
        let current = audio?.outputs.first { $0.id == audio?.currentOutputID }
        return Menu {
            if let audio {
                Picker("Sound Output", selection: Binding(
                    get: { audio.currentOutputID ?? "" },
                    set: { id in session.sendAudio(.selectOutput(id: id)); Haptics.tap() }
                )) {
                    ForEach(audio.outputs) { output in
                        Label(output.name, systemImage: OutputPicker.symbol(for: output)).tag(output.id)
                    }
                }
            }
        } label: {
            WideTile(symbol: current.map(OutputPicker.symbol(for:)) ?? "airplay.audio",
                     title: "Output", detail: current?.name ?? "Unknown", on: false)
        }
        .buttonStyle(.plain)
        .disabled(audio == nil)
        .accessibilityLabel("Sound output: \(current?.name ?? "unknown")")
    }

    private var darkModeTile: some View {
        let on = state?.darkMode == true
        return Button {
            session.sendMac(.setDarkMode(!on))
            Haptics.tap()
        } label: {
            WideTile(symbol: "circle.lefthalf.filled", title: "Dark Mode", detail: on ? "On" : "Off", on: on)
        }
        .buttonStyle(.plain)
        .disabled(state?.darkMode == nil)
        .accessibilityLabel("Dark Mode")
        .accessibilityValue(on ? "On" : "Off")
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                footerButton("Settings", symbol: "gearshape.fill") { sheet = .settings }
                footerButton("Gestures", symbol: "hand.tap.fill") { sheet = .gestures }
            }
            HStack(spacing: 10) {
                footerButton("Reconnect", symbol: "arrow.clockwise") {
                    session.reconnect(results: discovery.results)
                }
                footerButton("Home", symbol: "house.fill") {
                    close()
                    // Let the panel fold away before the trackpad screen behind it goes.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: goHome)
                }
            }
        }
    }

    private func footerButton(_ title: String, symbol: String, role: ButtonRole? = nil,
                              action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.glass)
        .tint(role == .destructive ? .red : nil)
    }
}

/// A round Control Center button with its title under it. Tinted while `on`.
private struct RoundControl: View {
    var symbol: String
    var title: String
    var on = false
    var action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(on ? .white : .primary)
                    .frame(width: 54, height: 54)
                    .glassEffect(on ? .regular.tint(.accentColor).interactive() : .regular.interactive(), in: .circle)
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .animation(.smooth(duration: 0.25), value: on)
    }
}

/// A wide Control Center tile: glass capsule, round icon (white while on), two lines.
private struct WideTile: View {
    var symbol: String
    var title: String
    var detail: String
    var on: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(on ? Color.black : Color.primary)
                .frame(width: 44, height: 44)
                .background(on ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.12)), in: .circle)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, minHeight: 60)
        .contentShape(.capsule)
        .glassEffect(.regular.interactive(), in: .capsule)
        .animation(.smooth(duration: 0.25), value: on)
    }
}

/// iOS Control Center's tall slider: a glass capsule that fills white from the bottom, with
/// a coloured icon near the bottom that follows the level. Drag anywhere on it; the change
/// is relative to where it was, like Control Center, so touching down doesn't jump.
struct TallSlider: View {
    static let width: CGFloat = 62

    var value: Double
    /// Icons from low to high.
    var symbols: [String]
    /// The icon's colour on the white fill (yellow sun, blue speaker in Control Center).
    var color: Color
    var enabled: Bool
    var label: String
    var onChange: (Double) -> Void

    @State private var dragValue: Double?
    @State private var startValue: Double?
    @State private var lastSent = Date.distantPast

    var body: some View {
        let level = min(max(dragValue ?? value, 0), 1)
        GeometryReader { geo in
            // Coloured while the fill covers any real part of the icon; white only once the
            // fill drops to near the icon's bottom edge (16 pt up).
            let iconOnFill = level * geo.size.height > 22
            ZStack(alignment: .bottom) {
                Rectangle().fill(.black.opacity(0.18))
                Rectangle()
                    .fill(.white)
                    .frame(height: geo.size.height * level)
                Image(systemName: symbol(for: level))
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(iconOnFill ? color : .white)
                    .contentTransition(.symbolEffect(.replace))
                    .padding(.bottom, 16)
            }
            .clipShape(.capsule)
            .contentShape(.capsule)
            .glassEffect(.regular, in: .capsule)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard enabled, geo.size.height > 0 else { return }
                        if startValue == nil {
                            startValue = level
                            Haptics.tap()
                        }
                        let new = min(max((startValue ?? level) - drag.translation.height / geo.size.height, 0), 1)
                        dragValue = new
                        if Date().timeIntervalSince(lastSent) > Style.sliderSendInterval {
                            lastSent = Date()
                            onChange(new)
                        }
                    }
                    .onEnded { _ in
                        if let dragValue { onChange(dragValue) }
                        startValue = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + Style.sliderReleaseHold) { dragValue = nil }
                    }
            )
            .scaleEffect(startValue != nil ? 1.04 : 1)
            .animation(.spring(duration: 0.25), value: startValue != nil)
        }
        .opacity(enabled ? 1 : Style.unavailableOpacity)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((level * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            onChange(min(max(value + (direction == .increment ? 0.1 : -0.1), 0), 1))
        }
    }

    private func symbol(for level: Double) -> String {
        guard symbols.count > 1 else { return symbols.first ?? "circle" }
        let index = min(Int(level * Double(symbols.count)), symbols.count - 1)
        return symbols[max(index, 0)]
    }
}

/// Over the direct link (D15): says so, with a way to the Wi-Fi network, which runs
/// steadier; the connection moves over by itself once the phone joins it (D17). Laid out
/// like `WideTile`, with the icon lit. At the top of the control panel, and (with `close`)
/// along the bottom of the trackpad.
struct AirDropPill: View {
    var session: Session
    var close: (() -> Void)? = nil
    @State private var wifiSettingsFailed = false

    var body: some View {
        HStack(spacing: 8) {
            // Laid out like `WideTile`, the tiles below it, with the icon lit (it's on).
            Image(systemName: Style.airDropSymbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Color.accentColor, in: .circle)
            VStack(alignment: .leading, spacing: 1) {
                Text("Over AirDrop")
                    .font(.system(size: 14, weight: .semibold))
                Text(session.switchingToNetwork ? "Moving to Wi-Fi…"
                     : wifiSettingsFailed ? "Open Settings, then Wi-Fi"
                     : "Wi-Fi is smoother")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            if session.switchingToNetwork {
                ProgressView()
                    .padding(.trailing, 10)
            } else {
                Button {
                    WiFiSettings.open { wifiSettingsFailed = true }
                } label: {
                    Text("Join Wi-Fi")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 2)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
            }
            if let close {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 36)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, close == nil ? 10 : 4)
        .frame(maxWidth: .infinity, minHeight: 60)
        .glassEffect(.regular, in: .capsule)
        .animation(.smooth, value: session.switchingToNetwork)
    }
}
