import Foundation

/// Modifier keys held for one key press. An `OptionSet` is Swift's bit-flag type: a set of
/// named flags stored in one integer, so `[.command, .shift]` is a single `UInt8`.
public struct KeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let option = KeyModifiers(rawValue: 1 << 1)
    public static let control = KeyModifiers(rawValue: 1 << 2)
    public static let shift = KeyModifiers(rawValue: 1 << 3)
}

/// Keys that have no character: the phone's Mac key bar sends these.
public enum SpecialKey: String, Codable, CaseIterable, Sendable {
    case escape, tab, returnKey, delete, forwardDelete, space
    case left, right, up, down, home, end, pageUp, pageDown
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12

    /// macOS virtual keycode (`kVK_*` in Carbon's Events.h). These are physical key
    /// positions, the same on every keyboard layout for these keys.
    public var keyCode: UInt16 {
        switch self {
        case .escape: 53
        case .tab: 48
        case .returnKey: 36
        case .delete: 51
        case .forwardDelete: 117
        case .space: 49
        case .left: 123
        case .right: 124
        case .down: 125
        case .up: 126
        case .home: 115
        case .end: 119
        case .pageUp: 116
        case .pageDown: 121
        case .f1: 122
        case .f2: 120
        case .f3: 99
        case .f4: 118
        case .f5: 96
        case .f6: 97
        case .f7: 98
        case .f8: 100
        case .f9: 101
        case .f10: 109
        case .f11: 103
        case .f12: 111
        }
    }
}

public enum KeyInput: Codable, Equatable, Sendable {
    /// A character, e.g. "c" for Command-C. The Mac finds the key for it on its own layout.
    case character(String)
    case special(SpecialKey)
}

/// One key tapped (down then up) with modifiers held: shortcuts and the key bar.
/// (Not named `KeyPress`: SwiftUI has one, and the module name can't disambiguate.)
public struct KeyStroke: Codable, Equatable, Sendable {
    public var input: KeyInput
    public var modifiers: KeyModifiers

    public init(_ input: KeyInput, modifiers: KeyModifiers = []) {
        self.input = input
        self.modifiers = modifiers
    }
}

/// Plain typing: characters as entered on the phone, no modifiers.
public struct TextInput: Codable, Equatable, Sendable {
    public var text: String

    public init(_ text: String) {
        self.text = text
    }
}
