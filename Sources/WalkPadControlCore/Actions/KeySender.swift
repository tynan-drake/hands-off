import ApplicationServices
import CoreGraphics
import Foundation

/// Low-level key event sink. The real implementation posts CGEvents; tests use a mock.
public protocol KeyEventPosting: AnyObject {
    /// Whether the process may post synthetic events (Accessibility permission).
    var isTrusted: Bool { get }
    func postKey(keyCode: CGKeyCode, flags: CGEventFlags, keyDown: Bool, isModifierKey: Bool) throws
}

public enum KeySendError: Error, Equatable, LocalizedError {
    case accessibilityNotTrusted
    case eventCreationFailed
    case invalidShortcut(String)

    public var errorDescription: String? {
        switch self {
        case .accessibilityNotTrusted:
            return "Accessibility permission is missing, so Hands Off cannot send keyboard shortcuts."
        case .eventCreationFailed:
            return "Could not create keyboard event."
        case let .invalidShortcut(msg):
            return "Invalid shortcut: \(msg)"
        }
    }
}

/// Posts real keyboard events through the HID event tap.
public final class SystemKeyEventPoster: KeyEventPosting {
    private let source = CGEventSource(stateID: .hidSystemState)

    public init() {}

    public var isTrusted: Bool { AXIsProcessTrusted() }

    public func postKey(keyCode: CGKeyCode, flags: CGEventFlags, keyDown: Bool, isModifierKey: Bool) throws {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: keyDown) else {
            throw KeySendError.eventCreationFailed
        }
        if isModifierKey {
            event.type = .flagsChanged
            event.flags = keyDown ? flags : []
        } else {
            event.flags = flags
        }
        event.post(tap: .cghidEventTap)
    }
}

/// High-level shortcut sender supporting `tap` and `hold-toggle`, tracking held keys so they can
/// always be released on pause / quit (never leaves a key stuck down).
public final class CGEventKeySender {
    public let poster: KeyEventPosting
    /// Delay between key-down and key-up for taps.
    public var tapDelay: TimeInterval

    /// Shortcuts currently held down by hold-toggle mode, keyed by their source string.
    public private(set) var heldShortcuts: [String: Shortcut] = [:]

    public init(poster: KeyEventPosting = SystemKeyEventPoster(), tapDelay: TimeInterval = 0.015) {
        self.poster = poster
        self.tapDelay = tapDelay
    }

    public var isTrusted: Bool { poster.isTrusted }

    public func tap(_ shortcut: Shortcut) throws {
        guard poster.isTrusted else { throw KeySendError.accessibilityNotTrusted }
        if !shortcut.isModifierOnly && !shortcut.modifierKeyCodes.isEmpty {
            for modCode in shortcut.modifierKeyCodes {
                try poster.postKey(keyCode: modCode, flags: shortcut.flags, keyDown: true, isModifierKey: true)
            }
            if tapDelay > 0 { Thread.sleep(forTimeInterval: tapDelay) }
        }
        try poster.postKey(keyCode: shortcut.keyCode, flags: shortcut.flags, keyDown: true, isModifierKey: shortcut.isModifierOnly)
        if tapDelay > 0 { Thread.sleep(forTimeInterval: tapDelay) }
        try poster.postKey(keyCode: shortcut.keyCode, flags: shortcut.flags, keyDown: false, isModifierKey: shortcut.isModifierOnly)
        if !shortcut.isModifierOnly && !shortcut.modifierKeyCodes.isEmpty {
            if tapDelay > 0 { Thread.sleep(forTimeInterval: tapDelay) }
            for modCode in shortcut.modifierKeyCodes.reversed() {
                try poster.postKey(keyCode: modCode, flags: [], keyDown: false, isModifierKey: true)
            }
        }
    }

    public func isHeld(_ shortcut: Shortcut) -> Bool { heldShortcuts[key(shortcut)] != nil }

    public func press(_ shortcut: Shortcut) throws {
        guard poster.isTrusted else { throw KeySendError.accessibilityNotTrusted }
        guard !isHeld(shortcut) else { return }
        try poster.postKey(keyCode: shortcut.keyCode, flags: shortcut.flags, keyDown: true, isModifierKey: shortcut.isModifierOnly)
        heldShortcuts[key(shortcut)] = shortcut
    }

    public func release(_ shortcut: Shortcut) throws {
        guard isHeld(shortcut) else { return }
        heldShortcuts[key(shortcut)] = nil
        // Release even if trust was revoked meanwhile; posting simply fails silently in that case.
        try poster.postKey(keyCode: shortcut.keyCode, flags: shortcut.flags, keyDown: false, isModifierKey: shortcut.isModifierOnly)
    }

    /// Sends key-up for everything still held. Call on pause and app termination.
    public func releaseAllHeldKeys() {
        let held = heldShortcuts.values
        heldShortcuts.removeAll()
        for s in held {
            try? poster.postKey(keyCode: s.keyCode, flags: s.flags, keyDown: false, isModifierKey: s.isModifierOnly)
        }
    }

    private func key(_ s: Shortcut) -> String { "\(s.keyCode)|\(s.flags.rawValue)|\(s.isModifierOnly)" }
}
