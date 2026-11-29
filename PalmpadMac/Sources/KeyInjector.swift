import AppKit
import Carbon.HIToolbox
import CoreGraphics
import PalmpadKit

/// Which physical key types each character on the Mac's current keyboard layout.
///
/// Built by asking the layout what every keycode produces, unshifted and with Shift
/// (`UCKeyTranslate`). Immutable once built, so the server queue can read it while the
/// main thread builds a replacement after a layout switch.
struct KeyMap: Sendable {
    struct Entry: Sendable {
        let keyCode: CGKeyCode
        let shift: Bool
    }

    private let entries: [Character: Entry]

    init(entries: [Character: Entry]) {
        self.entries = entries
    }

    func entry(for character: Character) -> Entry? {
        entries[character]
    }

    /// Text Input Sources APIs must be called on the main thread (macOS asserts this).
    static func current() -> KeyMap {
        dispatchPrecondition(condition: .onQueue(.main))
        var entries: [Character: Entry] = [:]
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return KeyMap(entries: [:])
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        layoutData.withUnsafeBytes { raw in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            // Unshifted first so e.g. "1" maps to the 1 key, not some shifted alternative.
            for shift in [false, true] {
                let modifierState = UInt32(shift ? (shiftKey >> 8) & 0xFF : 0)
                for code in 0..<128 {
                    var deadKeyState: UInt32 = 0
                    var length = 0
                    var chars = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(
                        layout, UInt16(code), UInt16(kUCKeyActionDown), modifierState,
                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                        &deadKeyState, chars.count, &length, &chars
                    )
                    guard status == noErr, length == 1,
                          let scalar = Unicode.Scalar(chars[0]), !CharacterSet.controlCharacters.contains(scalar)
                    else { continue }
                    let character = Character(scalar)
                    if entries[character] == nil {
                        entries[character] = Entry(keyCode: CGKeyCode(code), shift: shift)
                    }
                }
            }
        }
        // Keys whose "character" is a control code, mapped by hand.
        entries["\n"] = Entry(keyCode: CGKeyCode(SpecialKey.returnKey.keyCode), shift: false)
        entries["\r"] = entries["\n"]
        entries["\t"] = Entry(keyCode: CGKeyCode(SpecialKey.tab.keyCode), shift: false)
        return KeyMap(entries: entries)
    }
}

/// Posts keyboard events. Same rules as `InputInjector`: needs Accessibility, server queue only.
final class KeyInjector {
    private let source = CGEventSource(stateID: .hidSystemState)
    var keyMap = KeyMap(entries: [:])

    /// Plain typing. Characters the layout can type go out as real key presses (games,
    /// terminals and remote-desktop apps read keycodes); anything else, such as emoji or
    /// accented letters typed on the phone, goes out as Unicode text.
    func type(_ text: String) {
        for character in text {
            if let entry = keyMap.entry(for: character) {
                tap(keyCode: entry.keyCode, modifiers: entry.shift ? [.shift] : [], unicode: String(character))
            } else {
                typeUnicode(String(character))
            }
        }
    }

    /// One key with modifiers held, the way a real keyboard sends a shortcut: modifier
    /// keys go down first, then the key, then everything comes up in reverse order.
    func press(_ press: KeyStroke) {
        switch press.input {
        case .special(let key):
            tap(keyCode: CGKeyCode(key.keyCode), modifiers: press.modifiers, unicode: nil,
                keyFlags: Self.hardwareFlags(for: key))
        case .character(let string):
            guard let character = string.first else { return }
            // Shortcuts name the unshifted key ("c" for Command-Shift-C), so look up the
            // lowercase form and let the modifiers carry Shift.
            let lookup = Character(String(character).lowercased())
            if let entry = keyMap.entry(for: lookup) ?? keyMap.entry(for: character) {
                var modifiers = press.modifiers
                if entry.shift { modifiers.insert(.shift) }
                tap(keyCode: entry.keyCode, modifiers: modifiers, unicode: nil)
            } else if press.modifiers.isEmpty {
                typeUnicode(string)
            }
            // A modified character the layout can't type has no meaningful shortcut: drop it.
        }
    }

    // MARK: - Event posting

    /// Flags a real keyboard puts on these keys' own events. Arrow keys report "numeric
    /// keypad" and "fn"; navigation and F-keys report "fn". System shortcuts match on them:
    /// "Move right a space" is registered as Control+fn+Right, so a Control+Right without
    /// the fn flag reaches the app as a plain arrow instead of switching Spaces.
    private static func hardwareFlags(for key: SpecialKey) -> CGEventFlags {
        switch key {
        case .left, .right, .up, .down:
            return [.maskNumericPad, .maskSecondaryFn]
        case .home, .end, .pageUp, .pageDown, .forwardDelete,
             .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12:
            return .maskSecondaryFn
        case .escape, .tab, .returnKey, .delete, .space:
            return []
        }
    }

    private func tap(keyCode: CGKeyCode, modifiers: KeyModifiers, unicode: String?, keyFlags: CGEventFlags = []) {
        let held = KeyModifiers.keys.filter { modifiers.contains($0.0) }
        var flags: CGEventFlags = []

        // Real modifier key-downs, not just flags on the key event: Command-Tab and some
        // apps only react to the modifier keys themselves.
        for (_, code, mask) in held {
            flags.insert(mask)
            post(keyCode: code, down: true, flags: flags, unicode: nil)
        }
        post(keyCode: keyCode, down: true, flags: flags.union(keyFlags), unicode: unicode)
        post(keyCode: keyCode, down: false, flags: flags.union(keyFlags), unicode: unicode)
        for (_, code, mask) in held.reversed() {
            flags.remove(mask)
            post(keyCode: code, down: false, flags: flags, unicode: nil)
        }
    }

    private func typeUnicode(_ text: String) {
        // Unicode key events carry at most 20 UTF-16 units each.
        var units = Array(text.utf16)[...]
        while !units.isEmpty {
            let chunk = String(decoding: units.prefix(20), as: UTF16.self)
            units = units.dropFirst(20)
            post(keyCode: 0, down: true, flags: [], unicode: chunk)
            post(keyCode: 0, down: false, flags: [], unicode: chunk)
        }
    }

    private func post(keyCode: CGKeyCode, down: Bool, flags: CGEventFlags, unicode: String?) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { return }
        event.flags = flags
        if let unicode {
            let units = Array(unicode.utf16)
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        }
        event.post(tap: .cghidEventTap)
    }
}

extension KeyModifiers {
    /// Each modifier's own key and event flag, in the order a keyboard presses them.
    static let keys: [(KeyModifiers, CGKeyCode, CGEventFlags)] = [
        (.control, CGKeyCode(kVK_Control), .maskControl),
        (.option, CGKeyCode(kVK_Option), .maskAlternate),
        (.shift, CGKeyCode(kVK_Shift), .maskShift),
        (.command, CGKeyCode(kVK_Command), .maskCommand),
    ]

    /// The flags these modifiers put on an event (clicks and drags as well as keys).
    var eventFlags: CGEventFlags {
        CGEventFlags(Self.keys.filter { contains($0.0) }.map(\.2))
    }
}
