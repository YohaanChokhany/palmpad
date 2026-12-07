import Foundation
import PalmpadKit
import Network

/// One connected phone, for the menu bar's cards (D21).
struct ConnectedPhone: Equatable, Identifiable {
    let fingerprint: CertificateFingerprint
    let name: String
    let direct: Bool
    let since: Date
    let roundTripMs: Double?
    var id: CertificateFingerprint { fingerprint }
}

/// Bonjour-advertised mutual-TLS listener (design doc 5.5).
///
/// A phone gets through the TLS handshake only if its certificate fingerprint is paired,
/// or while the pairing window is open. In the second case the connection may send exactly
/// one thing, a `pairRequest` with the QR token; anything else closes it.
///
/// All state lives on `queue` (including the TLS verify callback); UI callbacks hop to main.
final class HelperServer {
    var onStatus: ((String) -> Void)?
    var onActivity: ((String) -> Void)?
    var onPairedDevicesChanged: (([PairedDevice]) -> Void)?
    /// Called when the pairing window closes: the paired phone's name, or nil on expiry/cancel.
    var onPairingClosed: ((String?) -> Void)?
    /// A paired phone finished its first hello on a new connection: its paired name and fingerprint.
    var onPhoneConnected: ((String, CertificateFingerprint) -> Void)?
    /// Fingerprints of the paired phones connected right now.
    var onConnectedChanged: ((Set<CertificateFingerprint>) -> Void)?
    /// The connected phones in detail, for the menu bar's cards (D21): on every connect and
    /// disconnect, and every few seconds while any is connected. Called on main.
    var onPhonesChanged: (([ConnectedPhone]) -> Void)?
    /// This Mac's certificate fingerprint, once its identity is loaded (Settings, About).
    var onFingerprint: ((CertificateFingerprint) -> Void)?
    /// A phone on another protocol version tried to connect: its name and version.
    var onVersionMismatch: ((String, Int) -> Void)?

    private static let identityLabel = "palmpad.helper.identity"
    static let pairingWindow: TimeInterval = 5 * 60
    /// 0 means never. Set from the preferences window.
    private var idleMinutes = 0
    private var idleTimer: DispatchSourceTimer?

    private let queue = DispatchQueue(label: "palmpad.helper.server")
    private let macName = Host.current().localizedName ?? "Mac"
    private var identity: DeviceIdentity?
    private var listener: NWListener?
    private var peers: [ObjectIdentifier: Peer] = [:]
    private var paired: [PairedDevice] = PairedDeviceStore.load()
    private var invite: PairingInvite?
    private var inviteExpiry = Date.distantPast
    private lazy var injector = InputInjector(queue: queue)
    private let keys = KeyInjector()
    private lazy var gestures = GesturePerformer(keys: keys, queue: queue)
    // Now Playing card (design doc 5.7): both run only while a phone is subscribed.
    private lazy var nowPlaying: NowPlayingMonitor = {
        let monitor = NowPlayingMonitor(queue: queue)
        monitor.onNowPlaying = { [weak self] item in self?.broadcastMedia(.nowPlaying(item)) }
        monitor.onImage = { [weak self] image in self?.broadcastMedia(.image(image)) }
        return monitor
    }()
    private lazy var controls: MacControls = {
        let controls = MacControls(queue: queue)
        controls.onChange = { [weak self] in self?.broadcastMacState() }
        return controls
    }()
    /// The home page's view of this Mac (D14); the last report, for phones that connect later.
    private var macInfo: MacInfo?
    /// The Mac state report due after a control panel command.
    private var macStateReport: DispatchWorkItem?
    private lazy var info: MacInfoReporter = {
        let reporter = MacInfoReporter()
        reporter.onChange = { [weak self] info in
            self?.queue.async {
                guard let self else { return }
                self.macInfo = info
                self.connectedPeers.forEach { $0.connection.send(.macInfo(info)) }
            }
        }
        return reporter
    }()
    private lazy var audio: AudioController = {
        let audio = AudioController()
        // Reports arrive on the audio queue; peers live on this one.
        audio.onChange = { [weak self] state in self?.queue.async { self?.broadcastMedia(.audio(state)) } }
        return audio
    }()

