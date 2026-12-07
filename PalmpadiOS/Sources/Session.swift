import PalmpadKit
import Network
import Observation
import UIKit
import WidgetKit

/// A Mac this phone trusts (there can be several, D14): its Bonjour name (to find it) and
/// certificate fingerprint (to trust it), plus what the home page shows while it's away.
struct PairedMac: Codable, Equatable, Identifiable {
    var name: String
    var fingerprint: CertificateFingerprint
    /// Set by renaming on the phone; the Bonjour name still finds it.
    var nickname: String?
    var lastConnected: Date?
    /// The Mac's last report, kept for when it's away.
    var info: MacInfo?

    var id: CertificateFingerprint { fingerprint }
    var displayName: String { nickname ?? name }
}

/// Connection to the paired helper over mutual TLS, plus the pairing flow.
///
/// Everything runs on the main queue except the connections themselves, which run on
/// `networkQueue` and hand their events to main.
@Observable
final class Session {
    /// Where connections encode, send and receive. Off main, so a busy frame (SwiftUI
    /// redrawing the control panel, say) never holds pointer samples back from the network:
    /// on main, every send waited for the run loop to come round.
    @ObservationIgnored private let networkQueue = DispatchQueue(label: "palmpad.network", qos: .userInteractive)

    /// One per app: the Live Activity's buttons reach the Mac through it from the background.
    static let shared = Session()

    /// Every Mac this phone trusts, in pairing order (D14).
    private(set) var macs: [PairedMac] = Session.loadMacs()
    /// The Mac the trackpad drives. Nil only on the home page, after forgetting it.
    private(set) var currentID: CertificateFingerprint? = Session.loadCurrentID()
    var currentMac: PairedMac? { macs.first { $0.id == currentID } }
    /// Disconnected from the home page: no automatic reconnects, not even on coming back to
    /// the app, until the Mac is opened again.
    private(set) var disconnectedByUser = false
    /// Each Mac's picture of itself (its model, in its colour), as its helper sent it.
    private(set) var pictures: [CertificateFingerprint: UIImage] = [:]
    /// The current Mac's model, versions, battery and permissions; nil until it reports.
    private(set) var macInfo: MacInfo?
    private(set) var status = "Not connected"
    /// Median heartbeat round trip over the last `displayInterval`, refreshed that often.
    private(set) var lastRoundTripMs: Double?
    private(set) var isReady = false
    /// The connection runs over the direct link between the devices (AWDL, the AirDrop link)
    /// rather than a shared network (D15).
    private(set) var isDirect = false
    /// The phone has joined a Wi-Fi network (the direct link doesn't count).
    private(set) var onWiFiNetwork = false
    /// While on the direct link: trying to reach the Mac over that network instead (D17).
    private(set) var switchingToNetwork = false
    /// False once no ack has arrived for `staleAfter` seconds.
    private(set) var isResponsive = true
    /// Set while a scanned QR invite is being redeemed.
    private(set) var pendingInvite: PairingInvite?
    /// Why the last pairing attempt failed, for the pairing screen; nil once another starts.
    private(set) var pairingProblem: String?
    /// Counts accepted pairings, so the root view can leave the pairing screen on success.
    private(set) var pairings = 0
    /// Counts "Open Trackpad" requests from outside the app (Shortcuts, a control), so the
    /// root view can leave the home page for the trackpad.
    private(set) var trackpadRequests = 0
    /// The Mac hung up on purpose: after its idle timeout, or because it went to sleep. No
    /// automatic reconnects until the user asks (`resume`, or opening the app again): an idle
    /// connection would come straight back, and each attempt on a sleeping Mac wakes it in
    /// the background (D9).
    private(set) var paused: Goodbye.Reason?
    var pausedForIdle: Bool { paused == .idle }
    var pausedForSleep: Bool { paused == .sleep }
    /// Someone at the Mac disconnected this phone (protocol 13).
    var pausedByMac: Bool { paused == .disconnectedByMac }
    /// One iPhone at a time (D22): the other iPhone, while this one is turned away or after
    /// it took over.
    private(set) var otherPhone: String?
    /// The next connection's first hello asks to take over (Use Here Instead).
    @ObservationIgnored private var takeOverNext = false
    /// The Mac's helper speaks another protocol version (this one, from its hello ack). No
    /// reconnecting until the user tries again, presumably after updating one side.
    private(set) var versionMismatch: Int?
    /// The Mac's state (D9 lock, D13 control panel), from its last report; nil until the
    /// first one on a connection.
    private(set) var macState: MacState?
    /// The Mac's lock screen is up (D9): typing goes to its password field.
    var macLocked: Bool { macState?.locked ?? false }
    /// Reconnecting to a Mac that went to sleep: once connected, ask it to wake fully. The
    /// connection attempt alone only wakes it in the background, and it sleeps again in 10 s.
    @ObservationIgnored private var wakeOnConnect = false
    /// The Mac's idle timeout, for the message, when it said.
    private(set) var idleMinutes: Int?

