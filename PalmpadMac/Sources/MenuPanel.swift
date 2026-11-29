import AppKit
import SwiftUI

/// The app: a menu bar item whose panel is `MenuPanel` (D21). `AppDelegate` still starts the
/// server and owns everything else; `LSUIElement` keeps the app out of the Dock.
@main
struct PalmpadMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(model: appDelegate.model)
        } label: {
            MenuBarIcon(model: appDelegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The app's icon as a menu bar icon (2026-11-29): its rounded square solid, with the
/// trackpad's outline, the touch dot, a ripple and the pointer cut out, as a template so macOS tints it like the other menu bar
/// icons (white on a dark bar). A template is one colour, so the state is a shape on its
/// corner: a dot while a phone is connected, a ring when something needs fixing, and the
/// whole icon faint while remote control is off.
private struct MenuBarIcon: View {
    var model: HelperModel

    var body: some View {
        Image(nsImage: Self.image(badge: badge, faint: model.state == .paused))
            .accessibilityLabel("Palmpad")
    }

    enum Badge { case none, dot, ring }

    private var badge: Badge {
        if model.state == .paused { return .none }
        if !model.problems.isEmpty { return .ring }
        return model.state == .connected ? .dot : .none
    }

    static func image(badge: Badge, faint: Bool) -> NSImage {
        let size: CGFloat = 18
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            guard let context = NSGraphicsContext.current else { return false }
            let side = size * 16 / 18
            let box = NSRect(x: 0, y: (size - side) / 2, width: side, height: side)
            NSColor.black.withAlphaComponent(faint ? 0.4 : 1).setFill()
            NSBezierPath(roundedRect: box, xRadius: side * 0.225, yRadius: side * 0.225).fill()

            // The icon's pad outline, touch dot and pointer (on its 1024-point canvas,
            // `AppIcon.icon`), cut out of the square. The pointer gets a solid edge first, so it
            // stands apart where it crosses the pad's outline.
            let scale = side / 1024
            func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                NSPoint(x: box.minX + x * scale, y: box.minY + y * scale)
            }
            NSColor.black.setFill()
            NSColor.black.setStroke()
            context.compositingOperation = .destinationOut
            let pad = NSBezierPath(roundedRect: NSRect(x: box.minX + 170 * scale, y: box.minY + 230 * scale,
                                                       width: 684 * scale, height: 564 * scale),
                                   xRadius: 110 * scale, yRadius: 110 * scale)
            pad.lineWidth = 64 * scale
            pad.stroke()
            let centre = point(470, 470), radius = 90 * scale
            NSBezierPath(ovalIn: NSRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius)).fill()
            // The ripple, thicker than the app icon's so it survives 16 points.
            let ripple = NSBezierPath(ovalIn: NSRect(x: centre.x - 175 * scale, y: centre.y - 175 * scale,
                                                     width: 350 * scale, height: 350 * scale))
            ripple.lineWidth = 44 * scale
            ripple.stroke()
            let pointer = NSBezierPath()
            let corners: [(CGFloat, CGFloat)] = [(470, 470), (470, 834), (554.5, 756), (606.5, 879.5),
                                                 (658.5, 857.4), (607.8, 737.8), (723.5, 737.8)]
            pointer.move(to: point(corners[0].0, corners[0].1))
            for corner in corners.dropFirst() { pointer.line(to: point(corner.0, corner.1)) }
            pointer.close()
            pointer.lineJoinStyle = .round
            context.compositingOperation = .sourceOver
            pointer.lineWidth = 90 * scale
            pointer.stroke()
            context.compositingOperation = .destinationOut
            pointer.lineWidth = 26 * scale
            pointer.fill()
            pointer.stroke()

            if badge != .none {
                let diameter = size * 0.36
                let dot = NSRect(x: size - diameter, y: size - diameter, width: diameter, height: diameter)
                // A gap around the badge, then the badge itself.
                NSBezierPath(ovalIn: dot.insetBy(dx: -1.2, dy: -1.2)).fill()
                context.compositingOperation = .sourceOver
                if badge == .dot {
                    NSBezierPath(ovalIn: dot).fill()
                } else {
                    let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.8, dy: 0.8))
                    ring.lineWidth = 1.5
                    ring.stroke()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// The menu bar panel, in the iPhone app's look and words: this Mac and who's connected,
/// a card per connected phone (with Disconnect), anything that needs fixing, the remote-
/// control switch with Pause for 1 Hour, and pairing.
struct MenuPanel: View {
    @Bindable var model: HelperModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            ForEach(model.phones) { phone in phoneCard(phone) }
            if !model.problems.isEmpty {
                VStack(spacing: 8) {
                    ForEach(model.problems) { problem in problemRow(problem) }
                }
            }
            switchCard
            if model.paired.isEmpty {
                Button {
                    closePanel()
                    model.actions.pair()
                } label: {
                    Label("Pair iPhone…", systemImage: "qrcode")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.glass)
                .disabled(!model.enabled)
            }
            VStack(spacing: 2) {
                if !model.paired.isEmpty {
                    PanelRow(title: "Pair Another iPhone…", symbol: "qrcode") {
                        closePanel()
                        model.actions.pair()
                    }
                    .disabled(!model.enabled)
                }
                PanelRow(title: "Settings…", symbol: "gearshape") {
                    closePanel()
                    model.actions.openSettings()
                }
                PanelRow(title: "Quit Palmpad", symbol: "power") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 320)
        // Permissions can change in System Settings while the panel is open.
        .task {
            while !Task.isCancelled {
                model.refreshChecks()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .animation(.smooth, value: model.problems.map(\.id))
        .animation(.smooth, value: model.phones.map(\.id))
        .animation(.smooth, value: model.state)
    }

    // MARK: Header

    /// Edge to edge, no card: the Mac's picture at the left margin, its state under its name.
    private var header: some View {
        HStack(spacing: 12) {
            if let picture = model.macPicture {
                Image(nsImage: picture)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 56, height: 44)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(model.macName)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    statusMark
                    Text(statusText)
                        .lineLimit(2)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The iPhone's marks: a green dot when connected, the AirDrop symbol over the direct
    /// link, grey otherwise, orange when it can't listen.
    @ViewBuilder
    private var statusMark: some View {
        if model.state == .connected && model.allDirect {
            Image(systemName: "dot.radiowaves.up.forward")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tint)
                .accessibilityLabel("Over AirDrop")
        } else {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
        }
    }

    private var dotColor: Color {
        switch model.state {
        case .connected: .green
        case .failed: .orange
        case .paused, .ready: Color(nsColor: .tertiaryLabelColor)
        }
    }

    private var statusText: String {
        switch model.state {
        case .paused:
            if let until = model.pausedUntil {
                return "Paused until \(until.formatted(date: .omitted, time: .shortened))"
            }
            return "Remote control is off"
        case .failed:
            return "Can't accept connections"
        case .connected:
            return model.phones.count > 1 ? "\(model.phones.count) iPhones connected" : "Connected"
        case .ready:
            if model.paired.isEmpty { return "No iPhone paired yet" }
            return "Ready for " + model.paired.map(\.name).formatted(.list(type: .or))
        }
    }

    // MARK: Cards

    /// A connected phone: how it's linked, its round trip, how long it's been on, Disconnect.
    private func phoneCard(_ phone: ConnectedPhone) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone.gen3")
                .font(.system(size: 22))
                .foregroundStyle(.tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(phone.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    HStack(spacing: 4) {
                        if phone.direct {
                            Image(systemName: "dot.radiowaves.up.forward")
                        }
                        Text(details(phone))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Disconnect") { model.actions.disconnect(phone.fingerprint) }
                .controlSize(.small)
                .buttonStyle(.glass)
        }
        .padding(10)
        .background(.quinary, in: .rect(cornerRadius: 12, style: .continuous))
        .transition(.opacity)
    }

    private func details(_ phone: ConnectedPhone) -> String {
        var parts = [phone.direct ? "AirDrop" : "Wi-Fi"]
        if let rtt = phone.roundTripMs { parts.append(String(format: "%.0f ms", rtt)) }
        let minutes = Int(Date().timeIntervalSince(phone.since) / 60)
        parts.append(minutes < 1 ? "just now" : minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min")
        return parts.joined(separator: " · ")
    }

    private func problemRow(_ problem: HelperModel.Problem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(problem.text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(problem.fixTitle) {
                if problem.id != "version" { closePanel() }
                problem.fix()
            }
            .controlSize(.small)
            .buttonStyle(.glassProminent)
        }
        .padding(10)
        .background(.quinary, in: .rect(cornerRadius: 12, style: .continuous))
        .transition(.opacity)
    }

    /// The switch, and under it Pause for 1 Hour (or when it comes back on).
    private var switchCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { model.enabled }, set: { model.setEnabled($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow remote control")
                    Text(switchDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, model.enabled ? 0 : 10)
            if model.enabled {
                Divider()
                    .padding(.leading, 10)
                PanelRow(title: "Pause for 1 Hour", symbol: "pause.circle") { model.pause(for: 3600) }
                    .padding(.horizontal, 2)
                    .padding(.bottom, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quinary, in: .rect(cornerRadius: 12, style: .continuous))
    }

    private var switchDetail: String {
        if model.enabled { return "Paired iPhones can connect." }
        if let until = model.pausedUntil {
            return "Back on at \(until.formatted(date: .omitted, time: .shortened))."
        }
        return "Every iPhone is disconnected."
    }

    /// The panel stays open while a window it opened comes up; close it first.
    private func closePanel() {
        NSApp.keyWindow?.orderOut(nil)
    }
}

/// A full-width row in the panel, highlighted under the pointer like a menu item.
private struct PanelRow: View {
    var title: String
    var symbol: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(.rect)
                .background(hovering ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear),
                            in: .rect(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
