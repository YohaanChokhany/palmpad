import SwiftUI

// MARK: - Gestures guide

/// Every trackpad gesture in one place, with the ones turned off in Settings marked.
struct GestureGuideView: View {
    private var settings = AppSettings.shared

    var body: some View {
        List {
            Section("One finger") {
                row("hand.point.up.left", "Move the pointer", "Slide one finger.")
                row("hand.tap", "Click", "Tap. Tap twice to double-click.")
                row("hand.draw", "Drag", "Touch and hold still until you feel a tick, then move. Lift to drop.",
                    on: settings.doubleTapDrag)
                row("character.cursor.ibeam", "Select by word or line",
                    "Tap, then touch and hold until the tick and move to select word by word. Tap twice first to select line by line.",
                    on: settings.doubleTapDrag)
            }
            Section("Two fingers") {
                row("arrow.up.and.down", "Scroll", "Slide two fingers. Flick to keep it coasting; lift one finger to point while it coasts.")
                row("contextualmenu.and.cursorarrow", "Right-click", "Tap with two fingers.", on: settings.twoFingerRightClick)
                row("plus.magnifyingglass", "Zoom", "Pinch or spread two fingers.", on: settings.pinchZoom)
                row("plus.viewfinder", "Smart zoom", "Double-tap with two fingers in Safari, Preview or Maps.", on: settings.smartZoom)
                row("arrow.left.and.right", "Back and forward", "Swipe two fingers sideways in Safari or Finder.")
            }
            Section("Three and four fingers") {
                row("hand.raised.fingers.spread", "Drag with three fingers", "Move three fingers to drag a window or a selection.",
                    on: settings.threeFingerDrag)
                row("rectangle.3.group", "Mission Control", "Swipe up with four fingers.", on: settings.fourFingerSwipes)
                row("macwindow.on.rectangle", "App windows", "Swipe down with four fingers.", on: settings.fourFingerSwipes)
                row("arrow.left.and.right", "Switch Spaces", "Swipe left or right with four fingers.", on: settings.fourFingerSwipes)
            }
            Section {
                row("keyboard", "Type", "Tap the keyboard button in the top bar. The bar above the keyboard has the Mac keys, like esc, arrows and ⌘.")
                row("command", "Modifier clicks", "Turn on ⌘, ⌥, ⌃ or ⇧ in the key bar, then tap the trackpad to ⌘-click and so on.")
            } header: {
                Text("Keyboard")
            } footer: {
                Text("Pinch zoom uses the Mac's smooth zoom. If an app ignores it, turn off Native Pinch Zoom in the Palmpad menu on your Mac to zoom in ⌘+ and ⌘− steps.")
            }
        }
        .navigationTitle("Gestures")
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, on: Bool = true) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(title).font(.body.weight(.medium))
                    Spacer()
                    if !on { Text("Off").font(.subheadline).foregroundStyle(.secondary) }
                }
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .opacity(on ? 1 : 0.55)
    }
}
