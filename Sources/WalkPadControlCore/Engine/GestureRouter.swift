import Foundation

/// Stage 5. Maps fired gestures to configured actions (purely data-driven from `config.gestures`)
/// and tracks the logical dictation (listening) state for UI and sound feedback.
public final class GestureRouter {
    public enum Outcome: Equatable {
        /// Dictation started (tap toggled on, or hold-toggle key pressed).
        case started(GestureType)
        /// Dictation stopped.
        case stopped(GestureType)
        /// One-shot key sent (e.g. Return / Send) without toggling dictation state.
        case triggered(GestureType)
        /// Open the Hands Off App Switcher HUD.
        case appSwitcher(GestureType)
        /// No binding for this gesture (detected & logged only).
        case unbound(GestureType)
        case failed(GestureType, KeySendError)

        public var gesture: GestureType {
            switch self {
            case let .started(g), let .stopped(g), let .triggered(g), let .appSwitcher(g), let .unbound(g), let .failed(g, _): return g
            }
        }
    }

    public private(set) var config: AppConfig
    public let sender: CGEventKeySender
    /// Logical on/off state per bound gesture.
    public private(set) var activeGestures: Set<GestureType> = []

    public init(config: AppConfig, sender: CGEventKeySender) {
        self.config = config
        self.sender = sender
    }

    public var isDictating: Bool { !activeGestures.isEmpty }

    public func updateConfig(_ config: AppConfig) {
        // Release keys whose binding changed so nothing stays stuck after a reload.
        if config.gestures != self.config.gestures {
            releaseAll()
        }
        self.config = config
    }

    @discardableResult
    public func handle(fired gesture: GestureType) -> Outcome {
        guard let binding = config.binding(for: gesture) else { return .unbound(gesture) }
        if binding.action.type == .appSwitcher {
            return .appSwitcher(gesture)
        }
        let shortcut: Shortcut
        do {
            shortcut = try ShortcutParser.parse(binding.action.keys)
        } catch {
            return .failed(gesture, .invalidShortcut(error.localizedDescription))
        }
        do {
            switch binding.action.mode {
            case .tap:
                try sender.tap(shortcut)
                return toggle(gesture)
            case .oneShot:
                try sender.tap(shortcut)
                return .triggered(gesture)
            case .holdToggle:
                if sender.isHeld(shortcut) {
                    try sender.release(shortcut)
                    activeGestures.remove(gesture)
                    return .stopped(gesture)
                } else {
                    try sender.press(shortcut)
                    activeGestures.insert(gesture)
                    return .started(gesture)
                }
            }
        } catch let error as KeySendError {
            return .failed(gesture, error)
        } catch {
            return .failed(gesture, .eventCreationFailed)
        }
    }

    private func toggle(_ gesture: GestureType) -> Outcome {
        if activeGestures.contains(gesture) {
            activeGestures.remove(gesture)
            return .stopped(gesture)
        }
        activeGestures.insert(gesture)
        return .started(gesture)
    }

    /// Releases every held key (hold-toggle) and clears hold-toggle listening state.
    /// Tap-mode state is left alone because the target app is still listening; use `resetDictationState`.
    public func releaseAll() {
        let hadHeld = !sender.heldShortcuts.isEmpty
        sender.releaseAllHeldKeys()
        if hadHeld {
            for b in config.gestures where b.action.mode == .holdToggle {
                activeGestures.remove(b.gesture)
            }
        }
    }

    /// Forgets the logical listening state (menu: "Reset Dictation State"). Also releases held keys.
    public func resetDictationState() {
        sender.releaseAllHeldKeys()
        activeGestures.removeAll()
    }
}
