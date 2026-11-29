import ActivityKit
import SwiftUI
import WidgetKit

@main
struct PalmpadWidgets: WidgetBundle {
    var body: some Widget {
        NowPlayingLiveActivity()
        MacWidget()
        OpenTrackpadControl()
        PlayPauseMacControl()
        LockMacControl()
        MacDisplayOffControl()
        SleepMacControl()
    }
}

/// Never runs here: iOS performs `LiveActivityIntent`s in the app. The app target has the real one.
enum MediaIntentHandler {
    static func perform(_ action: MediaAction) async {}
}

/// The Mac's Now Playing on the Lock Screen and in the Dynamic Island, laid out like the
/// iPhone's own player: artwork and title, a progress bar, then the transport buttons.
/// Live Activities take taps on buttons only, so there is no scrubbing; tapping anywhere
/// else opens the app, where the card has the scrubber.
struct NowPlayingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MacNowPlayingAttributes.self) { context in
            LockScreenPlayer(state: context.state, macName: context.attributes.macName)
                // The card's tint, at the card's strength (NowPlayingStyle).
                .activityBackgroundTint(NowPlayingStyle.activityBackground(tint: context.state.tint))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                // Artwork and title share one row, like the system player. Too wide for the
                // space beside the camera, so iOS puts the row below it, across the island.
                // The progress bar rides in the same region, tight under the title: in the
                // bottom region iOS left a wide gap above it and squeezed the buttons. The
                // expanded island has a fixed maximum height (taller buttons got cut off at
                // the bottom), so room for the buttons comes from this gap only.
                DynamicIslandExpandedRegion(.leading) {
                    VStack(spacing: 6) {
                        HStack(spacing: 12) {
                            // Smaller than the row's text height, so it clears the bar below;
                            // centred in the elapsed time's column.
                            Artwork(file: state.artworkFile, size: 36, corner: 8)
                                .frame(width: PlaybackProgress.leadingColumn)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(state.title).font(.headline).lineLimit(1)
                                Text(state.subtitle).font(.subheadline).foregroundStyle(.secondaryOnActivity).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            // Centred over the remaining time, as the artwork is over the elapsed.
                            PlayingIndicator(isPlaying: state.isPlaying)
                                .frame(width: PlaybackProgress.trailingColumn)
                        }
                        PlaybackProgress(state: state, inline: true)
                    }
                    .padding(.horizontal, 6)
                    .dynamicIsland(verticalPlacement: .belowIfTooWide)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Transport(state: state, size: 20, height: 34)
                        .padding(.horizontal, 6)
                }
            } compactLeading: {
                Artwork(file: state.artworkFile, size: 24, corner: 6, small: true)
            } compactTrailing: {
                PlayingIndicator(isPlaying: state.isPlaying)
            } minimal: {
                Artwork(file: state.artworkFile, size: 24, corner: 12, small: true)
            }
            .keylineTint(state.tintColor ?? .white)
        }
    }
}

private struct LockScreenPlayer: View {
    var state: MacNowPlayingAttributes.ContentState
    var macName: String

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Artwork(file: state.artworkFile, size: 48, corner: 10)
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.title).font(.headline).lineLimit(1)
                    Text(state.subtitle).font(.subheadline).foregroundStyle(.secondaryOnActivity).lineLimit(1)
                }
                Spacer(minLength: 0)
                Label(macName, systemImage: "laptopcomputer")
                    .labelStyle(.iconOnly)
                    .font(.subheadline)
                    .foregroundStyle(.secondaryOnActivity)
            }
            PlaybackProgress(state: state)
            Transport(state: state, size: 26, height: 40)
        }
        .foregroundStyle(.white)
        .padding(16)
    }
}

/// The progress bar and times. While playing, iOS advances both on its own from the start
/// and end dates, so they stay right without updates from the app.
private struct PlaybackProgress: View {
    var state: MacNowPlayingAttributes.ContentState
    /// Times beside the bar instead of under it, to save height in the Dynamic Island.
    var inline = false
    /// Inline column widths: the island's artwork, and room for "-1:02:05".
    static let leadingColumn: CGFloat = 44
    static let trailingColumn: CGFloat = 52

