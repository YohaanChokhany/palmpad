import AppKit
import PalmpadKit
import SwiftUI
import UserNotifications

/// The setup guide (D21 step 3, 2026-11-29): everything the helper needs, one page at a time,
/// each check turning green the moment it's done in System Settings, ending with the iPhone
/// paired. Opens on first launch instead of macOS's bare Accessibility prompt; later from
/// Settings, General. A rerun skips what's already done.
final class SetupGuideController: NSWindowController, NSWindowDelegate {
    static let completedKey = "setupGuideCompleted"
    static var completed: Bool { UserDefaults.standard.bool(forKey: completedKey) }

    var onClose: (() -> Void)?

    init(model: HelperModel, preferences: HelperPreferences, pairing: PairingFlow, startPairing: @escaping () -> Void) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 540),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Set Up Palmpad"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        let steps = SetupStep.steps(model: model, preferences: preferences, rerun: Self.completed)
        window.contentViewController = NSHostingController(rootView: SetupGuideView(
            steps: steps, model: model, preferences: preferences, pairing: pairing, startPairing: startPairing,
            finish: { [weak self] in
                UserDefaults.standard.set(true, forKey: Self.completedKey)
                self?.window?.performClose(nil)
            }))
        window.setContentSize(NSSize(width: 560, height: 540))
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        // macOS doesn't let an app take focus from the one in use, so `activate` alone left the
        // guide behind other windows on first launch. Bring it to the front regardless.
        window?.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }
}

enum SetupStep: Hashable {
    case welcome, iPhoneApp, applications, accessibility, shortcuts, notifications, waking, pair, done

    /// The pages to show. A rerun leaves out what's already done (and the install page).
    static func steps(model: HelperModel, preferences: HelperPreferences, rerun: Bool) -> [SetupStep] {
        var steps: [SetupStep] = [.welcome]
        if !rerun { steps.append(.iPhoneApp) }
        if !preferences.canOpenAtLogin { steps.append(.applications) }
        if !rerun || !model.accessibilityTrusted { steps.append(.accessibility) }
        if !rerun || !model.shortcutProblems.isEmpty { steps.append(.shortcuts) }
        if !rerun || preferences.notificationStatus != .authorized { steps.append(.notifications) }
        if !rerun { steps.append(.waking) }
        steps += [.pair, .done]
        return steps
    }
}

struct SetupGuideView: View {
    let steps: [SetupStep]
    var model: HelperModel
    var preferences: HelperPreferences
    var pairing: PairingFlow
    var startPairing: () -> Void
    var finish: () -> Void
    @State private var index = 0

    private var step: SetupStep { steps[index] }

