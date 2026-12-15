import Foundation

public enum GestureType: String, Codable, CaseIterable, Sendable {
    /// Thumb + pinky extended, index/middle/ring curled ("call me"). Primary dictation trigger.
    case telephone
    /// Thumb extended upward, all four fingers curled. Great for Return / Send.
    case thumbsUp
    /// Thumb extended downward, all four fingers curled. Great for Escape / Cancel.
    case thumbsDown
    /// Index + middle extended, ring/pinky curled, thumb not extended. Great for Cmd+Tab app flip.
    case peace
    /// Index + middle + ring extended, pinky curled, thumb not extended. Opens App Switcher.
    case threeFingers
    /// All five fingers extended.
    case openPalm
    /// All fingers curled.
    case fist
    /// Anything else, or not enough confident joints.
    case none

    public var displayName: String {
        switch self {
        case .telephone: return "Telephone"
        case .thumbsUp: return "Thumbs Up"
        case .thumbsDown: return "Thumbs Down"
        case .peace: return "Peace Sign"
        case .threeFingers: return "Three Fingers"
        case .openPalm: return "Open Palm"
        case .fist: return "Fist"
        case .none: return "None"
        }
    }
}

public enum Finger: String, Codable, CaseIterable, Sendable {
    case thumb, index, middle, ring, pinky
}

public enum FingerState: String, Codable, Sendable {
    case extended, curled, unknown
}

/// Why a classification came out as `.none` (for the debug readout and logging).
public enum ClassificationNote: String, Codable, Sendable {
    case ok
    case noHand
    case lowConfidence
    case handNotRaised
    case noMatchingPose
}

public struct GestureClassification: Equatable, Sendable {
    public var gesture: GestureType
    /// 0...1. Mean confidence of the joints that decided the pose (0 for `.none`).
    public var confidence: Double
    public var fingerStates: [Finger: FingerState]
    /// Wrist->middleMCP distance in isotropic normalized units (0 if unknown).
    public var handScale: Double
    public var note: ClassificationNote

    public init(
        gesture: GestureType,
        confidence: Double,
        fingerStates: [Finger: FingerState] = [:],
        handScale: Double = 0,
        note: ClassificationNote = .ok
    ) {
        self.gesture = gesture
        self.confidence = confidence
        self.fingerStates = fingerStates
        self.handScale = handScale
        self.note = note
    }

    public static let noHand = GestureClassification(gesture: .none, confidence: 0, note: .noHand)

    /// A hand was seen but too few joints were confident (dim light, motion blur, partly out of frame).
    public var isLowConfidence: Bool { note == .lowConfidence }

    public func state(of finger: Finger) -> FingerState { fingerStates[finger] ?? .unknown }
}