    private final class Peer {
        let connection: FramedConnection
        var fingerprint: CertificateFingerprint?
        var authorized = false
        var hellos = 0
        var mediaSubscribed = false
        /// When anything last arrived from the phone. It sends five heartbeats a second, so
        /// a silent phone has gone (suspended, out of range) even if TCP hasn't noticed.
        var lastHeardAt = Date()
        /// Turned away (another iPhone is connected): nothing more from it counts while it closes.
        var refused = false
        var connectedAt = Date()
        var roundTripMs: Double?
        /// The phone reaches this Mac over AWDL (awdl0, or llw0), not a network (D15).
        var direct = false
        /// Last trackpad, keyboard, gesture or media input. Heartbeats don't count.
        var lastInputAt = Date()
        init(connection: FramedConnection) { self.connection = connection }
    }

    // MARK: - Control (callable from main)

    func start() {
        queue.async { [self] in
            do {
                if identity == nil {
                    identity = try DeviceIdentityStore.loadOrCreate(
                        label: Self.identityLabel, commonName: "Palmpad"
                    )
                }
                if let fingerprint = identity?.fingerprint {
                    DispatchQueue.main.async { self.onFingerprint?(fingerprint) }
                }
                try startListener()
            } catch {
                report(status: "Can't start: \(error)")
            }
            report(paired: paired)
        }
    }

