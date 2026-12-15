import Foundation

public enum ActionType: String, Codable, Sendable {
    /// Send a keyboard shortcut via CGEvent.
    case shortcut
    /// Open the Hands Off numbered App Switcher HUD (pick app with 1-5 fingers).
    case appSwitcher
}

public enum ShortcutMode: String, Codable, Sendable {
    /// Key down + key up (FluidVoice toggle mode). Each fire toggles the logical listening state.
    case tap
    /// First fire = key down (held), second fire = key up. For push-to-talk shortcuts.
    case holdToggle = "hold-toggle"
    /// Key down + key up without toggling dictation state (e.g. Return / Send).
    case oneShot = "one-shot"
}

public struct ActionConfig: Codable, Equatable, Sendable {
    public var type: ActionType
    public var keys: String
    public var mode: ShortcutMode
    /// If true and dictation is currently active, stop dictation first, wait briefly for
    /// transcription paste, then send this action's keys (e.g. Thumbs Up -> stop FluidVoice + Return).
    public var finishDictationFirst: Bool
    /// Delay (ms) between stopping dictation and sending this action's keys.
    public var finishDictationDelayMs: Double

    public init(
        type: ActionType = .shortcut,
        keys: String,
        mode: ShortcutMode = .tap,
        finishDictationFirst: Bool = false,
        finishDictationDelayMs: Double = 450
    ) {
        self.type = type
        self.keys = keys
        self.mode = mode
        self.finishDictationFirst = finishDictationFirst
        self.finishDictationDelayMs = finishDictationDelayMs
    }

    enum CodingKeys: String, CodingKey { case type, keys, mode, finishDictationFirst, finishDictationDelayMs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decodeIfPresent(ActionType.self, forKey: .type) ?? .shortcut
        keys = try c.decodeIfPresent(String.self, forKey: .keys) ?? ""
        mode = try c.decodeIfPresent(ShortcutMode.self, forKey: .mode) ?? .tap
        finishDictationFirst = try c.decodeIfPresent(Bool.self, forKey: .finishDictationFirst) ?? false
        finishDictationDelayMs = try c.decodeIfPresent(Double.self, forKey: .finishDictationDelayMs) ?? 450
    }
}

public struct GestureBinding: Codable, Equatable, Sendable {
    public var gesture: GestureType
    public var holdMs: Double
    public var action: ActionConfig

    public init(gesture: GestureType, holdMs: Double = AppConfig.defaultHoldMs, action: ActionConfig) {
        self.gesture = gesture
        self.holdMs = holdMs
        self.action = action
    }

    enum CodingKeys: String, CodingKey { case gesture, holdMs, action }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gesture = try c.decode(GestureType.self, forKey: .gesture)
        holdMs = try c.decodeIfPresent(Double.self, forKey: .holdMs) ?? AppConfig.defaultHoldMs
        action = try c.decode(ActionConfig.self, forKey: .action)
    }
}

/// Geometry thresholds for `RuleBasedPoseClassifier`. All distances are relative to hand scale
/// (wrist -> middle MCP), so they are independent of distance from the camera.
public struct ClassifierTuning: Codable, Equatable, Sendable {
    /// Finger extended if |tip-wrist| / |pip-wrist| >= this.
    public var fingerExtendedRatio: Double = 1.15
    /// Finger curled if |tip-wrist| / |pip-wrist| <= this.
    public var fingerCurledRatio: Double = 1.05
    /// Minimum cosine between MCP->PIP and PIP->TIP for an extended finger.
    public var fingerStraightnessMin: Double = 0.6
    /// Cosine at or below which the finger counts as sharply bent (curled).
    public var fingerCurledStraightnessMax: Double = 0.0
    /// Thumb extended if |thumbTip-indexMCP| / scale >= this ...
    public var thumbExtendedIndexDistance: Double = 0.6
    /// ... and |thumbTip-pinkyMCP| / scale >= this.
    public var thumbExtendedPinkyDistance: Double = 0.9
    /// Thumb curled if |thumbTip-indexMCP| / scale < this, or |thumbTip-pinkyMCP| / scale < thumbCurledPinkyDistance.
    public var thumbCurledIndexDistance: Double = 0.5
    public var thumbCurledPinkyDistance: Double = 0.75
    /// Minimum cosine between thumbMP->IP and IP->TIP for an extended thumb.
    public var thumbStraightnessMin: Double = 0.3
    /// Below this many confident joints (of 21) the frame is treated as low confidence.
    public var minConfidentJoints: Int = 14

