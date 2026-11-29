import SwiftUI

/// Settings (design doc 5.6). Changes apply immediately.
struct SettingsView: View {
    // `@Bindable` lets SwiftUI controls bind ($settings.x) to an @Observable object's properties.
    @Bindable var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                slider("Speed", value: $settings.pointerSpeed, in: 0.3...3, format: multiplier, low: "tortoise", high: "hare")
                slider("Acceleration", value: $settings.pointerAcceleration, in: 0...1, format: percent)
            } header: {
                Text("Pointer")
            } footer: {
                Text("Acceleration makes fast swipes travel further than slow ones. At 0% the pointer moves the same distance at any speed.")
            }

            Section {
                slider("Speed", value: $settings.scrollSpeed, in: 0.2...3, format: multiplier, low: "tortoise", high: "hare")
                slider("Acceleration", value: $settings.scrollAcceleration, in: 0...1, format: percent)
                Picker(selection: $settings.scrollDirection) {
                    ForEach(AppSettings.ScrollDirection.allCases) { Text($0.label).tag($0) }
                } label: {
                    IconLabel("Vertical", symbol: "arrow.up.arrow.down", color: .blue)
                }
                Picker(selection: $settings.horizontalScrollDirection) {
                    ForEach(AppSettings.ScrollDirection.allCases) { Text($0.label).tag($0) }
                } label: {
                    IconLabel("Horizontal", symbol: "arrow.left.arrow.right", color: .blue)
                }
                toggle("Momentum", "wind", .teal, $settings.momentumScrolling)
            } header: {
                Text("Scrolling")
            } footer: {
                Text("Natural: the content follows your fingers. Classic: the opposite. Set each direction on its own, for tools like LinearMouse that flip one of them. With acceleration, fast flicks scroll much further than slow drags.")
            }

            Section {
                NavigationLink { SurfaceSettingsView() } label: {
                    LabeledContent {
                        Text("\(settings.surfaceAppearance.label), \(settings.surfaceInteraction.label)")
                    } label: {
                        IconLabel("Surface", symbol: "drop.fill", color: .cyan)
                    }
                }
            } header: {
                Text("Trackpad")
            } footer: {
                Text("How the trackpad looks and reacts to your fingers, with a preview of each to try. Only the look moves: touches land where they always did.")
            }

            Section {
                toggle("Two-finger tap to right-click", "contextualmenu.and.cursorarrow", .blue, $settings.twoFingerRightClick)
                toggle("Hold to drag", "hand.draw.fill", .orange, $settings.doubleTapDrag)
                toggle("Three-finger drag", "hand.raised.fingers.spread.fill", .pink, $settings.threeFingerDrag)
                toggle("Four-finger swipes", "rectangle.3.group.fill", .purple, $settings.fourFingerSwipes)
                toggle("Pinch to zoom", "plus.magnifyingglass", .green, $settings.pinchZoom)
                toggle("Two-finger double-tap to smart zoom", "plus.viewfinder", .teal, $settings.smartZoom)
                NavigationLink { GestureGuideView() } label: {
                    IconLabel("How the gestures work", symbol: "questionmark", color: .gray)
                }
            } header: {
                Text("Gestures")
            } footer: {
                Text("Smart zoom makes two-finger right-click wait a moment for a second tap, as on a Mac.")
            }

            Section {
                Picker("Modifier keys", selection: $settings.modifierMode) {
                    ForEach(AppSettings.ModifierMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Modifier keys ⌘ ⌥ ⌃ ⇧")
            } footer: {
                Text("Modifiers also apply to trackpad clicks and drags: with ⌘ on, a tap is a ⌘-click.")
            }

            Section {
                toggle("Live Activity", "lock.iphone", .pink, $settings.nowPlayingOnLockScreen)
                toggle("Volume buttons control the Mac", "speaker.wave.2.fill", .orange, $settings.volumeButtonsControlMac)
            } header: {
                Text("Now Playing")
            } footer: {
                Text("Whenever the Mac is playing, and while the Now Playing card is open. It shows what the Mac is playing on the Lock Screen and in the Dynamic Island. Its buttons always work. Changes made on the Mac (a pause, a new song) show up there after your next tap or when you open Palmpad.")
            }

            Section("Feedback and display") {
                toggle("Haptics", "waveform", .red, $settings.haptics)
                toggle("Keep screen awake", "sun.max.fill", .yellow, $settings.keepScreenAwake)
                toggle("Show ping in the top bar", "speedometer", .mint, $settings.showPing)
            }

            Section {
                NavigationLink { AdvancedSettingsView() } label: {
                    IconLabel("Advanced", symbol: "wrench.and.screwdriver.fill", color: .gray)
                }
            }
        }
        .navigationTitle("Settings")
    }

    private var multiplier: (Double) -> String { { String(format: "%.1f×", $0) } }
    private var percent: (Double) -> String { { String(format: "%.0f%%", $0 * 100) } }
}

/// Tuning most people never touch, plus the gesture recorder used to tune scrolling.
struct AdvancedSettingsView: View {
    @Bindable var settings = AppSettings.shared
    @State private var recording = false
    @State private var confirmingReset = false

    var body: some View {
        Form {
            Section {
                slider("Pointer after two-finger gestures", value: $settings.handoverDelay, in: 0...0.5,
                       format: { String(format: "%.2f s", $0) })
            } footer: {
                Text("When you lift one of two fingers, the other starts moving the pointer after this long. Longer stops the pointer twitching at the end of a scroll; shorter feels more immediate.")
            }

            Section {
                Button { recording = true } label: {
                    IconLabel("Record gestures for tuning", symbol: "record.circle", color: .red)
                }
                .foregroundStyle(.primary)
            } footer: {
                Text("Guides you through a set of scrolls and saves the raw touches to the app's files, for tuning how scrolling feels.")
            }

            Section {
                Button("Reset All Settings", role: .destructive) { confirmingReset = true }
                    .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("Advanced")
        .fullScreenCover(isPresented: $recording) { GestureRecorderView() }
        .confirmationDialog("Reset all settings?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { settings.resetToDefaults() }
        } message: {
            Text("Pointer, scrolling, gesture and keyboard settings go back to their defaults. Your paired Mac stays paired.")
        }
    }
}

/// A setting's switch with its iOS Settings-style icon.
private func toggle(_ title: String, _ symbol: String, _ color: Color, _ isOn: Binding<Bool>) -> some View {
    Toggle(isOn: isOn) { IconLabel(title, symbol: symbol, color: color) }
}

/// A labelled slider with its value on the right, optionally with icons at each end.
private func slider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>,
                    format: @escaping (Double) -> String, low: String? = nil, high: String? = nil) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        HStack {
            Text(title)
            Spacer()
            Text(format(value.wrappedValue))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
        }
        Slider(value: value, in: range) {
            Text(title)
        } minimumValueLabel: {
            if let low { Image(systemName: low).foregroundStyle(.secondary) }
        } maximumValueLabel: {
            if let high { Image(systemName: high).foregroundStyle(.secondary) }
        }
    }
    .padding(.vertical, 2)
}

/// The icon tile iOS Settings uses: a white symbol on a coloured rounded square.
struct SettingsIcon: View {
    var symbol: String
    var color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// A row label with a `SettingsIcon`.
struct IconLabel: View {
    var title: String
    var symbol: String
    var color: Color

    init(_ title: String, symbol: String, color: Color) {
        self.title = title
        self.symbol = symbol
        self.color = color
    }

    var body: some View {
        Label { Text(title) } icon: { SettingsIcon(symbol: symbol, color: color) }
    }
}