    var body: some View {
        VStack(spacing: 0) {
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.horizontal, 40)
                .padding(.top, 36)
                .id(step)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .move(edge: .leading).combined(with: .opacity)))
            footer
        }
        .frame(width: 560, height: 540)
        .animation(.smooth, value: index)
        // Permissions and settings change in System Settings while this is open.
        .task {
            while !Task.isCancelled {
                model.refreshChecks()
                preferences.refreshNotificationStatus()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        // Reaching the pairing page puts up a fresh code, unless one is up or it paired.
        .onChange(of: step) { _, step in
            guard step == .pair else { return }
            switch pairing.phase {
            case .waiting, .paired: break
            case .expired: startPairing()
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Button("Back") { index -= 1 }
                .opacity(index == 0 ? 0 : 1)
                .disabled(index == 0)
            Spacer()
            HStack(spacing: 6) {
                ForEach(steps.indices, id: \.self) { i in
                    Circle()
                        .fill(i == index ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                        .frame(width: 7, height: 7)
                }
            }
            Spacer()
            if step == .done {
                Button("Done", action: finish)
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(continueTitle) { index += 1 }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
        .padding(20)
    }

    /// "Skip" for a step that isn't done yet but can be left for later.
    private var continueTitle: String {
        switch step {
        case .notifications where preferences.notificationStatus != .authorized: "Skip"
        case .pair where !isPaired && model.paired.isEmpty: "Skip"
        default: "Continue"
        }
    }

    private var isPaired: Bool {
        if case .paired = pairing.phase { return true }
        return false
    }

    // MARK: Pages

    @ViewBuilder
    private var page: some View {
        switch step {
        case .welcome: welcome
        case .iPhoneApp: iPhoneApp
        case .applications: applications
        case .accessibility: accessibility
        case .shortcuts: shortcuts
        case .notifications: notifications
        case .waking: waking
        case .pair: pair
        case .done: done
        }
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            if let picture = model.macPicture {
                Image(nsImage: picture)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 200, height: 140)
            }
            Text("Welcome to Palmpad")
                .font(.largeTitle.bold())
            Text("Your iPhone becomes a trackpad, keyboard and remote for \(model.macName). A few things to set up first; it takes a minute.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 20)
    }

    private var iPhoneApp: some View {
        StepPage(symbol: "iphone.gen3", color: .blue, title: "Install the iPhone app",
                 text: "Palmpad for iPhone isn't on the App Store. Install it from the project with Xcode and a free Apple ID.") {
            VStack(alignment: .leading, spacing: 10) {
                numbered(1, "In the project folder, run **xcodegen generate**, then open **Palmpad.xcodeproj**.")
                numbered(2, "Connect your iPhone, choose it as the run destination with the **PalmpadiOS** scheme, and click Run.")
                numbered(3, "On the iPhone, trust the developer: Settings, General, VPN & Device Management. Turn on Developer Mode if asked.")
                numbered(4, "A free account's builds stop opening after 7 days. Run it from Xcode again to renew.")
            }
        }
    }

    private var applications: some View {
        StepPage(symbol: "folder.fill", color: .blue, title: "Move to Applications",
                 text: "Palmpad is running from outside the Applications folder. From there it can open at login, and macOS keeps its permissions.",
                 done: preferences.canOpenAtLogin, doneText: "Running from Applications") {
            HStack {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }
                Button("Open Applications") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications"))
                }
            }
            Text("Drag it into Applications, quit it from the menu bar, and open it from there. This guide picks up where you left off.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var accessibility: some View {
        StepPage(symbol: "accessibility", color: .blue, title: "Allow Accessibility",
                 text: "This is how the iPhone moves the pointer, clicks and types. Without it, nothing reaches the Mac.",
                 done: model.accessibilityTrusted, doneText: "Accessibility is on") {
            Button("Open Accessibility Settings") {
                // Adds the helper to the list (and asks), then opens the pane.
                InputInjector.requestTrust()
                SystemSettings.accessibility.open()
            }
            Text("Turn on **Palmpad** in the list.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var shortcuts: some View {
        StepPage(symbol: "rectangle.3.group.fill", color: .purple, title: "Turn on the gesture shortcuts",
                 text: "Four-finger swipes press macOS's Mission Control and Spaces shortcuts, so those need to be on.",
                 done: model.shortcutProblems.isEmpty, doneText: "Mission Control and Spaces shortcuts are on") {
            if !model.shortcutProblems.isEmpty {
                Text("Off: " + model.shortcutProblems.joined(separator: ", ") + ".")
                    .foregroundStyle(.orange)
                Button("Open Keyboard Shortcuts") { SystemSettings.keyboard.open() }
                Text("In Mission Control, turn on Mission Control, Application windows, and Move left and right a space.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var notifications: some View {
        StepPage(symbol: "bell.badge.fill", color: .red, title: "Notifications",
                 text: "The Mac tells you whenever an iPhone connects or disconnects, so a connection you didn't make doesn't go unnoticed.",
                 done: preferences.notificationStatus == .authorized, doneText: "Notifications are on") {
            switch preferences.notificationStatus {
            case .denied:
                Button("Open Notification Settings") { SystemSettings.notifications.open() }
            case .authorized, .provisional:
                Text("For a Disconnect button that stays on screen, set the style to **Alerts** in Notification Settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            default:
                Button("Allow Notifications") {
                    UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in
                        DispatchQueue.main.async { preferences.refreshNotificationStatus() }
                    }
                }
            }
        }
    }

    private var waking: some View {
        StepPage(symbol: "moon.zzz.fill", color: .indigo, title: "Waking from the iPhone",
                 text: "Touching the trackpad wakes the screen. A sleeping Mac wakes when the iPhone reconnects, if Wake for network access allows it. Set it to Always to wake on battery too; that uses a little more battery while asleep.") {
            Button("Open Battery Options") { SystemSettings.battery.open() }
        }
    }

    private var pair: some View {
        VStack(spacing: 14) {
            Text("Pair your iPhone")
                .font(.title.bold())
            Text("Open Palmpad on your iPhone and scan this code. The Camera app works too.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            PairingCode(flow: pairing)
                .scaleEffect(0.85)
                .frame(height: 280)
            if !model.paired.isEmpty, !isPaired {
                Text("Already paired: " + model.paired.map(\.name).formatted(.list(type: .and)))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("You're set")
                .font(.largeTitle.bold())
                .frame(maxWidth: .infinity, alignment: .center)
            tip("hand.draw.fill", .orange, "Hold to drag", "Touch and hold until the tick, then move. Tap first to select by word.")
            tip("switch.2", .blue, "The control panel", "The button at the top right of the iPhone's trackpad: sleep, lock, brightness, volume, output.")
            tip("bolt.fill", .yellow, "Without opening the app", "Add Lock Mac or Mac Trackpad to Control Center or the Action button.")
            tip("menubar.rectangle", .gray, "The menu bar", "A dot on the icon while an iPhone is connected. Click it to disconnect or pause.")
        }
        .padding(.top, 8)
    }

    // MARK: Pieces

    private func numbered(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "\(number).circle.fill")
                .foregroundStyle(.tint)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tip(_ symbol: String, _ color: Color, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(color.gradient, in: .rect(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One step: its icon square, title and why, then what to do, and a green tick once done.
private struct StepPage<Actions: View>: View {
    var symbol: String
    var color: Color
    var title: String
    var text: String
    var done: Bool? = nil
    var doneText = ""
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 60, height: 60)
                .background(color.gradient, in: .rect(cornerRadius: 14, style: .continuous))
            Text(title)
                .font(.title.bold())
            Text(text)
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if done == true {
                Label(doneText, systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                    .transition(.opacity)
            } else {
                VStack(alignment: .leading, spacing: 10) { actions }
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.smooth, value: done)
    }
}
