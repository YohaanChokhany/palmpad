import PalmpadKit
import Observation
import SwiftUI
import UIKit

/// Modifiers armed in the Mac key bar. Depending on Settings they stay on until tapped
/// again (default) or apply to one key or click and then clear.
@Observable
final class KeyboardState {
    var armed: KeyModifiers = []

    func toggle(_ modifier: KeyModifiers) {
        if armed.contains(modifier) { armed.remove(modifier) } else { armed.insert(modifier) }
    }

    /// The modifiers for the key or click being sent now. In one-key mode this also clears them.
    func consume() -> KeyModifiers {
        let current = armed
        if AppSettings.shared.modifierMode == .oneKey { armed = [] }
        return current
    }
}

/// Invisible view that receives the iOS keyboard's input.
///
/// `UIKeyInput` is UIKit's minimal text-input protocol: the keyboard calls `insertText`
/// and `deleteBackward`, nothing more. Nothing is stored locally; every keystroke goes
/// straight to the Mac. Autocorrect and smart punctuation are off, because a correction
/// would rewrite text the Mac has already received.
final class KeyCaptureView: UIView, UIKeyInput {
    var onText: (String) -> Void = { _ in }
    var onDelete: () -> Void = {}
    var onDismissed: () -> Void = {}

    override var canBecomeFirstResponder: Bool { true }

    // Always "has text", so the delete key keeps working with nothing typed locally.
    var hasText: Bool { true }
    func insertText(_ text: String) { onText(text) }
    func deleteBackward() { onDelete() }

    // UITextInputTraits: send keystrokes exactly as typed.
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var inlinePredictionType: UITextInlinePredictionType = .no
    var keyboardType: UIKeyboardType = .default

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onDismissed() }
        return resigned
    }
}

/// Bar above the iOS keyboard with the keys an iPhone keyboard lacks: Liquid Glass keys
/// floating over the trackpad, modifiers tinted while they're on.
struct MacKeyBar: View {
    var state: KeyboardState
    var send: (KeyStroke) -> Void
    var dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                // `GlassEffectContainer` renders neighbouring glass shapes together, so they
                // blend where they meet instead of stacking separate blurs. It draws them
                // itself, above anything clipping its children, so it goes inside the scroll
                // view. Don't widen it to the hide button: keys then show through the button
                // and merge into it.
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        key("esc", .escape)
                        key("tab", .tab)
                        modifier("⌘", .command)
                        modifier("⌥", .option)
                        modifier("⌃", .control)
                        modifier("⇧", .shift)
                        key("←", .left)
                        key("↓", .down)
                        key("↑", .up)
                        key("→", .right)
                        key("⌦", .forwardDelete)
                        key("home", .home)
                        key("end", .end)
                        key("pg↑", .pageUp)
                        key("pg↓", .pageDown)
                        ForEach(Array(SpecialKey.functionKeys.enumerated()), id: \.offset) { index, special in
                            key("F\(index + 1)", special)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
            }
            // Clipped at the hide button and faded just before it, so keys never scroll
            // underneath it. A clipped scroll view also keeps touches outside it from
            // reaching the keys.
            .mask {
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 20)
                }
            }
            Button(action: dismiss) {
                Image(systemName: "keyboard.chevron.compact.down")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 44, height: 38)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .padding(.trailing, 10)
            .accessibilityLabel("Hide keyboard")
        }
        .frame(height: 52)
        .animation(.smooth(duration: 0.2), value: state.armed)
    }

    private func key(_ label: String, _ special: SpecialKey) -> some View {
        Button {
            send(KeyStroke(.special(special), modifiers: state.consume()))
        } label: {
            Text(label)
                .font(.system(size: 15, weight: .medium))
                .frame(minWidth: 40, minHeight: 38)
                .padding(.horizontal, 4)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func modifier(_ label: String, _ modifier: KeyModifiers) -> some View {
        let on = state.armed.contains(modifier)
        return Button {
            state.toggle(modifier)
        } label: {
            Text(label)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(on ? .white : .primary)
                .frame(minWidth: 40, minHeight: 38)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(on ? .regular.tint(.accentColor).interactive() : .regular.interactive(), in: .capsule)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension SpecialKey {
    static let functionKeys: [SpecialKey] = [.f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12]
}

/// SwiftUI wrapper: shows or hides the iOS keyboard as `isShown` changes. The Mac key bar
/// is drawn by `TrackpadScreen` just above it.
struct KeyboardCapture: UIViewRepresentable {
    @Binding var isShown: Bool
    var state: KeyboardState
    var send: (Message) -> Void

    func makeUIView(context: Context) -> KeyCaptureView {
        KeyCaptureView()
    }

    func updateUIView(_ view: KeyCaptureView, context: Context) {
        view.onText = { text in
            let modifiers = state.consume()
            if !modifiers.isEmpty, text.count == 1 {
                send(.keyPress(KeyStroke(.character(text), modifiers: modifiers)))
            } else {
                send(.text(TextInput(text)))
            }
        }
        view.onDelete = { send(.keyPress(KeyStroke(.special(.delete), modifiers: state.consume()))) }
        view.onDismissed = { DispatchQueue.main.async { isShown = false } }
        // Changing first responder during a SwiftUI update is not allowed; defer it.
        DispatchQueue.main.async {
            if isShown, !view.isFirstResponder { view.becomeFirstResponder() }
            if !isShown, view.isFirstResponder { _ = view.resignFirstResponder() }
        }
    }
}