    // Now Playing (design doc 5.7). Filled only while subscribed.
    /// What the Mac is playing; nil when nothing is, or before the first report.
    private(set) var nowPlaying: NowPlaying?
    /// When `nowPlaying` arrived, to advance its position locally.
    private(set) var nowPlayingReceivedAt = Date()
    /// False until the Mac's first report since subscribing, so the card can tell
    /// "nothing playing" from "still asking".
    private(set) var hasNowPlayingReport = false
    private(set) var audio: AudioState?
    /// Artwork and app icons by `ImageAsset.id`.
    private(set) var mediaImages: [String: UIImage] = [:]
    /// Whether the phone wants Now Playing updates; resent after every reconnect.
    @ObservationIgnored private var mediaWanted = false
    /// Called after Now Playing or artwork changes, even in the background (the Live Activity).
    @ObservationIgnored var onMediaChanged: (() -> Void)?

    @ObservationIgnored private var connection: FramedConnection?
    @ObservationIgnored private var connectedEndpoint: NWEndpoint?
    // Moving off the direct link (D17).
    @ObservationIgnored private var wifiInterface: NWInterface?
    @ObservationIgnored private var wifiMonitor: NWPathMonitor?
    /// A second connection to the same Mac over the Wi-Fi network only, made while the direct
    /// link carries the session; it takes over once it's up.
    @ObservationIgnored private var probe: FramedConnection?
    @ObservationIgnored private var probeTimer: Timer?
    @ObservationIgnored private var probeAttempts = 0
    private static let probeTimeout: TimeInterval = 4
    private static let probeRetryDelay: TimeInterval = 4
    /// Tries per network change: Bonjour can lag a few seconds behind joining a network.
    private static let probeAttemptLimit = 3
    @ObservationIgnored private var heartbeat: Timer?
    /// Automatic reconnection: any drop or failure schedules another attempt, sooner at first.
    @ObservationIgnored private var retryTimer: Timer?
    @ObservationIgnored private var retryAttempt = 0
    private static let retryDelays: [TimeInterval] = [0.3, 1, 2, 3, 5]
    /// No reply for this long and the connection is presumed dead and replaced.
    private static let deadAfter: TimeInterval = 6
    @ObservationIgnored private var lastAckAt = Date.distantPast
    /// The send time the Mac's last heartbeat reply echoed (monotonic nanoseconds).
    @ObservationIgnored private var lastAckEcho: UInt64 = 0
    @ObservationIgnored private var recentRoundTrips: [Double] = []
    @ObservationIgnored private var lastDisplayUpdate = Date.distantPast
    /// 5 Hz: often enough for a live number and to keep the Wi-Fi radio out of power save
    /// between gestures (the 150 ms wake-up stall in latency measurement 1).
    private static let heartbeatInterval: TimeInterval = 0.2
    private static let staleAfter: TimeInterval = 3
    /// How often the on-screen ping changes. Pings still run at 5 Hz; only the display is calmer.
    private static let displayInterval: TimeInterval = 2
    @ObservationIgnored private lazy var identity: Result<DeviceIdentity, Error> = Result {
        try DeviceIdentityStore.loadOrCreate(label: "palmpad.ios.identity", commonName: "Palmpad iPhone")
    }

    private init() {
        pictures = MacPictures.load(macs.map(\.id))
        if SharedMacName.value != currentMac?.displayName {
            SharedMacName.set(currentMac?.displayName)
            WidgetCenter.shared.reloadAllTimelines()
        }
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        monitor.pathUpdateHandler = { [weak self] path in self?.wifiChanged(path) }
        monitor.start(queue: .main)
        wifiMonitor = monitor
    }

    // MARK: - Entry points

    /// Called with a `palmpad://pair?...` URL from the Camera app.
    func handle(url: URL, results: [NWBrowser.Result]) {
        paused = nil
        guard let invite = PairingInvite(url: url) else {
            pairingProblem = "That isn't a Palmpad pairing code."
            return
        }
        pairingProblem = nil
        pendingInvite = invite
        status = "Looking for \(invite.macName)…"
        disconnect()
        clearMacData()
        connectIfPossible(results: results)
    }

    /// Called whenever Bonjour results change, and by the retry timer. Connects to the Mac
    /// we're pairing with or paired to: through its browse result when there is one, else by
    /// its Bonjour name, which the connection resolves itself. Browsing alone didn't find a
    /// Mac over the direct link on a fresh start, while resolving by name did (D15).
    func connectIfPossible(results: [NWBrowser.Result]) {
        guard connection == nil, paused == nil, pendingInvite != nil || (!disconnectedByUser && versionMismatch == nil) else { return }
        guard let target = pendingInvite?.macName ?? currentMac?.name else { return }
        let endpoint = results.first(where: { $0.displayName == target })?.endpoint
            ?? .service(name: target, type: PalmpadKit.bonjourServiceType, domain: "local.", interface: nil)
        connect(to: endpoint)
    }