    var body: some View {
        if let duration = state.duration, duration > 0 {
            let start = state.startDate
            let range = start...start.addingTimeInterval(duration)
            // Always a timer bar: a plain `ProgressView(value:)` lays out at a different
            // height, so the rows moved on every play/pause (seen on the device twice). While
            // paused the timer runs over about 30 years instead, starting so that it sits at
            // the paused fraction; it moves by about a billionth per second, which is still.
            let bar = ProgressView(timerInterval: state.isPlaying ? range : Self.frozenRange(state, duration),
                                   countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
            .progressViewStyle(.linear)
            .tint(.white.opacity(NowPlayingStyle.progressFillOpacity))
            // A timer text always takes the full width it's offered and draws from its leading
            // edge, so each gets a fixed share of the row and its own alignment.
            let elapsed = Group {
                if state.isPlaying {
                    Text(timerInterval: range, countsDown: false)
                } else {
                    // Plain text while paused: timer texts in a Live Activity kept running.
                    Text(NowPlayingStyle.time(state.elapsed))
                }
            }
            let remaining = Group {
                if state.isPlaying {
                    Text(NowPlayingStyle.minus) + Text(timerInterval: range, countsDown: true)
                } else {
                    Text(NowPlayingStyle.minus + NowPlayingStyle.time(duration - state.elapsed))
                }
            }
            Group {
                if inline {
                    // Each time is centred in a column: the elapsed under the artwork (same
                    // width), the remaining under the playing indicator (framed to match).
                    HStack(spacing: 8) {
                        elapsed.multilineTextAlignment(.center).frame(width: Self.leadingColumn)
                        bar
                        remaining.multilineTextAlignment(.center).frame(width: Self.trailingColumn)
                    }
                } else {
                    VStack(spacing: 3) {
                        bar
                        HStack(spacing: 0) {
                            elapsed.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                            remaining.multilineTextAlignment(.trailing).frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondaryOnActivity)
        } else {
            HStack(spacing: 4) {
                Image(systemName: "dot.radiowaves.left.and.right")
                Text("Live")
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondaryOnActivity)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// A timer range long enough to look stopped, positioned at the paused fraction.
    static func frozenRange(_ state: MacNowPlayingAttributes.ContentState, _ duration: Double) -> ClosedRange<Date> {
        let length: TimeInterval = 1_000_000_000
        let fraction = min(max(state.elapsed / duration, 0), 1)
        let start = state.positionDate.addingTimeInterval(-fraction * length)
        return start...start.addingTimeInterval(length)
    }
}

private struct Transport: View {
    var state: MacNowPlayingAttributes.ContentState
    var size: CGFloat
    var height: CGFloat

    var body: some View {
        // The card's row (MediaAction.row), spread evenly.
        HStack {
            Spacer()
            ForEach(MediaAction.row(for: state.controls), id: \.self) { action in
                button(action)
                Spacer()
            }
        }
    }

    private func button(_ action: MediaAction) -> some View {
        Button(intent: MediaControlIntent(action)) {
            Image(systemName: action.symbol(playing: state.isPlaying))
                .font(.system(size: size * (action.isMain ? 1.25 : 1), weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 52, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.label(playing: state.isPlaying))
    }
}

private struct Artwork: View {
    var file: String?
    var size: CGFloat
    var corner: CGFloat
    /// The 72 px copy, for the compact and minimal island.
    var small = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        let name = file.map { small ? SharedArtwork.smallFile(for: $0) : $0 }
        Group {
            if let name, let url = SharedArtwork.url(for: name), let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: NowPlayingStyle.placeholderSymbol)
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(.secondaryOnActivity)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.white.opacity(0.15))
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
    }
}

/// Animated bars while playing, like the system's own indicator.
private struct PlayingIndicator: View {
    var isPlaying: Bool

    var body: some View {
        Image(systemName: NowPlayingStyle.indicatorSymbol(playing: isPlaying))
            .font(.system(size: 14, weight: .semibold))
            .symbolEffect(.variableColor.iterative, isActive: isPlaying)
            .foregroundStyle(.white)
    }
}

private extension ShapeStyle where Self == Color {
    static var secondaryOnActivity: Color { .white.opacity(NowPlayingStyle.activitySecondaryOpacity) }
}

private extension MacNowPlayingAttributes.ContentState {
    /// The artwork's colour as it is, for the Dynamic Island's outline.
    var tintColor: Color? {
        guard let tint, tint.count == 3 else { return nil }
        return Color(red: tint[0], green: tint[1], blue: tint[2])
    }
}
