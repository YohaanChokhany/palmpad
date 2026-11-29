import SwiftUI

/// Picks the screen. The app opens on the current Mac: a connecting screen while it's being
/// reached, then the trackpad. The home page (D14) is one tap away from either, and is
/// where the app lands with no current Mac. Pairing is the whole screen on first run, and a
/// sheet when pairing another Mac (from the home page, or a code from the Camera app).
struct ContentView: View {
    // `@State` gives the view ownership of these objects across re-renders.
    @State private var discovery = Discovery.shared
    @State private var session = Session.shared
    /// On the home page, over the current Mac. The connection stays up meanwhile.
    @State private var atHome = false
    /// The pairing sheet: pairing another Mac.
    @State private var addingMac = false
    /// The connection dropped while on the trackpad and is being made again (Wi-Fi went, so
    /// the direct link takes over): the trackpad stays, saying "Reconnecting…", for up to
    /// `reconnectHold` before the connecting screen takes over.
    @State private var holding = false
    @State private var holdGeneration = 0
    private static let reconnectHold: TimeInterval = 5
    @Environment(\.scenePhase) private var scenePhase

    private enum Screen: Hashable { case pairing, home, connecting, trackpad }

    private var screen: Screen {
        if session.macs.isEmpty { return .pairing }
        guard session.currentMac != nil, !atHome else { return .home }
        return session.isReady || holding ? .trackpad : .connecting
    }

    var body: some View {
        ZStack {
            switch screen {
            case .pairing:
                PairingView(session: session, discovery: discovery)
                    .transition(.opacity)
            case .home:
                HomeView(session: session, discovery: discovery, open: open, add: { addingMac = true })
                    .transition(.opacity)
            case .connecting:
                if let mac = session.currentMac {
                    ConnectingView(session: session, discovery: discovery, mac: mac, goHome: goHome)
                        .transition(.opacity)
                }
            case .trackpad:
                TrackpadScreen(session: session, discovery: discovery, goHome: goHome)
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.35), value: screen)
        // Closing the sheet mid-pairing gives up on that code and goes back to the Mac.
        .sheet(isPresented: $addingMac, onDismiss: session.cancelPairing) {
            PairingView(session: session, discovery: discovery, close: { addingMac = false })
        }
        // A code from the Camera app while Macs are paired: show its progress in the sheet.
        .onChange(of: session.pendingInvite != nil) { _, pairing in
            if pairing, !session.macs.isEmpty { addingMac = true }
        }
        .onAppear { discovery.start() }
        // Fires when Bonjour results change; connects as soon as the target Mac appears.
        .onChange(of: discovery.results) { _, results in session.connectIfPossible(results: results) }
        // The Camera app opens palmpad://pair?... URLs here.
        .onOpenURL { url in
            #if DEBUG
            // Testing which Settings links open from inside an app: palmpad://open?u=<link>.
            if url.host == "open", let link = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "u" })?.value, let target = URL(string: link) {
                UIApplication.shared.open(target)
                return
            }
            #endif
            session.handle(url: url, results: discovery.results)
        }
        // "Open Trackpad" from Shortcuts, Siri or a control.
        .onChange(of: session.trackpadRequests) { _, _ in
            addingMac = false
            atHome = false
        }
        // A new Mac is paired: straight to its trackpad.
        .onChange(of: session.pairings) { _, _ in
            addingMac = false
            atHome = false
        }
        // Back in the foreground: restart the Live Activity if iOS ended it, and catch up.
        .onChange(of: scenePhase) { _, phase in
            DebugLog.write("scene \(phase)")
            guard phase == .active else { return }
            session.retryNow()
            NowPlayingActivity.shared.sync()
        }
        .onChange(of: session.currentID) { _, _ in NowPlayingActivity.shared.sync() }
        .onChange(of: screen) { _, screen in DebugLog.write("screen \(screen)") }
        .onChange(of: session.isReady) { wasReady, ready in
            holdGeneration += 1
            // Only an unplanned drop: sleep, idle and Disconnect have their own screens.
            // (`screen` already reads the drop, so ask whether the trackpad was up.)
            guard wasReady, !ready, !atHome, session.currentMac != nil, session.paused == nil,
                  !session.disconnectedByUser else {
                holding = false
                return
            }
            holding = true
            let generation = holdGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.reconnectHold) {
                if generation == holdGeneration { holding = false }
            }
        }
    }

    private func open(_ mac: PairedMac) {
        session.open(mac)
        atHome = false
    }

    private func goHome() { atHome = true }

}
