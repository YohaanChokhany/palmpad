import AppKit
import PalmpadKit
import SwiftUI

/// The helper's Settings window (D21 redesign, 2026-11-29): a sidebar like macOS's own System
/// Settings, with the iPhone Settings' coloured icon squares, in an AppKit window so the menu
/// bar app can open it from the panel.
final class PreferencesWindowController {
    private let preferences: HelperPreferences
    private let model: HelperModel
    private var window: NSWindow?

    init(preferences: HelperPreferences, model: HelperModel) {
        self.preferences = preferences
        self.model = model
    }

    func show(section: SettingsSection = .general) {
        preferences.refreshAll()
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(preferences: preferences, model: model))
            let window = NSWindow(contentViewController: hosting)
            window.title = "Palmpad Settings"
            window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 700, height: 500))
            window.center()
            self.window = window
        }
        // A menu bar app isn't active by default; without this the window opens behind others.
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, iPhones, connection, gestures, permissions, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .iPhones: "iPhones"
        case .connection: "Connection"
        case .gestures: "Gestures"
        case .permissions: "Permissions"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .iPhones: "iphone.gen3"
        case .connection: "wifi"
        case .gestures: "hand.draw.fill"
        case .permissions: "lock.shield.fill"
        case .about: "info"
        }
    }

    var color: Color {
        switch self {
        case .general: .gray
        case .iPhones: .blue
        case .connection: .green
        case .gestures: .orange
        case .permissions: .indigo
        case .about: .gray
        }
    }
}

/// A white symbol on a coloured rounded square, as the iPhone's Settings draws them.
private struct IconSquare: View {
    var symbol: String
    var color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(color.gradient, in: .rect(cornerRadius: 5, style: .continuous))
    }
}

