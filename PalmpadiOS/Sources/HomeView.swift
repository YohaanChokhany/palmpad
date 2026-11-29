import PalmpadKit
import SwiftUI

/// The home page (D14): every paired Mac with where it stands, and a way to pair another.
/// The app opens on the current Mac's trackpad; the control panel's Home button comes here,
/// and the connection stays up meanwhile, so the Mac's card is live.
struct HomeView: View {
    var session: Session
    var discovery: Discovery
    var open: (PairedMac) -> Void
    var add: () -> Void
    @State private var showingSettings = false
    @State private var renaming: PairedMac?
    @State private var forgetting: PairedMac?
    @State private var path: [CertificateFingerprint] = []

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(session.macs) { mac in
                        MacCard(mac: mac, session: session, discovery: discovery, open: { open(mac) })
                            .contextMenu { menu(for: mac) }
                    }
                    addButton
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Macs")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
            .navigationDestination(for: CertificateFingerprint.self) { id in
                MacDetailView(session: session, discovery: discovery, id: id, open: open)
            }
            .animation(.smooth, value: session.macs.map(\.id))
        }
        .sheet(isPresented: $showingSettings) {
            SheetPage(close: { showingSettings = false }) { SettingsView() }
        }
        .renameMacAlert(mac: $renaming) { mac, name in session.rename(mac, to: name) }
        .forgetMacConfirmation(isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                               name: forgetting?.displayName ?? "this Mac") {
            guard let forgetting else { return }
            session.forget(forgetting)
        }
    }

    @ViewBuilder
    private func menu(for mac: PairedMac) -> some View {
        Button { open(mac) } label: { Label("Open Trackpad", systemImage: "rectangle.and.hand.point.up.left") }
        Button { renaming = mac } label: { Label("Rename…", systemImage: "pencil") }
        if mac.id == session.currentID, session.isReady {
            Button { session.disconnectCurrent() } label: { Label("Disconnect", systemImage: "bolt.horizontal.circle") }
        }
        Button(role: .destructive) { forgetting = mac } label: { Label("Forget…", systemImage: "trash") }
    }

    private var addButton: some View {
        Button(action: add) {
            Label("Pair Another Mac", systemImage: "plus")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .groupedCard(corner: 28)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
    }
}

/// One Mac on the home page: its picture, name and status. Tap to open its trackpad; the
/// info button opens its detail page. While connected and playing, the compact Now Playing
/// card sits under it, the same card the trackpad shows.
private struct MacCard: View {
    var mac: PairedMac
    var session: Session
    var discovery: Discovery
    var open: () -> Void

    private var link: MacLink { MacLink(mac, session: session, discovery: discovery) }
    private var playing: Bool { (link == .connected || link == .direct) && session.nowPlaying != nil }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                MacImage(mac: mac, session: session)
                    .frame(width: 72, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(mac.displayName)
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        link.dot(size: 7)
                        Text(link.text)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    if let detail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                NavigationLink(value: mac.id) {
                    Image(systemName: "info.circle")
                        .font(.title3)
                        .frame(width: 36, height: 44)
                }
                .accessibilityLabel("Details")
            }
            .contentShape(.rect)
            .onTapGesture {
                Haptics.tap()
                open()
            }
            if playing {
                NowPlayingPanel(session: session, compact: true)
                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .top)))
            }
        }
        .padding(14)
        .groupedCard(corner: 28)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Open Trackpad", open)
        .animation(.smooth, value: link)
        .animation(.smooth, value: playing)
    }

    /// When it was last here while away, its model otherwise.
    private var detail: String? {
        if link == .away, let date = mac.lastConnected {
            return "Last connected " + date.formatted(.relative(presentation: .named))
        }
        return mac.info?.model
    }
}

/// Where a Mac stands, for its card and detail page.
enum MacLink: Equatable {
    case connected, direct, noReply, connecting, inUse, asleep, idle, disconnected, nearby, away

    init(_ mac: PairedMac, session: Session, discovery: Discovery) {
        let found = discovery.results.contains { $0.displayName == mac.name }
        guard mac.id == session.currentID, session.pendingInvite == nil else {
            self = found ? .nearby : .away
            return
        }
        if session.isReady { self = session.isResponsive ? (session.isDirect ? .direct : .connected) : .noReply }
        else if session.pausedForSleep { self = .asleep }
        else if session.pausedForIdle { self = .idle }
        else if session.paused == .inUse || session.paused == .takenOver { self = .inUse }
        else if session.pausedByMac || session.versionMismatch != nil { self = .disconnected }
        else if !found { self = .away }
        else { self = session.disconnectedByUser ? .disconnected : .connecting }
    }

    /// Connected, whether or not the Mac is answering right now.
    var isLive: Bool { self == .connected || self == .direct || self == .noReply }

    var text: String {
        switch self {
        case .connected: "Connected"
        case .direct: "Connected"
        case .noReply: "No reply"
        case .connecting: "Connecting…"
        case .asleep: "Asleep"
        case .idle: "Disconnected after inactivity"
        case .inUse: "In use by another iPhone"
        case .disconnected: "Disconnected"
        case .nearby: "Nearby"
        case .away: "Not on this network"
        }
    }

    /// The status dot; the AirDrop symbol over the direct link (D15).
    @ViewBuilder
    func dot(size: CGFloat) -> some View {
        if self == .direct {
            Image(systemName: Style.airDropSymbol)
                .font(.system(size: size * 1.75, weight: .semibold))
                .foregroundStyle(.tint)
        } else {
            Circle().fill(color).frame(width: size, height: size)
        }
    }

    var color: Color {
        switch self {
        case .connected, .direct: .green
        case .noReply: .orange
        default: Color(.tertiaryLabel)
        }
    }
}

extension View {
    /// "Rename Mac", wherever it's offered. The name is only for this phone.
    func renameMacAlert(mac: Binding<PairedMac?>, rename: @escaping (PairedMac, String) -> Void) -> some View {
        modifier(RenameMacAlert(mac: mac, rename: rename))
    }
}

private struct RenameMacAlert: ViewModifier {
    @Binding var mac: PairedMac?
    var rename: (PairedMac, String) -> Void
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert("Rename Mac", isPresented: Binding(get: { mac != nil }, set: { if !$0 { mac = nil } })) {
                TextField(mac?.name ?? "Name", text: $name)
                Button("Save") { if let mac { rename(mac, name) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Only on this iPhone. Leave it empty to use the Mac's own name.")
            }
            .onChange(of: mac?.id) { _, _ in name = mac?.nickname ?? "" }
    }
}