    /// Kill switch: stops listening and drops every connection.
    func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
            peers.values.forEach { $0.connection.cancel() }
            peers.removeAll()
            updateMediaWatch()
            injector.releaseAll()
            closePairing(pairedName: nil)
            // The panel and the disconnect notifications learn the phones have gone.
            reportConnected()
            report(status: "Remote control off")
        }
    }

    /// Disconnects one phone from the Mac (the panel's card, or the connect notification).
    /// The goodbye keeps it from reconnecting until someone on the phone asks.
    func disconnect(_ fingerprint: CertificateFingerprint) {
        queue.async { [self] in
            for peer in peers.values where peer.fingerprint == fingerprint {
                peer.connection.sendAndClose(.goodbye(Goodbye(reason: .disconnectedByMac)))
            }
            report(activity: "Disconnected \(paired.first { $0.fingerprint == fingerprint }?.name ?? "an iPhone") from the Mac")
        }
    }

    /// Opens the pairing window and returns the invite to show as a QR code.
    func beginPairing(_ completion: @escaping (PairingInvite?) -> Void) {
        queue.async { [self] in
            guard let identity, listener != nil else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let newInvite = PairingInvite.generate(macName: macName, fingerprint: identity.fingerprint)
            invite = newInvite
            inviteExpiry = Date().addingTimeInterval(Self.pairingWindow)
            queue.asyncAfter(deadline: .now() + Self.pairingWindow) { [self] in
                if invite == newInvite { closePairing(pairedName: nil) }
            }
            DispatchQueue.main.async { completion(newInvite) }
        }
    }

    /// New key map after a keyboard layout switch (built on main, used on the server queue).
    func update(keyMap: KeyMap) {
        queue.async { [self] in keys.keyMap = keyMap }
    }

    /// Helper menu toggle: native pinch zoom or the Command +/- fallback.
    func setNativeMagnify(_ enabled: Bool) {
        queue.async { [self] in gestures.nativeMagnify = enabled }
    }

    /// Helper menu toggle: native Space and Mission Control swipes or the Control-arrow fallback.
    func setNativeSwipes(_ enabled: Bool) {
        queue.async { [self] in gestures.nativeSwipes = enabled }
    }

    /// Preferences: hang up on a phone after this many minutes without input (0: never).
    func setIdleMinutes(_ minutes: Int) {
        queue.async { [self] in
            idleMinutes = max(minutes, 0)
            peers.values.forEach { $0.lastInputAt = Date() }
            if idleMinutes > 0, idleTimer == nil {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + 30, repeating: 30)
                timer.setEventHandler { [weak self] in self?.checkIdle() }
                timer.resume()
                idleTimer = timer
            } else if idleMinutes == 0 {
                idleTimer?.cancel()
                idleTimer = nil
            }
        }
    }

    /// Forgets one phone and drops its connections.
    func forget(_ fingerprint: CertificateFingerprint) {
        queue.async { [self] in
            guard let device = paired.first(where: { $0.fingerprint == fingerprint }) else { return }
            paired.removeAll { $0.fingerprint == fingerprint }
            PairedDeviceStore.save(paired)
            for peer in peers.values where peer.fingerprint == fingerprint { peer.connection.cancel() }
            report(paired: paired)
            report(activity: "Forgot \(device.name)")
        }
    }

    func cancelPairing() {
        queue.async { [self] in closePairing(pairedName: nil) }
    }

    func forgetAllDevices() {
        queue.async { [self] in
            paired.removeAll()
            PairedDeviceStore.save(paired)
            // Drop live connections too: they were admitted under the old pin set.
            peers.values.forEach { $0.connection.cancel() }
            report(paired: paired)
            report(activity: "Forgot all paired iPhones")
        }
    }

    // MARK: - Listener

    /// Every 2 s while listening: drops phones that have gone quiet and refreshes the
    /// menu bar's phone cards (their round trip changes).
    private var livenessTimer: DispatchSourceTimer?
    private static let silentAfter: TimeInterval = 6

    private func startLiveness() {
        guard livenessTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in self?.checkLiveness() }
        timer.resume()
        livenessTimer = timer
    }

    private func checkLiveness() {
        let now = Date()
        for peer in peers.values where peer.authorized && peer.hellos > 0
            && now.timeIntervalSince(peer.lastHeardAt) > Self.silentAfter {
            report(activity: "Lost \(pairedName(of: peer) ?? "an iPhone"): no heartbeat for \(Int(Self.silentAfter)) s")
            peer.connection.cancel()
        }
        guard !connectedPeers.isEmpty else { return }
        let phones = connectedPhones
        DispatchQueue.main.async { self.onPhonesChanged?(phones) }
    }

    private var connectedPhones: [ConnectedPhone] {
        connectedPeers.compactMap { peer in
            guard let fingerprint = peer.fingerprint else { return nil }
            return ConnectedPhone(fingerprint: fingerprint, name: pairedName(of: peer) ?? "iPhone",
                                  direct: peer.direct, since: peer.connectedAt, roundTripMs: peer.roundTripMs)
        }.sorted { $0.since < $1.since }
    }

    private func startListener() throws {
        guard listener == nil, let identity else { return }
        startLiveness()
        let parameters = NWParameters.palmpadTLS(
            identity: identity, isServer: true, verifyQueue: queue,
            acceptPeer: { [weak self] fingerprint in self?.admits(fingerprint) ?? false }
        )
        // Local network only (D3, D8): no VPN or tunnel interfaces (they count as `.other`),
        // no cellular. Remote access is out of scope for good.
        parameters.prohibitedInterfaceTypes = [.cellular, .other]

        let listener = try NWListener(using: parameters)
        listener.service = NWListener.Service(type: PalmpadKit.bonjourServiceType)
        listener.stateUpdateHandler = { [weak self] state in self?.listenerChanged(state) }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        self.listener = listener
    }

    /// The TLS verify decision. Runs on `queue` during the handshake.
    private func admits(_ fingerprint: CertificateFingerprint) -> Bool {
        isPaired(fingerprint) || pairingOpen
    }

    private var pairingOpen: Bool { invite != nil && Date() < inviteExpiry }

    private func isPaired(_ fingerprint: CertificateFingerprint?) -> Bool {
        paired.contains { $0.fingerprint == fingerprint }
    }

    /// The name given at pairing; `hello.deviceName` is just "iPhone" on iOS 16 and later.
    private func pairedName(of peer: Peer) -> String? {
        paired.first { $0.fingerprint == peer.fingerprint }?.name
    }

    /// Paired phones that have said hello: the ones to tell about the Mac.
    private var connectedPeers: [Peer] {
        peers.values.filter { $0.authorized && $0.hellos > 0 }
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            report(status: "Listening (TLS) on port \(listener?.port.map { "\($0.rawValue)" } ?? "?")")
        case .waiting(let error):
            report(status: "Waiting: \(error.localizedDescription)")
        case .failed(let error):
            report(status: "Listener failed: \(error.localizedDescription)")
            listener?.cancel()
            listener = nil
        default:
            break
        }
    }

    // MARK: - Connections

    private func accept(_ nwConnection: NWConnection) {
        let peer = Peer(connection: FramedConnection(connection: nwConnection, queue: queue))
        let id = ObjectIdentifier(peer)
        peers[id] = peer

        peer.connection.onStateChange = { [weak self, weak peer] state in
            guard let self, let peer else { return }
            switch state {
            case .ready:
                // The handshake passed `admits`, so this is a paired phone or one in the pairing window.
                peer.fingerprint = nwConnection.peerCertificateFingerprint
                peer.authorized = peer.fingerprint != nil && self.isPaired(peer.fingerprint)
                // A new connection restarts the phone's sequence and stroke numbers.
                if peer.authorized { self.injector.resetMotionState() }
                if !peer.authorized && !self.pairingOpen { peer.connection.cancel() }
            case .failed, .cancelled:
                if peer.authorized { self.injector.releaseAll() }
                self.peers[id] = nil
                self.updateMediaWatch()
                self.reportConnected()
            default:
                break
            }
        }
        peer.connection.onEnvelope = { [weak self, weak peer] envelope in
            guard let self, let peer else { return }
            self.handle(envelope, from: peer)
        }
        peer.connection.start()
    }

    private func handle(_ envelope: Envelope, from peer: Peer) {
        guard !peer.refused else { return }
        peer.lastHeardAt = Date()
        if case .pairRequest(let request) = envelope.message { return handlePairRequest(request, from: peer) }
        // Everything else only from a paired phone. One admitted during the pairing window
        // may only pair.
        guard peer.authorized else { return peer.connection.cancel() }
        switch envelope.message {
        case .hello(let hello):
            guard hello.protocolVersion == PalmpadKit.protocolVersion else {
                let name = pairedName(of: peer) ?? hello.deviceName
                report(activity: "\(name): protocol v\(hello.protocolVersion), need v\(PalmpadKit.protocolVersion)")
                // Say which version this is before hanging up (every version understands a
                // hello ack), so the phone can tell the user which side needs updating.
                peer.connection.sendAndClose(.helloAck(HelloAck(deviceName: macName, echoSentAt: envelope.sentAt)))
                let version = hello.protocolVersion
                DispatchQueue.main.async { self.onVersionMismatch?(name, version) }
                return
            }
            if let rtt = hello.roundTripMs { peer.roundTripMs = rtt }
            // One iPhone at a time (D22). Another connection from the same phone (the Wi-Fi
            // and AirDrop handover, a quick reconnect) isn't another iPhone.
            if peer.hellos == 0 {
                let name = pairedName(of: peer) ?? hello.deviceName
                let others = connectedPeers.filter { $0 !== peer && $0.fingerprint != peer.fingerprint }
                if let other = others.first {
                    let otherName = pairedName(of: other) ?? "another iPhone"
                    guard hello.takeOver == true else {
                        report(activity: "Turned away \(name): in use by \(otherName)")
                        peer.refused = true
                        return peer.connection.sendAndClose(.goodbye(Goodbye(reason: .inUse, otherPhone: otherName)))
                    }
                    for other in others {
                        other.refused = true
                        other.connection.sendAndClose(.goodbye(Goodbye(reason: .takenOver, otherPhone: name)))
                    }
                    report(activity: "\(name) took over from \(otherName)")
                }
            }
            if peer.hellos == 0 {
                let name = peer.connection.connection.currentPath?.availableInterfaces.first?.name ?? ""
                peer.direct = name.hasPrefix("awdl") || name.hasPrefix("llw")
            }
            peer.connection.send(.helloAck(HelloAck(deviceName: macName, echoSentAt: envelope.sentAt,
                                                    direct: peer.direct)))
            // The phone pings 5 times a second as a heartbeat; only the first is news.
            peer.hellos += 1
            guard peer.hellos == 1 else { return }
            peer.connectedAt = Date()
            let name = pairedName(of: peer) ?? hello.deviceName
            report(activity: "Connected: \(name) over \(peer.direct ? "AWDL" : "the network")")
            peer.lastInputAt = Date()
            reportConnected()
            peer.connection.send(.macState(macState))
            if let macInfo { peer.connection.send(.macInfo(macInfo)) }
            if let picture = MacInfoReporter.picture { peer.connection.send(.image(picture)) }
            if let fingerprint = peer.fingerprint {
                DispatchQueue.main.async { self.onPhoneConnected?(name, fingerprint) }
            }

        case .pointer(let motion):
            noteInput(peer)
            injector.pointer(motion, seq: envelope.seq)
        case .button(let press):
            noteInput(peer)
            injector.button(press)
        case .scroll(let motion):
            noteInput(peer)
            injector.scroll(motion, seq: envelope.seq)
        case .text(let input):
            noteInput(peer)
            keys.type(input.text)
        case .keyPress(let press):
            noteInput(peer)
            keys.press(press)
        case .gesture(let gesture):
            noteInput(peer)
            gestures.handle(gesture)
        case .media(.subscribe(let on)):
            peer.mediaSubscribed = on
            updateMediaWatch()
            if on { sendMediaSnapshot(to: peer) }
        case .media(let command):
            noteInput(peer)
            nowPlaying.perform(command)
        case .audioCommand(let command):
            noteInput(peer)
            audio.perform(command)

        case .macCommand(let command):
            switch command {
            case .wake:
                SystemStateMonitor.log.info("Power: wake requested by phone")
                noteInput(peer, force: true)
            case .sleep, .lock, .displayOff:
                // No user activity for these: it would turn the screens straight back on.
                peer.lastInputAt = Date()
                controls.perform(command)
            case .setKeepAwake, .setBrightness, .stepBrightness, .setDarkMode:
                noteInput(peer)
                controls.perform(command)
                // Brightness keys and Dark Mode take a moment to land; then report, once
                // the commands stop (a brightness drag sends 20 a second).
                macStateReport?.cancel()
                let report = DispatchWorkItem { [weak self] in self?.broadcastMacState() }
                macStateReport = report
                queue.asyncAfter(deadline: .now() + 0.4, execute: report)
            }

        case .pairRequest, .helloAck, .pairResult, .nowPlaying, .image, .audio, .goodbye, .macState, .macInfo:
            // Mac-to-phone messages (pairing is handled above): the helper never expects these.
            peer.connection.cancel()
        }
    }

    /// Real input from a phone: resets its idle timer and tells macOS someone is using the
    /// Mac, which wakes the screens (D9).
    private func noteInput(_ peer: Peer, force: Bool = false) {
        peer.lastInputAt = Date()
        UserActivity.declare(force: force)
    }

    // MARK: - Sleep and lock (D9, design doc 5.8)

    private var locked = SystemStateMonitor.isLocked
    private var displaysAsleep = false
    /// Just after the displays wake, until the Mac has said whether it still wants a password.
    private var lockSettlesAt = Date.distantPast

    /// "Locked" as the phone should see it. macOS reports the lock screen the moment the
    /// displays sleep, even when waking within the lock delay needs no password (it reports
    /// unlocked about 0.3 s after waking). So it isn't reported while the displays are off,
    /// nor in the first second after they wake; the phone shows "Display off" instead.
    private var macState: MacState {
        let showLocked = locked && !displaysAsleep && Date() >= lockSettlesAt
        return MacState(locked: showLocked, keepAwake: controls.keepAwake, brightness: controls.brightness,
                        darkMode: controls.darkMode, displayOff: displaysAsleep)
    }

    func setDisplaysAsleep(_ asleep: Bool) {
        queue.async { [self] in
            displaysAsleep = asleep
            if !asleep {
                lockSettlesAt = Date().addingTimeInterval(1)
                queue.asyncAfter(deadline: .now() + 1.05) { [self] in broadcastMacState() }
            }
            broadcastMacState()
        }
    }

    private func broadcastMacState() {
        let state = macState
        connectedPeers.forEach { $0.connection.send(.macState(state)) }
    }

    /// The lock screen came up or went away: tell every connected phone.
    func setLocked(_ locked: Bool) {
        queue.async { [self] in
            guard self.locked != locked else { return }
            self.locked = locked
            broadcastMacState()
        }
    }

    /// The Mac is about to sleep. Each phone gets a goodbye so it stops reconnecting: every
    /// attempt would wake the Mac in the background for about 10 s. Waits (briefly) until the
    /// goodbyes are handed to the network, since sleep goes ahead once the observer returns.
    func macWillSleep() {
        queue.sync { [self] in
            connectedPeers.forEach { $0.connection.sendAndClose(.goodbye(Goodbye(reason: .sleep))) }
            report(activity: "Mac went to sleep")
        }
        // `sendAndClose` queues its send on the same serial queue; this waits for those.
        queue.sync {}
    }

    // MARK: - Idle disconnect

    /// Every 30 s while an idle timeout is set. A phone showing Now Playing while the Mac
    /// plays isn't idle (you're watching, remote in hand). The goodbye tells the phone to
    /// wait for you rather than reconnect at once, which is what saves its battery: the
    /// 5 Hz heartbeat stops.
    private func checkIdle() {
        guard idleMinutes > 0 else { return }
        let limit = TimeInterval(idleMinutes * 60)
        let playing = nowPlaying.snapshot.0?.isPlaying == true
        for peer in connectedPeers {
            if peer.mediaSubscribed && playing { peer.lastInputAt = Date() }
            guard Date().timeIntervalSince(peer.lastInputAt) > limit else { continue }
            let name = pairedName(of: peer) ?? "iPhone"
            peer.connection.sendAndClose(.goodbye(Goodbye(reason: .idle, idleMinutes: idleMinutes)))
            report(activity: "Disconnected \(name) after \(idleMinutes) min idle")
        }
    }

    private func reportConnected() {
        let connected = Set(connectedPeers.compactMap(\.fingerprint))
        SystemStateMonitor.log.info("Connections: \(connected.count, privacy: .public) phone(s) connected")
        controls.setWatching(!connected.isEmpty)
        info.setWatching(!connected.isEmpty)
        let phones = connectedPhones
        DispatchQueue.main.async {
            self.onConnectedChanged?(connected)
            self.onPhonesChanged?(phones)
        }
    }

    // MARK: - Now Playing

    private func updateMediaWatch() {
        if peers.values.contains(where: { $0.authorized && $0.mediaSubscribed }) {
            nowPlaying.start()
            audio.start()
        } else {
            nowPlaying.stop()
            audio.stop()
        }
    }

    private func sendMediaSnapshot(to peer: Peer) {
        let (item, images) = nowPlaying.snapshot
        images.forEach { peer.connection.send(.image($0)) }
        // Before the monitor's first report there's nothing to say yet; it broadcasts on arrival.
        if nowPlaying.isRunning, item != nil { peer.connection.send(.nowPlaying(item)) }
        peer.connection.send(.audio(audio.state))
    }

    private func broadcastMedia(_ message: Message) {
        for peer in peers.values where peer.authorized && peer.mediaSubscribed {
            peer.connection.send(message)
        }
    }

    private func handlePairRequest(_ request: PairRequest, from peer: Peer) {
        guard let fingerprint = peer.fingerprint else {
            peer.connection.cancel()
            return
        }
        if peer.authorized {
            // Already paired (e.g. the phone lost its saved pairing). Nothing new to trust.
            peer.connection.send(.pairResult(PairResult(accepted: true, macName: macName)))
            return
        }
        guard pairingOpen, let invite, invite.matches(token: request.token) else {
            report(activity: "Rejected a pairing attempt from \(request.deviceName)")
            peer.connection.sendAndClose(.pairResult(PairResult(accepted: false, macName: macName)))
            return
        }
        paired.removeAll { $0.fingerprint == fingerprint }
        paired.append(PairedDevice(name: request.deviceName, fingerprint: fingerprint, pairedAt: Date()))
        PairedDeviceStore.save(paired)
        peer.authorized = true
        injector.resetMotionState()
        closePairing(pairedName: request.deviceName)  // token is single-use
        peer.connection.send(.pairResult(PairResult(accepted: true, macName: macName)))
        report(paired: paired)
        report(activity: "Paired with \(request.deviceName) (\(fingerprint))")
    }

    private func closePairing(pairedName: String?) {
        guard invite != nil else { return }
        invite = nil
        inviteExpiry = .distantPast
        // Unpaired connections admitted during the window lose their ticket.
        for peer in peers.values where !peer.authorized { peer.connection.cancel() }
        DispatchQueue.main.async { self.onPairingClosed?(pairedName) }
    }

    // MARK: - UI reporting

    private func report(status: String) { DispatchQueue.main.async { self.onStatus?(status) } }
    private func report(activity: String) { DispatchQueue.main.async { self.onActivity?(activity) } }
    private func report(paired: [PairedDevice]) { DispatchQueue.main.async { self.onPairedDevicesChanged?(paired) } }
}