struct SettingsView: View {
    @Bindable var preferences: HelperPreferences
    var model: HelperModel
    @State private var section: SettingsSection? = .general
    @State private var forgetting: PairedDevice?
    @State private var permissions: [MacInfo.Permission] = []
    @State private var info: MacInfo?
    private let reporter = MacInfoReporter()

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $section) { section in
                Label {
                    Text(section.title)
                } icon: {
                    IconSquare(symbol: section.symbol, color: section.color)
                }
                .tag(section)
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            Form { detail }
                .formStyle(.grouped)
                .navigationTitle(section?.title ?? "")
        }
        .frame(minWidth: 700, minHeight: 500)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Login Items, notifications and permissions can change in System Settings.
            preferences.refreshAll()
            refreshPermissions()
        }
        .task { refreshPermissions() }
        .confirmationDialog("Forget \(forgetting?.name ?? "this iPhone")?",
                            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } })) {
            Button("Forget iPhone", role: .destructive) {
                if let forgetting { preferences.forget(forgetting) }
            }
        } message: {
            Text("It's disconnected at once and has to scan a new pairing code to connect again.")
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch section ?? .general {
        case .general: general
        case .iPhones: iPhones
        case .connection: connection
        case .gestures: gestures
        case .permissions: permissionList
        case .about: about
        }
    }

    // MARK: General

    @ViewBuilder
    private var general: some View {
        Section {
            Toggle("Open at login", isOn: $preferences.openAtLogin)
                .disabled(!preferences.canOpenAtLogin)
            if preferences.loginStatus == .requiresApproval {
                LabeledContent("Waiting for your approval in Login Items") {
                    Button("Open Login Items…") { preferences.openLoginItemsSettings() }
                }
            }
            if let error = preferences.loginError {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            LabeledContent("Setup guide") {
                Button("Open…") { model.actions.openSetupGuide() }
            }
        } footer: {
            if !preferences.canOpenAtLogin {
                Text("Available when Palmpad runs from the Applications folder.")
            }
        }
        Section {
            Toggle("Notify when an iPhone connects or disconnects", isOn: $preferences.notifyOnConnect)
            if preferences.notifyOnConnect, preferences.notificationStatus == .denied {
                LabeledContent("Notifications are off for Palmpad") {
                    Button("Open Notification Settings…") { SystemSettings.notifications.open() }
                }
            }
        } footer: {
            Text("For a Disconnect button that stays on screen, set Palmpad's notifications to Alerts in System Settings.")
        }
    }

    // MARK: iPhones

    @ViewBuilder
    private var iPhones: some View {
        Section {
            if preferences.paired.isEmpty {
                Text("No iPhone paired yet.")
                    .foregroundStyle(.secondary)
            }
            ForEach(preferences.paired, id: \.fingerprint) { device in
                phoneRow(device)
            }
            Button("Pair iPhone…") { model.actions.pair() }
                .disabled(!model.enabled)
        } footer: {
            Text("One iPhone can use this Mac at a time. Another one is turned away, and can take over from its own screen.")
        }
    }

    private func phoneRow(_ device: PairedDevice) -> some View {
        let phone = model.phones.first { $0.fingerprint == device.fingerprint }
        return HStack(spacing: 12) {
            Image(systemName: "iphone.gen3")
                .font(.title2)
                .foregroundStyle(phone == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                HStack(spacing: 5) {
                    if phone != nil {
                        Circle().fill(.green).frame(width: 6, height: 6)
                    }
                    Text(phone.map(connectedDetail) ?? "Paired \(device.pairedAt.formatted(date: .abbreviated, time: .omitted))")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if phone != nil {
                Button("Disconnect") { model.actions.disconnect(device.fingerprint) }
            }
            Button("Forget…") { forgetting = device }
        }
    }

    private func connectedDetail(_ phone: ConnectedPhone) -> String {
        var parts = ["Connected", phone.direct ? "AirDrop" : "Wi-Fi"]
        if let rtt = phone.roundTripMs { parts.append(String(format: "%.0f ms", rtt)) }
        return parts.joined(separator: " · ")
    }

    // MARK: Connection

    @ViewBuilder
    private var connection: some View {
        Section {
            Picker("Disconnect after", selection: $preferences.idleMinutes) {
                ForEach(HelperPreferences.idleChoices, id: \.self) { minutes in
                    Text(minutes == 0 ? "Never" : "\(minutes) minutes without use").tag(minutes)
                }
            }
        } footer: {
            Text("Playing media with Now Playing open on the iPhone doesn't count as unused.")
        }
        Section {
            LabeledContent("Wake for network access", value: wakeSummary)
            Button("Open Battery Options…") { SystemSettings.battery.open() }
        } header: {
            Text("Waking from the iPhone")
        } footer: {
            Text("A sleeping Mac wakes when the iPhone reconnects, if Wake for network access allows it.")
        }
    }

    private var wakeSummary: String {
        func word(_ on: Bool?) -> String { on == true ? "on" : "off" }
        let (power, battery) = preferences.wakeOnNetwork
        switch (power, battery) {
        case (nil, nil): return "Unknown"
        case (_, nil): return power == true ? "On" : "Off"
        default: return "On power: \(word(power)), on battery: \(word(battery))"
        }
    }

    // MARK: Gestures

    @ViewBuilder
    private var gestures: some View {
        Section {
            Toggle("Native pinch zoom", isOn: $preferences.nativeMagnify)
            Toggle("Native Space swipes", isOn: $preferences.nativeSwipes)
        } footer: {
            Text("Native gestures use macOS's own trackpad events. Off, the helper presses the matching keyboard shortcuts instead.")
        }
        Section {
            if model.shortcutProblems.isEmpty {
                Label("Mission Control and Spaces shortcuts are on", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                LabeledContent {
                    Button("Open Keyboard Shortcuts…") { SystemSettings.keyboard.open() }
                } label: {
                    Label("Off: " + model.shortcutProblems.joined(separator: ", "), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Shortcuts for swipes")
        }
    }

    // MARK: Permissions

    /// The same list the iPhone shows on the Mac's page, under "On the Mac".
    @ViewBuilder
    private var permissionList: some View {
        Section {
            ForEach(permissions) { permission in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: symbol(permission.state))
                        .foregroundStyle(color(permission.state))
                        .font(.body.weight(.semibold))
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(permission.name)
                        if !permission.detail.isEmpty {
                            Text(permission.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if permission.state == .denied, let fix = fixPane(permission.name) {
                        Button("Open Settings…") { fix.open() }
                    }
                }
            }
        } footer: {
            Text("Your iPhone shows the same list on this Mac's page.")
        }
    }

    private func symbol(_ state: MacInfo.Permission.State) -> String {
        switch state {
        case .granted: "checkmark.circle.fill"
        case .denied: "exclamationmark.triangle.fill"
        case .unknown: "questionmark.circle"
        }
    }

    private func color(_ state: MacInfo.Permission.State) -> Color {
        switch state {
        case .granted: .green
        case .denied: .orange
        case .unknown: .secondary
        }
    }

    private func fixPane(_ name: String) -> SystemSettings? {
        switch name {
        case "Accessibility": .accessibility
        case "Gesture shortcuts": .keyboard
        case "Notifications": .notifications
        case "Music", "System Events": .automation
        default: nil
        }
    }

    private func refreshPermissions() {
        reporter.onChange = { info in
            DispatchQueue.main.async {
                self.permissions = info.permissions
                self.info = info
            }
        }
        reporter.refresh(force: true)
        // The notification answer arrives asynchronously; the second report carries it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { reporter.refresh(force: true) }
    }

    // MARK: About

    @ViewBuilder
    private var about: some View {
        Section {
            HStack(spacing: 16) {
                if let picture = model.macPicture {
                    Image(nsImage: picture)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 84, height: 64)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.macName).font(.title3.bold())
                    if let info {
                        Text(info.model).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 4)
        }
        Section {
            if let info {
                LabeledContent("Software", value: info.systemVersion)
                LabeledContent("Helper", value: info.helperVersion)
            }
            LabeledContent("Protocol", value: "\(PalmpadKit.protocolVersion)")
            if let fingerprint = model.fingerprint {
                LabeledContent("Certificate") {
                    Text("\(fingerprint)")
                        .font(.caption.monospaced())
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
            }
        } footer: {
            Text("A paired iPhone trusts only this certificate. Its page for this Mac shows the same fingerprint.")
        }
    }
}
