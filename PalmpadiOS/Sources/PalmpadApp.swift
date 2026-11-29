import SwiftUI

// `@main` marks the entry point. A SwiftUI `App` describes its windows as a `Scene`;
// `some Scene` / `some View` mean "a specific type the compiler infers, which I don't spell out".
@main
struct PalmpadApp: App {
    init() {
        // Runs in the background too, so the Live Activity follows the Mac while the app is
        // awake. `sync` also starts it when playback starts and ends it when nothing is loaded.
        Session.shared.onMediaChanged = {
            Task { @MainActor in NowPlayingActivity.shared.sync() }
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