    /// The connection's network went away (Wi-Fi off, or out of range): start again now
    /// instead of waiting for the heartbeat to notice, so the direct link takes over quickly.
    private func reconnectNow() {
        guard pendingInvite == nil, !disconnectedByUser, paused == nil else { return }
        DebugLog.write("reconnectNow")
        cancelRetry()
        disconnect()
        retryAttempt = 0
        connectIfPossible(results: Discovery.shared.results)
        if connection == nil { scheduleRetry() }
    }

    func reconnect(results: [NWBrowser.Result]) {
        disconnect()
        connectIfPossible(results: results)
    }

    /// Tries again now (the app came back to the foreground), unless already connected.
    func retryNow() {
        guard !disconnectedByUser else { return }
        clearPause()
        DebugLog.write("retryNow ready=\(isReady) ackAge=\(String(format: "%.1f", Date().timeIntervalSince(lastAckAt)))")
        // Still connected as far as the phone knows (it can stay connected in the background):
        // ask now rather than tear it down. The heartbeat drops it within `deadAfter` if the
        // Mac doesn't answer. Tearing it down here stranded the phone over the direct link.
        guard !isReady else {
            sendHello()
            return
        }
        cancelRetry()
        retryAttempt = 0
        reconnect(results: Discovery.shared.results)
        if connection == nil { scheduleRetry() }
    }