    public init() {}

    public init(from decoder: Decoder) throws {
        let d = ClassifierTuning()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fingerExtendedRatio = try c.decodeIfPresent(Double.self, forKey: .fingerExtendedRatio) ?? d.fingerExtendedRatio
        fingerCurledRatio = try c.decodeIfPresent(Double.self, forKey: .fingerCurledRatio) ?? d.fingerCurledRatio
        fingerStraightnessMin = try c.decodeIfPresent(Double.self, forKey: .fingerStraightnessMin) ?? d.fingerStraightnessMin
        fingerCurledStraightnessMax = try c.decodeIfPresent(Double.self, forKey: .fingerCurledStraightnessMax) ?? d.fingerCurledStraightnessMax
        thumbExtendedIndexDistance = try c.decodeIfPresent(Double.self, forKey: .thumbExtendedIndexDistance) ?? d.thumbExtendedIndexDistance
        thumbExtendedPinkyDistance = try c.decodeIfPresent(Double.self, forKey: .thumbExtendedPinkyDistance) ?? d.thumbExtendedPinkyDistance
        thumbCurledIndexDistance = try c.decodeIfPresent(Double.self, forKey: .thumbCurledIndexDistance) ?? d.thumbCurledIndexDistance
        thumbCurledPinkyDistance = try c.decodeIfPresent(Double.self, forKey: .thumbCurledPinkyDistance) ?? d.thumbCurledPinkyDistance
        thumbStraightnessMin = try c.decodeIfPresent(Double.self, forKey: .thumbStraightnessMin) ?? d.thumbStraightnessMin
        minConfidentJoints = try c.decodeIfPresent(Int.self, forKey: .minConfidentJoints) ?? d.minConfidentJoints
    }
}

/// Top-level config stored at ~/Library/Application Support/WalkPadControl/config.json.
/// Every key except `gestures` is optional on decode, so the minimal JSON from the spec loads cleanly.
public struct AppConfig: Codable, Equatable, Sendable {
    public static let defaultHoldMs: Double = 600

    public var gestures: [GestureBinding]
    public var cooldownMs: Double = 1500
    public var minMatchRatio: Double = 0.8
    public var minJointConfidence: Double = 0.5
    public var smoothingAlpha: Double = 0.55
    public var enableHandCrop: Bool = true
    public var requireRaisedHand: Bool = false
    /// Vision normalized Y (0 = bottom, 1 = top) the wrist must be above when `requireRaisedHand`.
    public var raisedHandMinY: Double = 0.35
    public var handSelection: HandSelectionMode = .nearestCenter
    /// AVCaptureDevice.uniqueID, or nil for the default built-in camera.
    public var cameraDeviceId: String? = nil
    public var targetFps: Double = 15
    /// Drop to `idleFps` when no hand is seen for `idleAfterSeconds` to save battery.
    public var adaptiveFps: Bool = true
    public var idleFps: Double = 4
    public var idleAfterSeconds: Double = 3.0
    /// Global keyboard shortcut to pause/resume Hands Off (camera off/on).
    public var pauseShortcut: String? = "ctrl+opt+cmd+p"
    public var soundEnabled: Bool = true
    public var startSound: String = "Tink"
    public var stopSound: String = "Pop"
    public var showLowConfidenceOverlay: Bool = true
    /// Consecutive non-matching frames required after a fire before the same gesture can re-arm.
    public var releaseFramesRequired: Int = 3
    public var classifier: ClassifierTuning = ClassifierTuning()

    public init(gestures: [GestureBinding] = AppConfig.defaultGestures) {
        self.gestures = gestures
    }

    public static let defaultGestures: [GestureBinding] = [
        GestureBinding(
            gesture: .telephone,
            holdMs: defaultHoldMs,
            action: ActionConfig(type: .shortcut, keys: "ctrl+opt+space", mode: .tap)
        ),
    ]

    public static let `default` = AppConfig()

    public func binding(for gesture: GestureType) -> GestureBinding? {
        gestures.first { $0.gesture == gesture }
    }

    public var cooldownSeconds: TimeInterval { cooldownMs / 1000 }

    enum CodingKeys: String, CodingKey {
        case gestures, cooldownMs, minMatchRatio, minJointConfidence, smoothingAlpha, enableHandCrop
        case requireRaisedHand, raisedHandMinY, handSelection, cameraDeviceId, targetFps
        case adaptiveFps, idleFps, idleAfterSeconds, pauseShortcut
        case soundEnabled, startSound, stopSound, showLowConfidenceOverlay, releaseFramesRequired, classifier
    }

