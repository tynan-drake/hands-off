import CoreGraphics
import Foundation

public struct Shortcut: Equatable {
    public var keyCode: CGKeyCode
    public var flags: CGEventFlags
    /// Modifier key codes to press/release around the main key (e.g. [61] for rightopt+space).
    public var modifierKeyCodes: [CGKeyCode]
    /// True for shortcuts made only of modifiers (e.g. "rightopt"); posted as flags-changed events.
    public var isModifierOnly: Bool
    public var source: String

    public init(
        keyCode: CGKeyCode,
        flags: CGEventFlags,
        modifierKeyCodes: [CGKeyCode] = [],
        isModifierOnly: Bool = false,
        source: String = ""
    ) {
        self.keyCode = keyCode
        self.flags = flags
        self.modifierKeyCodes = modifierKeyCodes
        self.isModifierOnly = isModifierOnly
        self.source = source
    }

    public static func == (a: Shortcut, b: Shortcut) -> Bool {
        a.keyCode == b.keyCode && a.flags.rawValue == b.flags.rawValue && a.isModifierOnly == b.isModifierOnly
    }
}

public enum ShortcutParseError: Error, Equatable, LocalizedError {
    case empty
    case unknownToken(String)
    case multipleKeys(String, String)

    public var errorDescription: String? {
        switch self {
        case .empty: return "Shortcut is empty"
        case let .unknownToken(t): return "Unknown key \"\(t)\""
        case let .multipleKeys(a, b): return "Shortcut has two non-modifier keys: \"\(a)\" and \"\(b)\""
        }
    }
}

/// Parses strings like "ctrl+opt+space", "cmd+shift+d", "return", "escape", "tab".
public enum ShortcutParser {
    struct Modifier {
        var flag: CGEventFlags
        var keyCode: CGKeyCode
    }

    static let modifiers: [String: Modifier] = {
        let cmd = Modifier(flag: .maskCommand, keyCode: 55)
        let rcmd = Modifier(flag: CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x00000010), keyCode: 54)
        let shift = Modifier(flag: .maskShift, keyCode: 56)
        let rshift = Modifier(flag: CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x00000004), keyCode: 60)
        let opt = Modifier(flag: .maskAlternate, keyCode: 58)
        let ropt = Modifier(flag: CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x00000040), keyCode: 61)
        let ctrl = Modifier(flag: .maskControl, keyCode: 59)
        let rctrl = Modifier(flag: CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x00002000), keyCode: 62)
        let fn = Modifier(flag: .maskSecondaryFn, keyCode: 63)
        return [
            "cmd": cmd, "command": cmd, "⌘": cmd, "meta": cmd, "super": cmd,
            "rightcmd": rcmd, "rcmd": rcmd,
            "shift": shift, "⇧": shift,
            "rightshift": rshift, "rshift": rshift,
            "opt": opt, "option": opt, "alt": opt, "⌥": opt,
            "rightopt": ropt, "rightoption": ropt,
            "ropt": ropt, "rightalt": ropt,
            "ctrl": ctrl, "control": ctrl, "⌃": ctrl,
            "rightctrl": rctrl, "rctrl": rctrl,
            "fn": fn, "function": fn,
        ]
    }()

    /// US-ANSI virtual key codes (Carbon `kVK_*`).
    public static let keyCodes: [String: CGKeyCode] = {
        var k: [String: CGKeyCode] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
            "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
            "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "equal": 24, "9": 25, "7": 26,
            "-": 27, "minus": 27, "8": 28, "0": 29, "]": 30, "rightbracket": 30, "o": 31, "u": 32,
            "[": 33, "leftbracket": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "quote": 39,
            "k": 40, ";": 41, "semicolon": 41, "\\": 42, "backslash": 42, ",": 43, "comma": 43,
            "/": 44, "slash": 44, "n": 45, "m": 46, ".": 47, "period": 47, "`": 50, "grave": 50,
            "return": 36, "enter": 36, "tab": 48, "space": 49, "spacebar": 49,
            "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
            "forwarddelete": 117, "fwddelete": 117,
            "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
            "left": 123, "right": 124, "down": 125, "up": 126,
            "capslock": 57,
        ]
        let fKeys: [CGKeyCode] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
        for (i, code) in fKeys.enumerated() { k["f\(i + 1)"] = code }
        return k
    }()

    public static func parse(_ string: String) throws -> Shortcut {
        let tokens = string
            .lowercased()
            .split(separator: "+", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { throw ShortcutParseError.empty }

        var flags: CGEventFlags = []
        var key: (name: String, code: CGKeyCode)?
        var modifierKeyCodes: [CGKeyCode] = []
        var lastModifier: Modifier?
        for token in tokens {
            if let mod = modifiers[token] {
                flags.insert(mod.flag)
                if !modifierKeyCodes.contains(mod.keyCode) {
                    modifierKeyCodes.append(mod.keyCode)
                }
                lastModifier = mod
            } else if let code = keyCodes[token] {
                if let existing = key { throw ShortcutParseError.multipleKeys(existing.name, token) }
                key = (token, code)
            } else {
                throw ShortcutParseError.unknownToken(token)
            }
        }
        if let key {
            return Shortcut(
                keyCode: key.code,
                flags: flags,
                modifierKeyCodes: modifierKeyCodes,
                isModifierOnly: false,
                source: string
            )
        }
        // Modifier-only (e.g. push-to-talk on right option).
        return Shortcut(
            keyCode: lastModifier!.keyCode,
            flags: flags,
            modifierKeyCodes: modifierKeyCodes,
            isModifierOnly: true,
            source: string
        )
    }
}
