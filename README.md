# Palmpad

Your iPhone as a trackpad, keyboard and remote for your Mac.

Palmpad is two apps: an iPhone app you touch, and a small menu bar app on the Mac that turns your touches into real pointer, scroll, gesture and keyboard input. They talk directly over your local network, or over Apple's peer-to-peer Wi-Fi link when the two aren't on the same network, end-to-end encrypted and paired once with a QR code.

## What it does

- **Trackpad** with the gestures you know: tap and two-finger click, scroll with momentum, pinch to zoom, smart zoom, three-finger drag, four-finger swipes for Spaces and Mission Control, and hold to drag (tap first to select by word or line).
- **Keyboard** with a Mac key bar: Command, Option, Control, Escape, arrows, function keys.
- **Now Playing** from the Mac: artwork, scrubbing, volume and output, on the trackpad screen, the Lock Screen and the Dynamic Island.
- **Control panel**: sleep, lock, display off, keep awake, brightness, volume, sound output, Dark Mode.
- **Shortcuts, Siri, Control Center controls and a Home Screen widget** for one-tap Mac actions without opening the app.
- **Trackpad surfaces**: plain or textured, with Liquid Glass, gel or cushion reactions to your fingers.
- **On the Mac**: a menu bar panel showing who's connected (with Disconnect), connect and disconnect notifications, a setup guide, and one iPhone at a time.

## Requirements

- A Mac on macOS 26 or later, with Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
- An iPhone on iOS 26 or later.
- An Apple ID. A free one works; its builds stop opening on the iPhone after 7 days, so you re-run from Xcode now and then.

Palmpad isn't on the App Store, and the Mac app isn't notarized: you build both yourself.

## Build and install

1. Clone the repository.
2. `cp Config/Signing.xcconfig.example Config/Signing.xcconfig`, then set your team ID and a bundle ID prefix of your own. Signing is set here, not in Xcode's Signing tab, which `xcodegen` overwrites.
3. `xcodegen generate`, then open `Palmpad.xcodeproj`.
4. Run the **PalmpadMac** scheme. Palmpad appears in the menu bar and its setup guide opens: it walks through Accessibility, the gesture shortcuts and notifications, then shows a pairing code.
5. Run the **PalmpadiOS** scheme on your iPhone. On the first install, trust the developer in Settings, General, VPN & Device Management, and turn on Developer Mode if asked.
6. Open Palmpad on the iPhone and scan the code on the Mac.

Move the Mac app to Applications to let it open at login. Keep the same team and bundle ID prefix across builds, or macOS asks for Accessibility again.

The shared protocol has its own tests: `cd Packages/PalmpadKit && swift test`.

### Keeping the iPhone app from expiring

With a free Apple ID, the iPhone app stops opening 7 days after it was installed. `scripts/reinstall-iphone.sh install-agent` sets up a background job that checks every 15 minutes and reinstalls at most once a day, whenever the phone can be reached (plugged in, or on a network where the Mac can see it). Xcode keeps reusing a cached signing profile until it expires, so the job deletes this app's cached profiles once they have under 4 days left, which makes each reinstall carry a fresh 7-day one. It builds the latest commit pushed to `origin` from a clean copy (macOS keeps background jobs out of Desktop and Documents, so it never reads your checkout; run `install-agent` again after changing the script or your signing settings), waits while the app is in use unless the copy is about to expire, and sends a notification when the phone needs plugging in or Xcode needs you to sign in again. `scripts/reinstall-iphone.sh status` shows when the installed copy expires; `--now` reinstalls straight away; `uninstall-agent` removes the job.

## How it's built

- `PalmpadiOS/`: the iPhone app (SwiftUI, with UIKit touch handling for the trackpad), its Live Activity, App Intents and widgets (`PalmpadWidgets/`).
- `PalmpadMac/`: the Mac menu bar app (SwiftUI with AppKit), which posts input with `CGEvent`.
- `Packages/PalmpadKit/`: the wire protocol shared by both: messages, framing, TLS setup, pairing, and the scroll engine.
- `Design/`: the script that writes the app icons.

The Xcode project is generated from `project.yml` and isn't checked in.

## Security

Palmpad is remote control of your Mac, so pairing and encryption are not optional. See [SECURITY.md](SECURITY.md) for how it works and how to report a problem.

## Limitations

- Local only: the iPhone must be near the Mac, on the same network or within peer-to-peer Wi-Fi range. There's no remote access over the internet, by design.
- Some gestures use undocumented macOS event fields, with keyboard-shortcut fallbacks when those don't work.
- The iPhone can't join a Wi-Fi network for you without a paid developer account, so the app points you to Settings instead.

## Troubleshooting

- **Scrolling goes the wrong way.** Palmpad's direction settings are on the iPhone (Settings, Scrolling, Vertical and Horizontal): Natural moves the content with your fingers, like the iPhone and a Mac trackpad. Tools that reverse mouse scrolling, such as LinearMouse or Scroll Reverser, also reverse Palmpad's scrolling: to macOS its events look like a mouse's, not the trackpad's. Exclude them in that tool, or turn its reversal off. If it flips only one direction, set that one to Classic in Palmpad to cancel it.
- **Nothing happens when you touch the trackpad.** Palmpad on the Mac needs Accessibility: System Settings, Privacy & Security, Accessibility. Its setup guide walks through it (Settings, General, Setup guide).
- **The iPhone can't find the Mac.** Both need Wi-Fi on. They connect over the same network, or directly when they aren't on one. Check that Palmpad is running in the Mac's menu bar.

## License

MIT. See [LICENSE](LICENSE).
