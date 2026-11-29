import PalmpadKit
import SwiftUI

/// One Mac's page (D14): its picture and status, the full Now Playing card and quick
/// controls while connected, then what it last reported (model, macOS, battery, helper
/// version), whether the helper has what it needs, and the certificate this phone trusts.
/// Away from the Mac it shows the last report. Pushed from the home page, or a sheet from
/// the control panel's info button.
struct MacDetailView: View {
    var session: Session
    var discovery: Discovery
    var id: CertificateFingerprint
    /// Opens its trackpad. Nil from the trackpad itself, where there's nothing to open.
    var open: ((PairedMac) -> Void)?
    @State private var renaming: PairedMac?
    @State private var forgetting = false
    @Environment(\.dismiss) private var dismiss

    private var mac: PairedMac? { session.macs.first { $0.id == id } }

    var body: some View {
        if let mac {
            page(mac)
                .renameMacAlert(mac: $renaming) { mac, name in session.rename(mac, to: name) }
                .forgetMacConfirmation(isPresented: $forgetting, name: mac.displayName) {
                    session.forget(mac)
                    dismiss()
                }
        } else {
            ContentUnavailableView("Forgotten", systemImage: "laptopcomputer.slash")
        }
    }

    private func page(_ mac: PairedMac) -> some View {
        let link = MacLink(mac, session: session, discovery: discovery)
        let live = link.isLive
        let info = live ? session.macInfo ?? mac.info : mac.info
        return List {
            Section {
                header(mac, link: link, info: info)
            }
            .listRowBackground(Color.clear)

            if live, session.nowPlaying != nil {
                Section {
                    NowPlayingPanel(session: session, compact: false)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            if open != nil || live {
                Section {
                    if let open {
                        Button { open(mac) } label: {
                            Label(live ? "Open Trackpad" : link == .asleep ? "Wake and Open" : "Connect",
                                  systemImage: "rectangle.and.hand.point.up.left")
                        }
                    }
                    if live { controls }
                }
            }

            if let info {
                about(mac, info: info, live: live)
                permissions(info)
            } else {
                Section {
                    Text("Connect once to see this Mac's model, battery and permissions.")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                LabeledContent("Certificate") {
                    Text("\(mac.fingerprint)")
                        .font(.caption.monospaced())
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
            } footer: {
                Text("This iPhone trusts only this certificate, the one in the code you scanned when pairing. It matches the fingerprint the Mac showed then.")
            }

            Section {
                Button { renaming = mac } label: { Label("Rename…", systemImage: "pencil") }
                if mac.id == session.currentID, session.isReady {
                    Button { session.disconnectCurrent() } label: {
                        Label("Disconnect", systemImage: "bolt.horizontal.circle")
                    }
                }
                Button(role: .destructive) { forgetting = true } label: {
                    Label("Forget This Mac", systemImage: "trash")
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(mac.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .animation(.smooth, value: link)
        .animation(.smooth, value: session.nowPlaying == nil)
    }

    private func header(_ mac: PairedMac, link: MacLink, info: MacInfo?) -> some View {
        VStack(spacing: 8) {
            MacImage(mac: mac, session: session)
                .frame(maxWidth: 240, maxHeight: 140)
                .padding(.bottom, 8)
            Text(mac.displayName)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            if let model = info?.model {
                Text(model).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                link.dot(size: 8)
                Text(link.text)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    /// The control panel's power buttons, for when the trackpad isn't needed.
    @ViewBuilder
    private var controls: some View {
        let displayOff = session.macState?.displayOff == true
        Button { session.sendMac(.lock) } label: { Label("Lock", systemImage: "lock.fill") }
        Button { session.sendMac(displayOff ? .wake : .displayOff) } label: {
            Label(displayOff ? "Turn Display On" : "Turn Display Off", systemImage: "display")
        }
        Button { session.sendMac(.sleep) } label: { Label("Sleep", systemImage: "moon.fill") }
    }

    /// The footer only exists away from the Mac: an empty footer still takes its space.
    @ViewBuilder
    private func about(_ mac: PairedMac, info: MacInfo, live: Bool) -> some View {
        if !live, let date = mac.lastConnected {
            Section {
                aboutRows(info, live: live)
            } header: {
                Text("About")
            } footer: {
                Text("As of the last connection, \(date.formatted(.relative(presentation: .named))).")
            }
        } else {
            Section {
                aboutRows(info, live: live)
            } header: {
                Text("About")
            }
        }
    }

    @ViewBuilder
    private func aboutRows(_ info: MacInfo, live: Bool) -> some View {
        LabeledContent("Model", value: info.model)
        if info.model != info.modelIdentifier {
            LabeledContent("Identifier", value: info.modelIdentifier)
        }
        LabeledContent("Software", value: info.systemVersion)
        if let battery = info.battery {
            // The symbol inline in the text: a `Label` here made the row hundreds of points tall.
            LabeledContent("Battery") {
                Text("\(Image(systemName: battery.symbol))  \(battery.text)")
            }
        }
        LabeledContent("Helper", value: info.helperVersion)
        if live, let rtt = session.lastRoundTripMs {
            LabeledContent("Latency", value: String(format: "%.0f ms", rtt))
        }
    }

    private func permissions(_ info: MacInfo) -> some View {
        Section {
            ForEach(info.permissions) { permission in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: permission.state.symbol)
                        .foregroundStyle(permission.state.color)
                        .font(.body.weight(.semibold))
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(permission.name)
                        if !permission.detail.isEmpty {
                            Text(permission.detail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("On the Mac")
        }
    }
}

private extension MacInfo.Battery {
    var text: String {
        let percent = "\(Int((level * 100).rounded()))%"
        if charging { return percent + ", charging" }
        return pluggedIn ? percent + ", plugged in" : percent
    }

    var symbol: String {
        if charging { return "battery.100percent.bolt" }
        return switch level {
        case ..<0.13: "battery.0percent"
        case ..<0.38: "battery.25percent"
        case ..<0.63: "battery.50percent"
        case ..<0.88: "battery.75percent"
        default: "battery.100percent"
        }
    }
}

private extension MacInfo.Permission.State {
    var symbol: String {
        switch self {
        case .granted: "checkmark.circle.fill"
        case .denied: "exclamationmark.triangle.fill"
        case .unknown: "questionmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .granted: .green
        case .denied: .orange
        case .unknown: .secondary
        }
    }
}
