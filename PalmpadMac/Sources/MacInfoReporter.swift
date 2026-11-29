import AppKit
import IOKit.ps
import PalmpadKit
import UserNotifications

/// What the phone's home page and Mac detail page show about this Mac (D14): model, macOS
/// and helper versions, battery, and whether the helper has what it needs from macOS.
///
/// Built on its own queue, because the Automation checks can block briefly. Every 10 s
/// while a phone is connected; `onChange` fires (on that queue) only when something moved.
final class MacInfoReporter {
    var onChange: ((MacInfo) -> Void)?

    private let queue = DispatchQueue(label: "palmpad.macinfo")
    private var timer: DispatchSourceTimer?
    private var last: MacInfo?
    /// Fetched asynchronously, so each report carries the answer from the one before.
    private var notifications: MacInfo.Permission.State = .unknown
    private static let interval: TimeInterval = 10

    func setWatching(_ on: Bool) {
        queue.async { [self] in
            if on, timer == nil {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now(), repeating: Self.interval)
                timer.setEventHandler { [weak self] in self?.refresh() }
                timer.resume()
                self.timer = timer
            } else if !on {
                timer?.cancel()
                timer = nil
            }
        }
    }

    /// Reports now if anything changed; `force` reports regardless (a phone just connected).
    func refresh(force: Bool = false) {
        queue.async { [self] in
            UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
                let state: MacInfo.Permission.State = switch settings.authorizationStatus {
                case .authorized, .provisional: .granted
                case .denied: .denied
                default: .unknown
                }
                self?.queue.async { self?.notifications = state }
            }
            let info = build()
            guard force || info != last else { return }
            last = info
            onChange?(info)
        }
    }

    func build() -> MacInfo {
        let identifier = Self.sysctl("hw.model") ?? "Mac"
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let build = Self.sysctl("kern.osversion").map { " (\($0))" } ?? ""
        let bundle = Bundle.main.infoDictionary ?? [:]
        let helperVersion = "\(bundle["CFBundleShortVersionString"] as? String ?? "?") (\(bundle["CFBundleVersion"] as? String ?? "?"))"
        return MacInfo(model: Self.productName ?? identifier, modelIdentifier: identifier,
                       systemVersion: "macOS \(version.majorVersion).\(version.minorVersion)\(build)",
                       helperVersion: helperVersion, battery: Self.battery, permissions: permissions())
    }

    // MARK: Permissions

    /// Also read directly by the Settings window.
    func permissions() -> [MacInfo.Permission] {
        let shortcutProblems = MissionControlShortcuts.problems()
        return [
            Self.permission("Accessibility", InputInjector.isTrusted ? .granted : .denied,
                            granted: "Moves the pointer, clicks and types.",
                            denied: "Needed for everything. On the Mac: System Settings, Privacy & Security, Accessibility, turn on Palmpad."),
            Self.permission("Gesture shortcuts", shortcutProblems.isEmpty ? .granted : .denied,
                            granted: "Mission Control and Spaces shortcuts are on, for swipes.",
                            denied: shortcutProblems.joined(separator: ", ") + ". Click Gestures limited in the helper's menu to fix."),
            Self.permission("Notifications", notifications,
                            granted: "Alerts you on the Mac when a phone connects.",
                            denied: "Off, so a connection you didn't make won't show. On the Mac: System Settings, Notifications, Palmpad.",
                            unknown: "macOS asks when a phone first connects."),
            Self.permission("Music", Self.automation("com.apple.Music"),
                            granted: "Shows Music's album artwork.",
                            denied: "Artwork from Music won't show. On the Mac: System Settings, Privacy & Security, Automation, Palmpad, turn on Music.",
                            unknown: "macOS asks the first time Music plays."),
            Self.permission("System Events", Self.automation("com.apple.systemevents"),
                            granted: "Switches Dark Mode from the control panel.",
                            denied: "Dark Mode can't be switched. On the Mac: System Settings, Privacy & Security, Automation, Palmpad, turn on System Events.",
                            unknown: "macOS asks the first time you switch Dark Mode."),
        ]
    }

    /// A permission with the wording for its state.
    private static func permission(_ name: String, _ state: MacInfo.Permission.State,
                                   granted: String, denied: String, unknown: String = "") -> MacInfo.Permission {
        let detail = switch state {
        case .granted: granted
        case .denied: denied
        case .unknown: unknown
        }
        return MacInfo.Permission(name: name, state: state, detail: detail)
    }

    /// Whether the helper may send Apple events to an app, without asking. An app that
    /// isn't running, or hasn't been asked about yet, reads as unknown.
    private static func automation(_ bundleID: String) -> MacInfo.Permission.State {
        var target = AEAddressDesc()
        let id = Data(bundleID.utf8)
        let created = id.withUnsafeBytes { AECreateDesc(DescType(typeApplicationBundleID), $0.baseAddress, id.count, &target) }
        guard created == noErr else { return .unknown }
        defer { AEDisposeDesc(&target) }
        switch AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), false) {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        default: return .unknown
        }
    }

    // MARK: Hardware

    /// A picture of this Mac for the phone: macOS's own icon for this computer, which is the
    /// model in its colour (the one About This Mac shows). Trimmed to the drawing, 600 px on
    /// its long side, PNG.
    static let picture: ImageAsset? = {
        guard let icon = NSImage(named: NSImage.computerName) else { return nil }
        var rect = NSRect(x: 0, y: 0, width: 1024, height: 1024)
        guard let full = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let trimmed = trim(full) else { return nil }
        let scale = min(1, 600 / CGFloat(max(trimmed.width, trimmed.height)))
        let width = Int((CGFloat(trimmed.width) * scale).rounded()), height = Int((CGFloat(trimmed.height) * scale).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(trimmed, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
        return ImageAsset(id: ImageAsset.macPictureID, data: png)
    }()

    /// The image cropped to its visible pixels (the icon has empty space around the Mac).
    private static func trim(_ image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 8 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        // Rows in the context's memory run top down, the same as `cropping(to:)` expects.
        return image.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    }

    /// "MacBook Air (M2, 2022)", from the device tree (Apple silicon); nil elsewhere.
    private static let productName: String? = {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        guard let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Data else { return nil }
        let name = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
        return name.isEmpty ? nil : name
    }()

    private static var battery: MacInfo.Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let max = description[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return MacInfo.Battery(level: Double(current) / Double(max),
                                   charging: description[kIOPSIsChargingKey] as? Bool ?? false,
                                   pluggedIn: description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }

    private static func sysctl(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}
