import PalmpadKit
import SwiftUI

/// Paired, but not connected. One layout for every reason (redesigned 2026-11-29): the
/// Mac's picture and name, what's going on in one line, a sentence on why, and at most one
/// button. While it's simply connecting it stays calm, with no button and a hint only if
/// it's taking a while; the other states wait for the user and say what the button does.
struct ConnectingView: View {
    var session: Session
    var discovery: Discovery
    var mac: PairedMac
    var goHome: () -> Void
    @State private var showingSettings = false
    /// Set after `hintDelay` on this screen.
    @State private var slow = false
    private static let hintDelay: Duration = .seconds(15)

    private var found: Bool { discovery.results.contains { $0.displayName == mac.name } }

    /// What the page says and offers.
    private struct Status: Equatable {
        var headline: String
        var detail: String?
        var busy = false
        var button: String?
        var symbol = "arrow.clockwise"
    }

    private var status: Status {
        let other = session.otherPhone ?? "another iPhone"
        if let macVersion = session.versionMismatch {
            let phoneOlder = macVersion > PalmpadKit.protocolVersion
            return Status(headline: phoneOlder ? "Update this app" : "Update the helper on your Mac",
                          detail: phoneOlder
                              ? "The Mac's helper is newer than this app. Rebuild and reinstall the iPhone app from Xcode."
                              : "This app is newer than the Mac's helper. Rebuild and reinstall Palmpad.",
                          button: "Try Again")
        }
        switch session.paused {
        case .inUse:
            return Status(headline: "In use by \(other)",
                          detail: "One iPhone can use this Mac at a time. Using it here disconnects \(other).",
                          button: "Use Here Instead", symbol: "iphone.gen3")
        case .takenOver:
            return Status(headline: "\(other) took over",
                          detail: "One iPhone can use this Mac at a time.",
                          button: "Use Here Instead", symbol: "iphone.gen3")
        case .disconnectedByMac:
            return Status(headline: "Disconnected from the Mac",
                          detail: "Someone at the Mac disconnected this iPhone.",
                          button: "Reconnect")
        case .sleep:
            return Status(headline: "Asleep", detail: "Waking it reconnects.", button: "Wake", symbol: "sun.max.fill")
        case .idle:
            let after = session.idleMinutes.map { "after \($0) minutes without use" } ?? "after a while without use"
            return Status(headline: "Disconnected \(after)", detail: "The Mac hangs up on an unused iPhone to save battery.",
                          button: "Reconnect")
        case nil:
            return Status(headline: found ? "Connecting…" : "Looking for your Mac…",
                          detail: slow ? "Make sure Palmpad is running on \(mac.name), and that Wi-Fi is on." : nil,
                          busy: true)
        }
    }

    var body: some View {
        let status = status
        NavigationStack {
            VStack(spacing: 0) {
                Spacer()
                MacImage(mac: mac, session: session)
                    .frame(maxWidth: 220, maxHeight: 132)
                    .padding(.bottom, 24)
                Text(mac.displayName)
                    .font(.title.bold())
                    .multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    if status.busy { ProgressView() }
                    Text(status.headline)
                        .contentTransition(.opacity)
                }
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
                .padding(.horizontal, 32)
                if let detail = status.detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 12)
                        .padding(.horizontal, 40)
                        .transition(.opacity)
                }
                if let button = status.button {
                    Button(action: act) {
                        Label(button, systemImage: status.symbol)
                            .font(.headline)
                            .padding(.horizontal, 28)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.glassProminent)
                    .padding(.top, 24)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .task {
                try? await Task.sleep(for: Self.hintDelay)
                slow = true
            }
            .animation(.smooth, value: status)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: goHome) { Label("Home", systemImage: "house") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
        }
        .sheet(isPresented: $showingSettings) {
            SheetPage(close: { showingSettings = false }) { SettingsView() }
        }
    }

    private func act() {
        switch session.paused {
        case .inUse, .takenOver: session.takeOver()
        default: session.resume()
        }
    }
}