    public init(from decoder: Decoder) throws {
        let d = AppConfig()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gestures = try c.decodeIfPresent([GestureBinding].self, forKey: .gestures) ?? d.gestures
        cooldownMs = try c.decodeIfPresent(Double.self, forKey: .cooldownMs) ?? d.cooldownMs
        minMatchRatio = try c.decodeIfPresent(Double.self, forKey: .minMatchRatio) ?? d.minMatchRatio
        minJointConfidence = try c.decodeIfPresent(Double.self, forKey: .minJointConfidence) ?? d.minJointConfidence
        smoothingAlpha = try c.decodeIfPresent(Double.self, forKey: .smoothingAlpha) ?? d.smoothingAlpha
        enableHandCrop = try c.decodeIfPresent(Bool.self, forKey: .enableHandCrop) ?? d.enableHandCrop
        requireRaisedHand = try c.decodeIfPresent(Bool.self, forKey: .requireRaisedHand) ?? d.requireRaisedHand
        raisedHandMinY = try c.decodeIfPresent(Double.self, forKey: .raisedHandMinY) ?? d.raisedHandMinY
        handSelection = try c.decodeIfPresent(HandSelectionMode.self, forKey: .handSelection) ?? d.handSelection
        cameraDeviceId = try c.decodeIfPresent(String.self, forKey: .cameraDeviceId)
        targetFps = try c.decodeIfPresent(Double.self, forKey: .targetFps) ?? d.targetFps
        adaptiveFps = try c.decodeIfPresent(Bool.self, forKey: .adaptiveFps) ?? d.adaptiveFps
        idleFps = try c.decodeIfPresent(Double.self, forKey: .idleFps) ?? d.idleFps
        idleAfterSeconds = try c.decodeIfPresent(Double.self, forKey: .idleAfterSeconds) ?? d.idleAfterSeconds
        pauseShortcut = try c.decodeIfPresent(String.self, forKey: .pauseShortcut) ?? d.pauseShortcut
        soundEnabled = try c.decodeIfPresent(Bool.self, forKey: .soundEnabled) ?? d.soundEnabled
        startSound = try c.decodeIfPresent(String.self, forKey: .startSound) ?? d.startSound
        stopSound = try c.decodeIfPresent(String.self, forKey: .stopSound) ?? d.stopSound
        showLowConfidenceOverlay = try c.decodeIfPresent(Bool.self, forKey: .showLowConfidenceOverlay) ?? d.showLowConfidenceOverlay
        releaseFramesRequired = try c.decodeIfPresent(Int.self, forKey: .releaseFramesRequired) ?? d.releaseFramesRequired
        classifier = try c.decodeIfPresent(ClassifierTuning.self, forKey: .classifier) ?? d.classifier
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(gestures, forKey: .gestures)
        try c.encode(cooldownMs, forKey: .cooldownMs)
        try c.encode(minMatchRatio, forKey: .minMatchRatio)
        try c.encode(minJointConfidence, forKey: .minJointConfidence)
        try c.encode(smoothingAlpha, forKey: .smoothingAlpha)
        try c.encode(enableHandCrop, forKey: .enableHandCrop)
        try c.encode(requireRaisedHand, forKey: .requireRaisedHand)
        try c.encode(raisedHandMinY, forKey: .raisedHandMinY)
        try c.encode(handSelection, forKey: .handSelection)
        // Always write the key (as null) so users can see it is configurable.
        if let cameraDeviceId { try c.encode(cameraDeviceId, forKey: .cameraDeviceId) } else { try c.encodeNil(forKey: .cameraDeviceId) }
        try c.encode(targetFps, forKey: .targetFps)
        try c.encode(adaptiveFps, forKey: .adaptiveFps)
        try c.encode(idleFps, forKey: .idleFps)
        try c.encode(idleAfterSeconds, forKey: .idleAfterSeconds)
        try c.encodeIfPresent(pauseShortcut, forKey: .pauseShortcut)
        try c.encode(soundEnabled, forKey: .soundEnabled)
        try c.encode(startSound, forKey: .startSound)
        try c.encode(stopSound, forKey: .stopSound)
        try c.encode(showLowConfidenceOverlay, forKey: .showLowConfidenceOverlay)
        try c.encode(releaseFramesRequired, forKey: .releaseFramesRequired)
        try c.encode(classifier, forKey: .classifier)
    }
}
