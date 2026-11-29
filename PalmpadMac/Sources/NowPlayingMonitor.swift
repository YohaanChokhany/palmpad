import AppKit
import CryptoKit
import PalmpadKit
import SQLite3
import os

/// What the Mac is playing, for the phone's Now Playing card (design doc 5.7).
///
/// macOS 15.4 and later only give Now Playing information to Apple-signed processes, so the
/// helper can't ask MediaRemote itself. Instead it runs one long-lived `osascript`
/// (JavaScript for Automation, Apple-signed) that polls MediaRemote every 0.15 s and
/// prints a JSON line whenever something changes. Seeking goes through a one-off `osascript`
/// the same way. Play/pause and track changes are media key presses, which every app
/// honours and need nothing private.
///
/// Artwork: MediaRemote's current API gives only an artwork id, so the image comes from
/// Music's public AppleScript interface when Music is playing; other apps get their icon.
///
/// Callbacks and state live on `queue` (the server queue).
final class NowPlayingMonitor {
    private static let log = Logger.helper("nowplaying")
    var onNowPlaying: ((NowPlaying?) -> Void)?
    var onImage: ((ImageAsset) -> Void)?

    private let queue: DispatchQueue
    private var process: Process?
    private var buffer = Data()
    private(set) var current: NowPlaying?
    private var receivedAt = Date()
    /// The last seek sent, until the app has had time to show it. The polled position lags a
    /// seek by a few hundred ms (more in browsers), so quick repeated skips must start from
    /// here, or three taps of 10 s move only 10 s.
    private var lastSeek: (target: Double, at: Date, rate: Double)?
    private static let seekSettleTime: TimeInterval = 1.5
    private var images: [String: ImageAsset] = [:]
    private var pendingImages: Set<String> = []
    /// App icon ids to the bundle's modification dates when the icon was last drawn.
    private var iconStamps: [String: [Date]] = [:]
    /// Browser items: "bundle|title" to the playing tab's icon id; nil while looking or when
    /// nothing was found.
    private var siteIcons: [String: String?] = [:]

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    var isRunning: Bool { process != nil }

    /// Everything a newly subscribed phone needs: the current item and its images.
    var snapshot: (NowPlaying?, [ImageAsset]) {
        guard let current else { return (nil, []) }
        var assets: [ImageAsset] = []
        if let id = current.artworkID, let image = images[id] { assets.append(image) }
        if let bundle = current.appBundleID, let icon = images[ImageAsset.appIconID(bundle)] { assets.append(icon) }
        return (positioned(current), assets)
    }

