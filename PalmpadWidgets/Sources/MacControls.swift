import AppIntents
import SwiftUI
import WidgetKit

/// Never runs here: iOS performs these intents in the app, which has the real handler.
enum MacActionHandler {
    static func perform(_ action: MacQuickAction) async throws {}
    static func openTrackpad() async {}
}

// MARK: - Controls

// Control Center, the Lock Screen's buttons and the Action button (2026-11-29). Each is one
// tap: the app wakes in the background, reaches the Mac and sends the command.

struct OpenTrackpadControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.palmpad.control.trackpad") {
            ControlWidgetButton(action: OpenTrackpadIntent()) {
                Label("Mac Trackpad", systemImage: "rectangle.and.hand.point.up.left")
            }
        }
        .displayName("Mac Trackpad")
        .description("Opens the trackpad for your Mac.")
    }
}

/// One Mac action as a control.
private func macActionControl(_ action: MacQuickAction, _ name: String) -> some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: "com.palmpad.control.\(action.rawValue)") {
        ControlWidgetButton(action: MacActionIntent(action)) {
            Label(name, systemImage: action.symbol)
        }
    }
    .displayName(LocalizedStringResource(stringLiteral: name))
    .description(LocalizedStringResource(stringLiteral: "\(name), in one tap."))
}

struct PlayPauseMacControl: ControlWidget {
    var body: some ControlWidgetConfiguration { macActionControl(.playPause, "Play/Pause Mac") }
}

struct LockMacControl: ControlWidget {
    var body: some ControlWidgetConfiguration { macActionControl(.lock, "Lock Mac") }
}

struct MacDisplayOffControl: ControlWidget {
    var body: some ControlWidgetConfiguration { macActionControl(.displayOff, "Mac Display Off") }
}

struct SleepMacControl: ControlWidget {
    var body: some ControlWidgetConfiguration { macActionControl(.sleep, "Sleep Mac") }
}

// MARK: - Home Screen widget

/// The Mac's quick actions on the Home Screen: open the trackpad, play or pause, lock, and
/// display off. Small: the four as a grid; medium: in a row under the Mac's name.
struct MacWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.palmpad.widget.mac", provider: MacWidgetProvider()) { entry in
            MacWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Mac")
        .description("Open the trackpad or control your Mac in one tap.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct MacWidgetEntry: TimelineEntry {
    let date: Date
    let macName: String?
}

struct MacWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> MacWidgetEntry { MacWidgetEntry(date: .now, macName: "Mac") }

    func getSnapshot(in context: Context, completion: @escaping (MacWidgetEntry) -> Void) {
        completion(MacWidgetEntry(date: .now, macName: SharedMacName.value ?? "Mac"))
    }

    // The name changes only when the app says so (it reloads the timeline).
    func getTimeline(in context: Context, completion: @escaping (Timeline<MacWidgetEntry>) -> Void) {
        completion(Timeline(entries: [MacWidgetEntry(date: .now, macName: SharedMacName.value)], policy: .never))
    }
}

struct MacWidgetView: View {
    let entry: MacWidgetEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let name = entry.macName {
            VStack(alignment: .leading, spacing: 10) {
                Label(name, systemImage: "laptopcomputer")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                if family == .systemSmall {
                    Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                        GridRow { trackpadButton; actionButton(.playPause) }
                        GridRow { actionButton(.lock); actionButton(.displayOff) }
                    }
                } else {
                    HStack(spacing: 8) {
                        trackpadButton
                        actionButton(.playPause)
                        actionButton(.lock)
                        actionButton(.displayOff)
                    }
                }
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "laptopcomputer.and.iphone").font(.title2)
                Text("Pair a Mac in Palmpad").font(.footnote).multilineTextAlignment(.center)
            }
            .foregroundStyle(.secondary)
        }
    }

    private var trackpadButton: some View {
        Button(intent: OpenTrackpadIntent()) {
            tile("rectangle.and.hand.point.up.left", "Trackpad")
        }
        .buttonStyle(.plain)
    }

    private func actionButton(_ action: MacQuickAction) -> some View {
        Button(intent: MacActionIntent(action)) {
            tile(action.symbol, action.shortTitle)
        }
        .buttonStyle(.plain)
    }

    private func tile(_ symbol: String, _ title: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
            if family != .systemSmall {
                Text(title).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.fill.secondary, in: .rect(cornerRadius: 14, style: .continuous))
        .accessibilityLabel(title)
    }
}