    /// Reconnects after a delay that grows with each failed attempt. Pairing never retries:
    /// an invite is single-use.
    private func scheduleRetry() {
        guard pendingInvite == nil, currentMac != nil, !disconnectedByUser, retryTimer == nil, paused == nil,
              versionMismatch == nil else { return }
        let delay = Self.retryDelays[min(retryAttempt, Self.retryDelays.count - 1)]
        retryAttempt += 1
        retryTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.retryTimer = nil
            guard self.connection == nil else { return }
            self.connectIfPossible(results: Discovery.shared.results)
            // The Mac isn't visible on Bonjour yet: keep trying (a new result also connects).
            if self.connection == nil { self.scheduleRetry() }
        }
    }

    private func cancelRetry() {
        retryTimer?.invalidate()
        retryTimer = nil
    }

    /// The Reconnect button after an idle disconnect, and the Wake button for a sleeping Mac.
    func resume() {
        retryNow()
    }

    /// The user wants the Mac again. After a sleep goodbye that also means waking it.
    private func clearPause() {
        if paused == .sleep { wakeOnConnect = true }
        paused = nil
        versionMismatch = nil
        otherPhone = nil
    }

    /// Use Here Instead: connect, disconnecting the other iPhone.
    func takeOver() {
        takeOverNext = true
        resume()
    }

    // MARK: - Macs (D14)

    /// Back out of pairing another Mac. The current Mac waits on the home page.
    func cancelPairing() {
        pairingProblem = nil
        guard pendingInvite != nil else { return }
        pendingInvite = nil
        disconnect()
        status = "Not connected"
        // Back to the Mac this phone was on before the code was scanned.
        retryNow()
    }

    /// Pairing didn't work: say why, and go back to the Mac this phone was on.
    private func pairingFailed(_ problem: String) {
        pairingProblem = problem
        pendingInvite = nil
        disconnect()
        status = "Not connected"
        retryNow()
    }

    /// From the home page: back to the current Mac, or switch to another one.
    func open(_ mac: PairedMac) {
        disconnectedByUser = false
        if mac.id != currentID {
            cancelRetry()
            disconnect()
            clearMacData()
            paused = nil
            retryAttempt = 0
            currentID = mac.id
            saveMacs()
        }
        retryNow()
    }

    /// From the home page: drop the connection and stay off until the Mac is opened again.
    func disconnectCurrent() {
        disconnectedByUser = true
        paused = nil
        cancelRetry()
        disconnect()
        clearMacData()
        status = "Disconnected"
    }

    func rename(_ mac: PairedMac, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        update(mac.id) { $0.nickname = trimmed.isEmpty || trimmed == $0.name ? nil : trimmed }
    }

    func forget(_ mac: PairedMac) {
        if mac.id == currentID {
            disconnect()
            clearMacData()
            currentID = nil
            status = "Not paired"
        }
        macs.removeAll { $0.id == mac.id }
        pictures[mac.id] = nil
        MacPictures.delete(mac.id)
        saveMacs()
    }

    private func update(_ id: CertificateFingerprint?, _ change: (inout PairedMac) -> Void) {
        guard let index = macs.firstIndex(where: { $0.id == id }) else { return }
        var mac = macs[index]
        change(&mac)
        guard mac != macs[index] else { return }
        macs[index] = mac
        saveMacs()
    }

    /// Everything learned from the Mac that was current, so another Mac never shows it.
    private func clearMacData() {
        macState = nil
        macInfo = nil
        nowPlaying = nil
        hasNowPlayingReport = false
        audio = nil
        mediaImages = [:]
        idleMinutes = nil
        lastRoundTripMs = nil
        predictedPlaying = nil
        predictedSeek = nil
        predictedBrightness = nil
        predictedVolume = nil
        onMediaChanged?()
    }

    /// Trackpad input. Dropped unless connected and paired (the helper would refuse it anyway).
    func send(_ message: Message) {
        guard isReady, pendingInvite == nil else { return }
        connection?.send(message)
    }

    /// Starts or stops Now Playing and audio updates from the Mac.
    func setMediaSubscribed(_ on: Bool) {
        guard on != mediaWanted else { return }
        mediaWanted = on
        if !on { hasNowPlayingReport = false }
        send(.media(.subscribe(on)))
    }

    /// Where the Mac's playback is now, advanced locally from the last report.
    var currentElapsed: Double {
        nowPlaying?.elapsed(after: Date().timeIntervalSince(nowPlayingReceivedAt)) ?? 0
    }

    /// Makes sure there is a live connection, reconnecting if needed; for the Live Activity's
    /// buttons, which can wake the app after it was suspended. A connection that was up before
    /// the phone slept may be dead without knowing it yet, so it has to answer a hello first.
    @MainActor
    /// Waits until the Mac has answered a heartbeat sent after everything already sent. The
    /// Mac handles messages in order, so that answer means they all arrived.
    func confirmDelivery(timeout: TimeInterval = 2) async -> Bool {
        guard isReady else { return false }
        let mark = MonotonicClock.nowNanoseconds()
        sendHello()
        return await poll(timeout: timeout) { self.lastAckEcho >= mark }
    }

    /// "Open Trackpad" from outside the app: back to the current Mac's trackpad.
    func showTrackpad() {
        guard currentMac != nil else { return }
        disconnectedByUser = false
        trackpadRequests += 1
        retryNow()
    }

    func ensureConnected(timeout: TimeInterval = 5) async -> Bool {
        guard currentMac != nil else { return false }
        disconnectedByUser = false
        clearPause()
        if isReady, Date().timeIntervalSince(lastAckAt) < 1 { return true }
        let discovery = Discovery.shared
        discovery.start()
        if isReady {
            sendHello()
            if await poll(timeout: 0.7, { Date().timeIntervalSince(self.lastAckAt) < 1 }) { return true }
            disconnect()
        }
        // Connected means the Mac has answered a heartbeat: one turned away (another iPhone
        // is connected) is ready at the network level but never answers.
        let start = Date()
        _ = await poll(timeout: timeout) {
            self.connectIfPossible(results: discovery.results)
            return (self.isReady && self.pendingInvite == nil && self.lastAckAt > start) || self.paused != nil
        }
        return isReady && paused == nil && lastAckAt > start
    }

    func sendMedia(_ command: MediaCommand) {
        guard isReady else { return }
        send(.media(command))
        predict(command)
    }

    // MARK: - Mac controls (D13)

    /// A command for the Mac itself. Toggles and the brightness slider show the new value at
    /// once; the Mac's next report confirms it.
    func sendMac(_ command: MacCommand) {
        guard isReady else { return }
        send(.macCommand(command))
        guard var state = macState else { return }
        switch command {
        case .setKeepAwake(let on): state.keepAwake = on
        case .setDarkMode(let on): state.darkMode = on
        case .setBrightness(let level):
            state.brightness = level
            predictedBrightness = (level, Date().addingTimeInterval(Self.predictionTimeout))
        default: return
        }
        macState = state
    }

    /// The brightness last set from here, until a report agrees: the helper's once-a-second
    /// check could otherwise report a level from mid-drag and pull the slider back.
    @ObservationIgnored private var predictedBrightness: (level: Double, until: Date)?

    private func applyPrediction(to report: MacState) -> MacState {
        guard let held = predictedBrightness else { return report }
        var state = report
        if let level = report.brightness, abs(level - held.level) < 0.02 || Date() > held.until {
            predictedBrightness = nil
        } else {
            state.brightness = held.level
        }
        return state
    }

    // MARK: - Predicted Now Playing

    /// A tapped play/pause or seek shows at once instead of when the Mac's next report
    /// arrives (up to a few hundred ms later, longer for browsers). Reports that still show
    /// the old state are adjusted until the Mac agrees or the prediction expires.
    @ObservationIgnored private var predictedPlaying: (playing: Bool, until: Date)?
    @ObservationIgnored private var predictedSeek: (position: Double, at: Date, until: Date)?
    private static let predictionTimeout: TimeInterval = 2

    private func predict(_ command: MediaCommand) {
        guard var item = nowPlaying else { return }
        let now = Date()
        item.elapsed = currentElapsed
        switch command {
        case .togglePlayPause:
            let playing = !item.isPlaying
            item.rate = playing ? 1 : 0
            predictedPlaying = (playing, now.addingTimeInterval(Self.predictionTimeout))
        case .seek(let position):
            item.elapsed = Self.clampPosition(position, in: item)
            predictedSeek = (item.elapsed, now, now.addingTimeInterval(Self.predictionTimeout))
        case .skip(let seconds) where item.canSeek:
            item.elapsed = Self.clampPosition(item.elapsed + seconds, in: item)
            predictedSeek = (item.elapsed, now, now.addingTimeInterval(Self.predictionTimeout))
        default:
            return
        }
        nowPlaying = item
        nowPlayingReceivedAt = now
        onMediaChanged?()
    }

    private static func clampPosition(_ position: Double, in item: NowPlaying) -> Double {
        min(max(position, 0), max((item.duration ?? .infinity) - 0.5, 0))
    }

    /// A Mac report, with any prediction it doesn't yet reflect laid over it.
    private func applyPredictions(to report: NowPlaying?) -> NowPlaying? {
        guard var item = report else { return nil }
        let now = Date()
        if let held = predictedPlaying {
            if item.isPlaying == held.playing || now > held.until {
                predictedPlaying = nil
            } else {
                item.rate = held.playing ? 1 : 0
            }
        }
        if let held = predictedSeek {
            let expected = held.position + item.rate * now.timeIntervalSince(held.at)
            if abs(item.elapsed - expected) < 1.5 || now > held.until {
                predictedSeek = nil
            } else {
                item.elapsed = expected
            }
        }
        return item
    }

    /// A volume slider shows the value sent at once and keeps it until the Mac reports it.
    func sendAudio(_ command: AudioCommand) {
        guard isReady else { return }
        send(.audioCommand(command))
        if case .setVolume(let level) = command {
            predictedVolume = (level, Date().addingTimeInterval(Self.volumePredictionTimeout))
            if var state = audio {
                state.volume = level
                // The Mac unmutes when the volume goes up, as its own keys do.
                if level > 0 { state.muted = false }
                audio = state
            }
        } else {
            // A button press or output switch: the Mac's next report is the truth.
            predictedVolume = nil
        }
    }

    /// The volume last set from a slider, until a report agrees. Without it, reports the Mac
    /// sent mid-drag land after the finger lifts and walk the slider back through old
    /// values before it settles.
    @ObservationIgnored private var predictedVolume: (level: Double, until: Date)?
    /// Longer than the other predictions: some outputs (Bluetooth) take a while to report.
    private static let volumePredictionTimeout: TimeInterval = 3
    /// How close a report must come to count as the Mac agreeing (a key's quarter step is 1/64).
    private static let volumeTolerance = 0.02

    private func applyPrediction(to report: AudioState) -> AudioState {
        guard let held = predictedVolume else { return report }
        if let level = report.volume, abs(level - held.level) < Self.volumeTolerance || Date() > held.until {
            predictedVolume = nil
            return report
        }
        var state = report
        state.volume = held.level
        if held.level > 0 { state.muted = false }
        return state
    }

    func sendHello() {
        guard let connection, isReady else { return }
        // UIDevice.name returns the generic model name ("iPhone") since iOS 16; fine for now.
        connection.send(.hello(Hello(deviceName: UIDevice.current.name, roundTripMs: lastRoundTripMs,
                                     takeOver: takeOverNext ? true : nil)))
    }

    // MARK: - Heartbeat

    private func startHeartbeat() {
        stopHeartbeat()
        lastAckAt = Date()
        isResponsive = true
        sendHello()
        if mediaWanted { connection?.send(.media(.subscribe(true))) }
        let timer = Timer(timeInterval: Self.heartbeatInterval, repeats: true) { [weak self] _ in
            self?.heartbeatTick()
        }
        // Common modes: a default-mode timer stops while any scroll view is being dragged
        // (settings, the control panel in landscape), which gapped the pings.
        RunLoop.main.add(timer, forMode: .common)
        heartbeat = timer
    }

    private func stopHeartbeat() {
        heartbeat?.invalidate()
        heartbeat = nil
    }

    private func heartbeatTick() {
        guard isReady else { return }
        sendHello()
        if Date().timeIntervalSince(lastAckAt) > Self.deadAfter {
            DebugLog.write("heartbeat dead")
            // The helper restarted or the network changed under us: start over.
            disconnect()
            scheduleRetry()
            return
        }
        if Date().timeIntervalSince(lastAckAt) > Self.staleAfter, isResponsive {
            isResponsive = false
            status = "No reply. On the Mac, check that Palmpad is running and allowed under Privacy & Security, Local Network."
        }
    }

    // MARK: - Connection

    private func connect(to endpoint: NWEndpoint) {
        let identity: DeviceIdentity
        switch self.identity {
        case .success(let value): identity = value
        case .failure(let error):
            status = "Can't create this iPhone's key: \(error)"
            return
        }
        // Trust exactly one certificate: the one in the QR code, or the one saved at pairing.
        guard let expected = pendingInvite?.fingerprint ?? currentMac?.fingerprint else { return }

        lastRoundTripMs = nil
        isReady = false
        status = pendingInvite == nil ? "Connecting…" : "Pairing…"

        DebugLog.write("connect \(endpoint)")
        let connection = makeConnection(to: endpoint, identity: identity, expected: expected)
        self.connection = connection
        self.connectedEndpoint = endpoint
        connection.start()
    }

    /// A connection that trusts exactly `expected`. Its events count only while it is the
    /// session's connection, or (`over` set) the probe trying the Wi-Fi network.
    private func makeConnection(to endpoint: NWEndpoint, identity: DeviceIdentity,
                                expected: CertificateFingerprint, over interface: NWInterface? = nil) -> FramedConnection {
        let parameters = NWParameters.palmpadTLS(
            identity: identity, isServer: false, verifyQueue: networkQueue,
            acceptPeer: { $0 == expected }
        )
        if let interface {
            parameters.requiredInterface = interface
            parameters.includePeerToPeer = false
        }
        let connection = FramedConnection(connection: NWConnection(to: endpoint, using: parameters), queue: networkQueue)
        // Events arrive on the network queue; the session's state lives on main.
        connection.onStateChange = { [weak self, weak connection] state in
            DispatchQueue.main.async {
                guard let self, let connection else { return }
                if connection === self.connection {
                    self.stateChanged(state)
                } else if connection === self.probe {
                    self.probeChanged(state)
                }
            }
        }
        connection.onEnvelope = { [weak self, weak connection] envelope in
            // Stamped here, so the ping measures the link and the Mac, not the wait for main.
            let arrivedAt = MonotonicClock.nowNanoseconds()
            DispatchQueue.main.async {
                guard let self, let connection, connection === self.connection else { return }
                self.received(envelope, arrivedAt: arrivedAt)
            }
        }
        connection.connection.viabilityUpdateHandler = { [weak self, weak connection] viable in
            DispatchQueue.main.async {
                guard let self, let connection, connection === self.connection, !viable, self.isReady else { return }
                self.reconnectNow()
            }
        }
        return connection
    }

    // MARK: - Moving off the direct link (D17)

    // A free Apple ID can't use the Hotspot capability, so the app can't join a network
    // itself (tested 2026-11-28). It asks the user to, then moves over on its own: whenever
    // the phone joins a Wi-Fi network while on the direct link, it opens a second connection
    // over that network only, and if the Mac answers there, that one takes over and the
    // direct link closes. No visible drop.

    private func setDirect(_ direct: Bool) {
        guard direct != isDirect else { return }
        DebugLog.write("direct \(direct)")
        isDirect = direct
        if direct {
            probeAttempts = 0
            tryNetwork()
        } else {
            cancelProbe()
        }
    }

    private func wifiChanged(_ path: NWPath) {
        let interface = path.status == .satisfied
            ? path.availableInterfaces.first { $0.type == .wifi && !Self.isDirectName($0.name) }
            : nil
        DebugLog.write("wifi \(interface?.name ?? "none")")
        let lostNetwork = wifiInterface != nil && interface == nil
        wifiInterface = interface
        onWiFiNetwork = interface != nil
        // Connected over the network that just went: the direct link can carry on.
        if lostNetwork, isReady, !isDirect { reconnectNow() }
        // A network joined or changed: worth trying again from scratch.
        cancelProbe()
        probeAttempts = 0
        tryNetwork()
    }

    private func tryNetwork() {
        guard isDirect, isReady, pendingInvite == nil, probe == nil, probeAttempts < Self.probeAttemptLimit,
              let interface = wifiInterface, let endpoint = connectedEndpoint,
              case .success(let identity) = self.identity, let expected = currentMac?.fingerprint else { return }
        probeAttempts += 1
        DebugLog.write("probe \(probeAttempts) over \(interface.name)")
        let probe = makeConnection(to: endpoint, identity: identity, expected: expected, over: interface)
        self.probe = probe
        switchingToNetwork = true
        probeTimer = Timer.scheduledTimer(withTimeInterval: Self.probeTimeout, repeats: false) { [weak self] _ in
            self?.probeFailed()
        }
        probe.start()
    }

    private func probeChanged(_ state: NWConnection.State) {
        switch state {
        case .ready: if let probe { adopt(probe) }
        case .failed, .cancelled: probeFailed()
        default: break   // .waiting: the timer decides
        }
    }

    private func probeFailed() {
        guard probe != nil else { return }
        DebugLog.write("probe failed")
        cancelProbe()
        guard probeAttempts < Self.probeAttemptLimit else { return }
        probeTimer = Timer.scheduledTimer(withTimeInterval: Self.probeRetryDelay, repeats: false) { [weak self] _ in
            self?.probeTimer = nil
            self?.tryNetwork()
        }
    }

    private func cancelProbe() {
        probeTimer?.invalidate()
        probeTimer = nil
        let probe = self.probe
        self.probe = nil
        probe?.cancel()
        switchingToNetwork = false
    }

    /// The network connection is up: it becomes the session's, and the direct one goes.
    private func adopt(_ probe: FramedConnection) {
        DebugLog.write("probe adopted")
        probeTimer?.invalidate()
        probeTimer = nil
        self.probe = nil
        switchingToNetwork = false
        let old = connection
        stopHeartbeat()
        connection = probe
        old?.cancel()
        stateChanged(.ready)
    }

    /// AWDL's interface is awdl0 (llw0 its low-latency sibling); the shared network is en0.
    private static func isDirectName(_ name: String) -> Bool {
        name.hasPrefix("awdl") || name.hasPrefix("llw")
    }

    private func disconnect() {
        isDirect = false
        cancelProbe()
        stopHeartbeat()
        connection?.cancel()
        connection = nil
        connectedEndpoint = nil
        isReady = false
        macState = nil
    }

    private func stateChanged(_ state: NWConnection.State) {
        DebugLog.write("state \(state)")
        switch state {
        case .ready:
            isReady = true
            if let invite = pendingInvite {
                status = "Pairing…"
                connection?.send(.pairRequest(PairRequest(token: invite.token, deviceName: UIDevice.current.name)))
            } else {
                status = "Waiting for helper…"
                startHeartbeat()
            }
        case .waiting(let error):
            // Usually "connection refused": the helper isn't listening yet. NWConnection only
            // retries on network changes, so drop it and retry on our own schedule.
            status = "Waiting: \(error.localizedDescription)"
            if pendingInvite == nil {
                disconnect()
                scheduleRetry()
            }
        case .failed(let error):
            dropped()
            if let invite = pendingInvite {
                pairingFailed("Couldn't reach \(invite.macName) securely. Check that the code is from this Mac, show a new one and scan again.")
                return
            }
            guard paused == nil else { return }
            // A TLS failure here usually means the pin didn't match: the helper was reset,
            // or this phone was forgotten on the Mac.
            status = "Couldn't connect securely (\(error.localizedDescription)). If you reset the Mac's pairing, pair again."
            scheduleRetry()
        case .cancelled:
            dropped()
            if status.hasPrefix("Connected") || status.hasPrefix("Waiting") { status = "Disconnected" }
        default:
            break
        }
    }

    /// The connection ended on its own (as opposed to `disconnect`, which ends it).
    private func dropped() {
        isReady = false
        stopHeartbeat()
        connection = nil
    }

    private func received(_ envelope: Envelope, arrivedAt: UInt64) {
        switch envelope.message {
        case .pairResult(let result):
            guard let invite = pendingInvite else { return }
            pendingInvite = nil
            if result.accepted {
                // Pairing a Mac again replaces its old entry, keeping its nickname.
                if let index = macs.firstIndex(where: { $0.id == invite.fingerprint }) {
                    macs[index].name = invite.macName
                } else {
                    macs.append(PairedMac(name: invite.macName, fingerprint: invite.fingerprint))
                }
                currentID = invite.fingerprint
                disconnectedByUser = false
                saveMacs()
                pairings += 1
                status = "Paired with \(result.macName)"
                startHeartbeat()
            } else {
                pairingFailed("\(invite.macName) turned that code down: it expired or was already used. Show a new one and scan again.")
            }
        case .helloAck(let ack):
            // A helper on another version answers one hello with its version, then hangs up.
            guard ack.protocolVersion == PalmpadKit.protocolVersion else {
                versionMismatch = ack.protocolVersion
                status = "The Mac's helper is a different version"
                cancelRetry()
                disconnect()
                return
            }
            let milliseconds = Double(arrivedAt &- ack.echoSentAt) / 1_000_000
            recentRoundTrips.append(milliseconds)
            if lastRoundTripMs == nil || Date().timeIntervalSince(lastDisplayUpdate) >= Self.displayInterval {
                let sorted = recentRoundTrips.sorted()
                lastRoundTripMs = sorted[sorted.count / 2]
                recentRoundTrips.removeAll()
                lastDisplayUpdate = Date()
            }
            lastAckAt = Date()
            lastAckEcho = max(lastAckEcho, ack.echoSentAt)
            takeOverNext = false
            isResponsive = true
            setDirect(ack.direct ?? false)
            retryAttempt = 0
            status = "Connected to \(ack.deviceName)"
            if Date().timeIntervalSince(currentMac?.lastConnected ?? .distantPast) > 60 {
                update(currentID) { $0.lastConnected = Date() }
            }
            if wakeOnConnect {
                wakeOnConnect = false
                connection?.send(.macCommand(.wake))
            }
        case .nowPlaying(let item):
            nowPlaying = applyPredictions(to: item)
            nowPlayingReceivedAt = Date()
            hasNowPlayingReport = true
            onMediaChanged?()
        case .image(let asset) where asset.id == ImageAsset.macPictureID:
            guard let id = currentID ?? pendingInvite?.fingerprint, let image = UIImage(data: asset.data) else { return }
            if MacPictures.save(asset.data, for: id) { pictures[id] = image }
        case .image(let asset):
            if let image = UIImage(data: asset.data) {
                if mediaImages.count > 40 { mediaImages.removeAll() }
                mediaImages[asset.id] = image
                onMediaChanged?()
            }
        case .audio(let state):
            // Assigning redraws everything that reads it, even with an equal value; a
            // volume drag brings several reports a second, mostly unchanged.
            let state = applyPrediction(to: state)
            if state != audio { audio = state }
        case .goodbye(let goodbye):
            switch goodbye.reason {
            case .idle:
                idleMinutes = goodbye.idleMinutes
                status = "Disconnected after inactivity"
            case .sleep:
                status = "Mac is asleep"
            case .disconnectedByMac:
                status = "Disconnected from the Mac"
            case .inUse:
                otherPhone = goodbye.otherPhone
                status = "In use by \(goodbye.otherPhone ?? "another iPhone")"
            case .takenOver:
                otherPhone = goodbye.otherPhone
                status = "\(goodbye.otherPhone ?? "Another iPhone") took over"
            }
            paused = goodbye.reason
            cancelRetry()
            disconnect()
        case .macState(let state):
            let state = applyPrediction(to: state)
            if state != macState { macState = state }
        case .macInfo(let info):
            macInfo = info
            update(currentID) { $0.info = info }
        case .hello, .pairRequest, .pointer, .button, .scroll, .text, .keyPress, .gesture, .media, .audioCommand, .macCommand:
            break
        }
    }

    // MARK: - Persistence

    private static let macsKey = "pairedMacs"
    private static let currentKey = "currentMac"

    private static func loadMacs() -> [PairedMac] {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: macsKey) {
            return (try? JSONDecoder().decode([PairedMac].self, from: data)) ?? []
        }
        // Before D14 the phone kept one Mac under "pairedMac".
        guard let data = defaults.data(forKey: "pairedMac"),
              let mac = try? JSONDecoder().decode(PairedMac.self, from: data) else { return [] }
        defaults.set(try? JSONEncoder().encode([mac]), forKey: macsKey)
        defaults.set(mac.fingerprint.base64URL, forKey: currentKey)
        defaults.removeObject(forKey: "pairedMac")
        return [mac]
    }

    private static func loadCurrentID() -> CertificateFingerprint? {
        UserDefaults.standard.string(forKey: currentKey).flatMap(CertificateFingerprint.init(base64URL:))
    }

    private func saveMacs() {
        let defaults = UserDefaults.standard
        defaults.set(try? JSONEncoder().encode(macs), forKey: Self.macsKey)
        defaults.set(currentID?.base64URL, forKey: Self.currentKey)
        // The Home Screen widget shows which Mac its buttons reach.
        if SharedMacName.value != currentMac?.displayName {
            SharedMacName.set(currentMac?.displayName)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}

/// The Macs' pictures, one PNG per Mac in Application Support (too big for UserDefaults).
private enum MacPictures {
    private static let folder = URL.applicationSupportDirectory.appending(path: "MacPictures", directoryHint: .isDirectory)

    private static func file(_ id: CertificateFingerprint) -> URL {
        folder.appending(path: id.base64URL + ".png")
    }

    static func load(_ ids: [CertificateFingerprint]) -> [CertificateFingerprint: UIImage] {
        var pictures: [CertificateFingerprint: UIImage] = [:]
        for id in ids {
            if let image = UIImage(contentsOfFile: file(id).path) { pictures[id] = image }
        }
        return pictures
    }

    /// Writes it unless the same picture is already there. True when it's new.
    static func save(_ data: Data, for id: CertificateFingerprint) -> Bool {
        guard (try? Data(contentsOf: file(id))) != data else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file(id), options: .atomic)
        return true
    }

    static func delete(_ id: CertificateFingerprint) {
        try? FileManager.default.removeItem(at: file(id))
    }
}

/// A plain-text log of the connection's life in the app's Documents folder, so a problem on
/// the phone can be read from the Mac afterwards:
/// `xcrun devicectl device copy from --device <id> --domain-type appDataContainer
/// --domain-identifier <your bundle prefix>.ios --source Documents/debug.log --destination debug.log`.
/// Debug builds only; kept under about 256 KB.
enum DebugLog {
    #if DEBUG
    private static let url = URL.documentsDirectory.appending(path: "debug.log")
    private static let queue = DispatchQueue(label: "palmpad.debuglog")
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
    #endif

    static func write(_ line: String) {
        #if DEBUG
        let stamped = "\(formatter.string(from: Date())) \(line)\n"
        queue.async {
            let data = Data(stamped.utf8)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                if let size = try? handle.seekToEnd(), size > 256_000 {
                    try? handle.truncate(atOffset: 0)
                }
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
        #endif
    }
}