    func start() {
        guard process == nil else { return }
        let process = Self.javaScript(Self.monitorScript)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            self.queue.async { self.received(data) }
        }
        process.terminationHandler = { [weak self] _ in
            pipe.fileHandleForReading.readabilityHandler = nil
            self?.queue.async { self?.process = nil }
        }
        do {
            try process.run()
            self.process = process
        } catch {
            NSLog("Now Playing monitor failed to start: \(error)")
        }
    }

    func stop() {
        process?.terminate()
        process = nil
        buffer.removeAll()
    }

    // MARK: Commands

    func perform(_ command: MediaCommand) {
        switch command {
        case .subscribe:
            break   // handled by the server
        case .togglePlayPause:
            MediaKeys.press(.playPause)
        case .nextTrack:
            MediaKeys.press(.next)
        case .previousTrack:
            MediaKeys.press(.previous)
        case .seek(let position):
            seek(to: position)
        case .skip(let seconds):
            guard let current else { return }
            if current.canSeek {
                seek(to: skipBase(current) + seconds)
            } else {
                let command = seconds > 0 ? Command.skipForward : .skipBack
                runMediaRemote("$.MRMediaRemoteSendCommand(\(command.rawValue), $({ kMRMediaRemoteOptionSkipInterval: \(abs(seconds)) }));")
            }
        case .showApp:
            guard let bundle = current?.appBundleID else { return }
            DispatchQueue.main.async {
                NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.activate()
            }
        }
    }

    /// Where a skip starts: the last seek's target (moved on by the play rate) while the app
    /// may not have caught up with it, else the polled position.
    private func skipBase(_ item: NowPlaying) -> Double {
        if let last = lastSeek {
            let since = Date().timeIntervalSince(last.at)
            if since < Self.seekSettleTime { return last.target + last.rate * since }
        }
        return positioned(item).elapsed
    }

    private func seek(to position: Double) {
        var target = max(position, 0)
        if let duration = current?.duration { target = min(target, max(duration - 0.5, 0)) }
        lastSeek = (target, Date(), current?.rate ?? 0)
        // Apps hear a seek as the change-position command with the position as an option;
        // Dia only honours that. Music also honours the direct MRMediaRemoteSetElapsedTime.
        // Both carry the same target, so sending both is safe. The monitor sees the jump on
        // its next poll and reports the new position.
        runMediaRemote("""
        $.MRMediaRemoteSendCommand(\(Command.changePosition.rawValue), $({ kMRMediaRemoteOptionPlaybackPosition: \(target) }));
        $.MRMediaRemoteSetElapsedTime(\(target));
        """)
    }

    /// Runs MediaRemote calls in a one-off `osascript`, the Apple-signed host they need.
    ///
    /// Keep the delay at the end: mediaremoted checks each command's sender by its code
    /// signature and silently drops the command if the process has already exited.
    private func runMediaRemote(_ calls: String) {
        let script = """
        ObjC.import('Foundation');
        $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
        ObjC.bindFunction('MRMediaRemoteSetElapsedTime', ['void', ['double']]);
        ObjC.bindFunction('MRMediaRemoteSendCommand', ['bool', ['int', 'id']]);
        \(calls)
        delay(0.5);
        """
        let process = Self.javaScript(script)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    /// `osascript` running JavaScript for Automation; not started yet.
    private static func javaScript(_ script: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script]
        return process
    }

    /// MediaRemote's command numbers, as listed in its supported commands.
    private enum Command: Int {
        case nextTrack = 4, previousTrack = 5, skipForward = 17, skipBack = 18, changePosition = 24
    }

    // MARK: Monitor output

    private struct Line: Decodable {
        var title: String
        var artist: String?
        var album: String?
        var duration: Double?
        var elapsed: Double
        var rate: Double
        var bundleID: String?
        var artworkID: String?
        var commands: [Int]
    }

    private func received(_ data: Data) {
        guard !data.isEmpty else { return }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let lineData = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let line = try? JSONDecoder().decode(Line?.self, from: lineData) else { continue }
            update(line)
        }
    }

    private func update(_ line: Line?) {
        guard let line, !line.title.isEmpty else {
            current = nil
            onNowPlaying?(nil)
            return
        }
        let commands = Set(line.commands.compactMap(Command.init))
        var item = NowPlaying(
            title: line.title,
            artist: line.artist ?? "",
            album: line.album ?? "",
            appBundleID: line.bundleID,
            appName: line.bundleID.flatMap(Self.appName),
            duration: (line.duration ?? 0) > 0 ? line.duration : nil,
            elapsed: line.elapsed,
            rate: line.rate,
            artworkID: nil,
            canSeek: commands.contains(.changePosition),
            canSkip: commands.contains(.skipForward) || commands.contains(.skipBack),
            canChangeTrack: commands.contains(.nextTrack) || commands.contains(.previousTrack)
        )
        if line.bundleID == "com.apple.Music", let key = line.artworkID {
            // Track identity plus artwork id: Music reuses one artwork id across an album.
            let id = "music:\(key)"
            item.artworkID = id
            // Needs Automation permission for Music (macOS asks once).
            fetchImage(id) {
                var error: NSDictionary?
                let script = NSAppleScript(source: "tell application \"Music\" to get raw data of artwork 1 of current track")
                let data = script?.executeAndReturnError(&error).data
                return data.flatMap { Self.resizedJPEG($0, side: 300) }
            }
        }
        if let bundle = line.bundleID {
            refreshIcon(bundle: bundle)
            if item.artworkID == nil, let site = siteIconID(bundle: bundle, title: line.title) { item.artworkID = site }
        }
        current = item
        receivedAt = Date()
        onNowPlaying?(item)
    }

    /// The current item with `elapsed` advanced to now.
    private func positioned(_ item: NowPlaying) -> NowPlaying {
        var item = item
        item.elapsed = item.elapsed(after: Date().timeIntervalSince(receivedAt))
        return item
    }

    // MARK: Images

    /// Draws an app's icon when it first plays and again whenever its bundle changes on disk
    /// (an update replaces the bundle, a custom icon from Finder adds a file to it). Two
    /// file dates per report, so nothing is drawn while the app stays the same.
    private func refreshIcon(bundle: String) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return }
        let id = ImageAsset.appIconID(bundle)
        let stamp = [app, app.appendingPathComponent("Contents/Info.plist")]
            .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        guard iconStamps[id] != stamp, !pendingImages.contains(id) else { return }
        if iconStamps[id] != nil { Self.log.info("\(bundle, privacy: .public) changed on disk; redrawing its icon") }
        iconStamps[id] = stamp
        fetchImage(id, again: true) { Self.png(NSWorkspace.shared.icon(forFile: app.path), side: 128) }
    }

    /// Makes an image on the main thread (AppKit and NSAppleScript belong there), then keeps
    /// it and sends it. Once per id unless `again`.
    private func fetchImage(_ id: String, again: Bool = false, make: @escaping () -> Data?) {
        guard again || images[id] == nil, !pendingImages.contains(id) else { return }
        pendingImages.insert(id)
        DispatchQueue.main.async { [weak self] in
            let data = make()
            self?.queue.async {
                guard let self else { return }
                self.pendingImages.remove(id)
                if let data { self.publish(ImageAsset(id: id, data: data)) }
            }
        }
    }

    /// Keeps and sends an image, unless it is the one already sent under that id.
    private func publish(_ asset: ImageAsset) {
        guard images[asset.id] != asset else { return }
        images[asset.id] = asset
        onImage?(asset)
    }

    // MARK: Website icons

    /// Browsers whose tabs can be read over Apple events, and the tab property that holds the
    /// page title: "title" in Chromium's dictionary, "name" in Safari's. Add a Chromium
    /// browser to `SiteIcon.chromiumProfiles` and it is picked up here too.
    private static let browsers = SiteIcon.chromiumProfiles.mapValues { _ in "title" }
        .merging(["com.apple.Safari": "name"]) { chromium, _ in chromium }

    /// For a browser playing `title`: the image id of the playing tab's icon once it is
    /// ready, else nil. The first call for an item starts the lookup: find the tab whose
    /// title contains what is playing, load that tab's icon (`SiteIcon`), then report the
    /// item again with the icon as its artwork (the phone badges it with the browser's icon).
    private func siteIconID(bundle: String, title: String) -> String? {
        guard let property = Self.browsers[bundle] else { return nil }
        let key = "\(bundle)|\(title)"
        if let known = siteIcons[key] { return known }
        siteIcons[key] = .some(nil)   // looking; a miss stays a miss for this item
        // NSAppleScript on main, as for Music. Needs Automation permission for the browser.
        DispatchQueue.main.async { [weak self] in
            let tabs = Self.browserTabs(bundle: bundle, titleProperty: property)
            let page = Self.playingTab(title: title, tabs: tabs)
            Self.log.info("Site lookup: \(tabs.count, privacy: .public) tabs, page \(page?.host() ?? "none", privacy: .public)")
            guard let page else { return }
            Task { [weak self] in
                let found = await SiteIcon.load(page: page, browser: bundle)
                let png = found.flatMap { Self.png($0.image, side: 180) }
                Self.log.info("Site icon from \(found?.source ?? "nowhere", privacy: .public)")
                guard let self, let found, let png else { return }
                let id = "site:" + SiteIcon.shortHash(found.source)
                self.queue.async {
                    self.siteIcons[key] = id
                    self.publish(ImageAsset(id: id, data: png))
                    self.siteIconReady(id: id, for: key)
                }
            }
        }
        return nil
    }

    /// Every tab's title and address.
    private static func browserTabs(bundle: String, titleProperty: String) -> [(title: String, url: String)] {
        // The separator is set outside the `tell`: inside it, `tab` means the browser's tab
        // class, not the tab character, and every lookup came back empty.
        let source = """
        set sep to ASCII character 9
        set out to ""
        tell application id "\(bundle)"
          repeat with w in windows
            repeat with t in tabs of w
              set out to out & (\(titleProperty) of t) & sep & (URL of t) & linefeed
            end repeat
          end repeat
        end tell
        return out
        """
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        guard let text = result?.stringValue else {
            if let error { log.error("Reading \(bundle, privacy: .public) tabs failed: \(error, privacy: .public)") }
            return []
        }
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
    }

    /// The address of the tab playing `title`: its page title contains the media title
    /// (YouTube titles tabs "Title - YouTube"), or the other way round.
    private static func playingTab(title: String, tabs: [(title: String, url: String)]) -> URL? {
        let wanted = title.lowercased()
        let match = tabs.first { $0.title.lowercased().contains(wanted) }
            ?? tabs.first { !$0.title.isEmpty && wanted.contains($0.title.lowercased()) }
        return match.flatMap { URL(string: $0.url) }
    }

    /// The icon arrived: if the same item is still playing, report it again with the icon.
    private func siteIconReady(id: String, for key: String) {
        guard var item = current, item.artworkID == nil,
              let bundle = item.appBundleID, "\(bundle)|\(item.title)" == key else { return }
        item.artworkID = id
        current = item
        onNowPlaying?(positioned(item))
    }

    private static func appName(_ bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private static func resizedJPEG(_ data: Data, side: Int) -> Data? {
        guard let image = NSImage(data: data), let rep = bitmap(image, side: side) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82])
    }

    private static func png(_ image: NSImage, side: Int) -> Data? {
        bitmap(image, side: side)?.representation(using: .png, properties: [:])
    }

    private static func bitmap(_ image: NSImage, side: Int) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    // MARK: Monitor script

    /// Polls MediaRemote every 0.15 s and prints one JSON line (or `null`) when anything but
    /// the steadily advancing position changes, or when the position jumps (a seek).
    private static let monitorScript = #"""
    ObjC.import('Foundation');
    $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
    const R = $.NSClassFromString('MRNowPlayingRequest');
    const out = $.NSFileHandle.fileHandleWithStandardOutput;
    const unwrap = v => (v === undefined || v === null || v.isNil()) ? null : ObjC.unwrap(v);
    function snapshot() {
      const item = R.localNowPlayingItem;
      if (item.isNil()) return null;
      const info = item.nowPlayingInfo;
      if (info.isNil()) return null;
      const get = k => info.objectForKey('kMRMediaRemoteNowPlayingInfo' + k);
      const playing = R.localIsPlaying;
      const rate = playing ? (unwrap(get('PlaybackRate')) || 1) : 0;
      let elapsed = unwrap(get('ElapsedTime')) || 0;
      const ts = get('Timestamp');
      if (rate > 0 && ts && !ts.isNil()) elapsed += rate * (-ts.timeIntervalSinceNow);
      const path = R.localNowPlayingPlayerPath;
      const client = path.isNil() ? null : path.client;
      const commands = [];
      const supported = R.localSupportedCommands;
      if (!supported.isNil()) for (let i = 0; i < supported.count; i++) {
        const c = supported.objectAtIndex(i);
        if (c.enabled) commands.push(c.command);
      }
      return {
        title: unwrap(get('Title')) || '', artist: unwrap(get('Artist')), album: unwrap(get('Album')),
        duration: unwrap(get('Duration')), elapsed: elapsed, rate: rate,
        bundleID: (client && !client.isNil()) ? unwrap(client.bundleIdentifier) : null,
        artworkID: unwrap(get('ArtworkIdentifier')), commands: commands.sort((a, b) => a - b),
      };
    }
    let lastKey = '', lastElapsed = 0, lastRate = 0, lastTime = 0;
    while (true) {
      let s = null;
      try { s = snapshot(); } catch (e) { s = null; }
      const now = Date.now() / 1000;
      const key = s ? JSON.stringify(Object.assign({}, s, { elapsed: 0 })) : 'null';
      const jumped = s && Math.abs(s.elapsed - (lastElapsed + lastRate * (now - lastTime))) > 1.5;
      if (key !== lastKey || jumped) {
        out.writeData($(JSON.stringify(s) + '\n').dataUsingEncoding($.NSUTF8StringEncoding));
        lastKey = key;
      }
      if (s) { lastElapsed = s.elapsed; lastRate = s.rate; lastTime = now; }
      // A snapshot takes about 2 ms; 0.5 s made changes on the Mac reach the phone late.
      delay(0.15);
    }
    """#
}

/// The Mac's media keys, posted as the keyboard would send them.
enum MediaKeys {
    enum Key: Int32 {
        // NX_KEYTYPE_* from IOKit's ev_keymap.h.
        case soundUp = 0, soundDown = 1, mute = 7
        case brightnessUp = 2, brightnessDown = 3
        case playPause = 16, next = 17, previous = 18
    }

    /// `fine` holds Shift and Option, which makes the volume and brightness keys move a
    /// quarter step (1/64).
    static func press(_ key: Key, fine: Bool = false) {
        post(key, down: true, fine: fine)
        post(key, down: false, fine: fine)
    }

    private static func post(_ key: Key, down: Bool, fine: Bool) {
        // System-defined event, subtype 8 (aux control button); data1 packs the key code in
        // the high 16 bits and the key state (0xA down, 0xB up) in bits 8 to 15.
        var flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
        if fine { flags.formUnion([.shift, .option]) }
        let data1 = Int((key.rawValue << 16) | ((down ? 0xA : 0xB) << 8))
        let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags,
                                       timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                                       data1: data1, data2: -1)
        event?.cgEvent?.post(tap: .cghidEventTap)
    }
}

/// The icon a browser tab shows, as sharp as can be had.
///
/// 1. The browser's own favicon cache (Chromium's `Favicons` SQLite file in each profile)
///    says which icon the tab uses. Don't guess from the site instead: behind a bot check
///    the helper gets a generic favicon.ico rather than the icon the page declares.
/// 2. An inline `data:` icon is decoded and drawn at full size.
/// 3. Otherwise a larger version is tried from the network: the page's declared icons
///    (a big `rel=icon` first, then apple-touch-icon), then the cached icon's own address.
/// 4. Failing that, the cache's own bitmap (16 or 32 px; right icon, a bit soft).
/// Nothing goes to a third-party icon service. Safari's cache is privacy-protected, so
/// Safari tabs only get the network steps.
enum SiteIcon {
    private static let log = Logger.helper("nowplaying")

    struct Found {
        var image: NSImage
        /// Where it came from, for the image id (a different icon gets a different id, so
        /// the phone doesn't keep showing an old one it cached).
        var source: String
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        // A browser's user agent: with the default one YouTube serves a stripped page that
        // declares only a 16 px favicon.ico.
        config.httpAdditionalHeaders = ["User-Agent":
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"]
        return URLSession(configuration: config)
    }()

    /// Where each Chromium-based browser keeps its profiles, under Application Support.
    static let chromiumProfiles: [String: String] = [
        "com.ardia.browser": "com.ardia.browser/Chromium",
        "com.google.Chrome": "Google/Chrome",
        "com.brave.Browser": "BraveSoftware/Brave-Browser",
        "com.microsoft.edgemac": "Microsoft Edge",
        "company.thebrowser.Browser": "Arc/User Data",
        "com.vivaldi.Vivaldi": "Vivaldi",
    ]

    static func load(page: URL, browser: String) async -> Found? {
        let cached = cachedIcon(page: page, browser: browser)
        if let url = cached?.iconURL, url.hasPrefix("data:"), let image = decodeDataURL(url) {
            return Found(image: image, source: url)
        }
        // A large declared icon, from the page itself.
        if let (data, response) = try? await session.data(from: page),
           (response as? HTTPURLResponse)?.statusCode == 200 {
            let html = String(decoding: data.prefix(3_000_000), as: UTF8.self)
            let declared = declaredIcons(in: html, base: response.url ?? page)
            log.info("Page \(data.count, privacy: .public) bytes, \(declared.count, privacy: .public) declared icons: \(declared.map(\.lastPathComponent).joined(separator: " "), privacy: .public)")
            for url in declared {
                if let image = await download(url) { return Found(image: image, source: url.absoluteString) }
            }
        }
        if let cached {
            if let url = URL(string: cached.iconURL), let image = await download(url), image.size.width >= 64 {
                return Found(image: image, source: cached.iconURL)
            }
            if let data = cached.bitmap, let image = NSImage(data: data) {
                return Found(image: image, source: cached.iconURL + "#cache")
            }
        }
        guard cached == nil, let host = page.host() else { return nil }
        for path in ["/apple-touch-icon.png", "/favicon.ico"] {
            if let url = URL(string: "https://\(host)\(path)"), let image = await download(url) {
                return Found(image: image, source: url.absoluteString)
            }
        }
        return nil
    }

    static func shortHash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func download(_ url: URL) async -> NSImage? {
        guard url.scheme == "https" || url.scheme == "http",
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let image = NSImage(data: data), image.isValid, image.size.width >= 16 else { return nil }
        return image
    }

    /// `data:image/svg+xml,...` (percent-encoded) or `data:image/png;base64,...`.
    private static func decodeDataURL(_ url: String) -> NSImage? {
        guard let comma = url.firstIndex(of: ",") else { return nil }
        let header = url[..<comma]
        let body = String(url[url.index(after: comma)...])
        let data = header.hasSuffix(";base64")
            ? Data(base64Encoded: body.removingPercentEncoding ?? body)
            : (body.removingPercentEncoding ?? body).data(using: .utf8)
        guard let data, let image = NSImage(data: data), image.isValid else { return nil }
        return image
    }

    /// The tab's icon address and the cache's largest bitmap of it, from the most recently
    /// written profile that knows the page.
    private static func cachedIcon(page: URL, browser: String) -> (iconURL: String, bitmap: Data?)? {
        guard let root = chromiumProfiles[browser] else { return nil }
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support").appendingPathComponent(root)
        let profiles = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let databases = profiles.map { $0.appendingPathComponent("Favicons") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .sorted { modified($0) > modified($1) }
        for database in databases {
            if let found = query(database, page: page.absoluteString) { return found }
        }
        return nil
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// Read-only and `immutable`, so the browser's lock on its own file doesn't matter.
    private static func query(_ database: URL, page: String) -> (iconURL: String, bitmap: Data?)? {
        var handle: OpaquePointer?
        let uri = "file:\(database.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? database.path)?immutable=1"
        guard sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            return nil
        }
        defer { sqlite3_close(handle) }
        let sql = """
        SELECT f.url, b.image_data FROM icon_mapping m JOIN favicons f ON f.id = m.icon_id
        LEFT JOIN favicon_bitmaps b ON b.icon_id = f.id WHERE m.page_url = ?
        ORDER BY b.width DESC LIMIT 1
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        // SQLITE_TRANSIENT: SQLite copies the string, since Swift's temporary may not outlive the call.
        sqlite3_bind_text(statement, 1, page, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return nil }
        let iconURL = String(cString: text)
        var bitmap: Data?
        if let bytes = sqlite3_column_blob(statement, 1) {
            bitmap = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 1)))
        }
        return (iconURL, bitmap)
    }

    /// `<link rel="...icon..." href=... sizes=...>` tags worth trying, best first: an icon
    /// declared at 64 px or more (what the tab shows, only bigger), then apple-touch-icon.
    private static func declaredIcons(in html: String, base: URL) -> [URL] {
        guard let tag = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive]) else { return [] }
        func attribute(_ name: String, in text: String) -> String? {
            let pattern = "\\s\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            for group in 1...3 {
                if let range = Range(match.range(at: group), in: text) { return String(text[range]) }
            }
            return nil
        }
        var found: [(url: URL, score: Int)] = []
        for match in tag.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range, in: html) else { continue }
            let text = String(html[range])
            guard let rel = attribute("rel", in: text)?.lowercased(), rel.contains("icon"),
                  !rel.contains("mask"), let href = attribute("href", in: text),
                  let url = URL(string: href.replacingOccurrences(of: "&amp;", with: "&"), relativeTo: base)?.absoluteURL else { continue }
            let size = attribute("sizes", in: text).flatMap { Int($0.lowercased().split(separator: "x").first ?? "") } ?? 0
            if rel.contains("apple-touch-icon") {
                found.append((url, 1))
            } else if size >= 64 || url.pathExtension.lowercased() == "svg" {
                found.append((url, 1000 + size))
            }
        }
        return found.sorted { $0.score > $1.score }.map(\.url)
    }
}
