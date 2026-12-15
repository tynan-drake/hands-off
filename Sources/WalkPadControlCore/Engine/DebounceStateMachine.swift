import Foundation

/// Stage 4. Turns a noisy per-frame gesture stream into rare, intentional "fired" events.
///
/// Design rule: false triggers are worse than missed triggers. A gesture fires only when it has been
/// seen for at least `hold` seconds *and* at least `minMatchRatio` of the frames in the trailing
/// hold window match. After firing, a cooldown applies, and the hand must leave the pose
/// (`releaseFramesRequired` consecutive non-matching frames) before anything can fire again.
///
/// Fully deterministic: time only comes from the injected `timestamp` arguments.
public struct DebounceStateMachine: Sendable {
    public struct Settings: Equatable, Sendable {
        /// Hold duration per triggerable gesture (seconds). Gestures not listed never fire.
        public var holdSeconds: [GestureType: TimeInterval]
        public var minMatchRatio: Double
        public var cooldownSeconds: TimeInterval
        public var releaseFramesRequired: Int
        /// Fraction of the hold after which the candidate becomes `.armed` (overlay ring appears).
        public var armDisplayFraction: Double
        /// Consecutive non-matching frames that abort a candidate (swinging hand flashes).
        public var maxConsecutiveMisses: Int
        /// A gap between frames longer than this resets a candidate (frames dropped / hand lost).
        public var maxFrameGap: TimeInterval
        /// Consecutive low-confidence frames before `showLowConfidence` turns on.
        public var lowConfidenceFramesForIndicator: Int

        public init(
            holdSeconds: [GestureType: TimeInterval] = [.telephone: 0.6],
            minMatchRatio: Double = 0.8,
            cooldownSeconds: TimeInterval = 1.5,
            releaseFramesRequired: Int = 3,
            armDisplayFraction: Double = 0.15,
            maxConsecutiveMisses: Int = 3,
            maxFrameGap: TimeInterval = 0.5,
            lowConfidenceFramesForIndicator: Int = 5
        ) {
            self.holdSeconds = holdSeconds
            self.minMatchRatio = minMatchRatio
            self.cooldownSeconds = cooldownSeconds
            self.releaseFramesRequired = releaseFramesRequired
            self.armDisplayFraction = armDisplayFraction
            self.maxConsecutiveMisses = maxConsecutiveMisses
            self.maxFrameGap = maxFrameGap
            self.lowConfidenceFramesForIndicator = lowConfidenceFramesForIndicator
        }

        public init(config: AppConfig) {
            var holds: [GestureType: TimeInterval] = [:]
            for b in config.gestures where b.gesture != .none { holds[b.gesture] = max(b.holdMs, 0) / 1000 }
            self.init(
                holdSeconds: holds,
                minMatchRatio: config.minMatchRatio,
                cooldownSeconds: config.cooldownSeconds,
                releaseFramesRequired: max(config.releaseFramesRequired, 1)
            )
        }
    }

    public enum State: Equatable, Sendable {
        case idle
        case candidate(gesture: GestureType, startedAt: TimeInterval, progress: Double)
        case armed(gesture: GestureType, startedAt: TimeInterval, progress: Double)
        case fired(gesture: GestureType, firedAt: TimeInterval)
        case cooldown(gesture: GestureType, until: TimeInterval, released: Bool)

        public var name: String {
            switch self {
            case .idle: return "idle"
            case .candidate: return "candidate"
            case .armed: return "armed"
            case .fired: return "fired"
            case .cooldown: return "cooldown"
            }
        }

        public var progress: Double {
            switch self {
            case let .candidate(_, _, p), let .armed(_, _, p): return p
            case .fired: return 1
            default: return 0
            }
        }

        public var gesture: GestureType? {
            switch self {
            case .idle: return nil
            case let .candidate(g, _, _), let .armed(g, _, _), let .fired(g, _), let .cooldown(g, _, _): return g
            }
        }
    }

    public struct Output: Equatable, Sendable {
        public var state: State
        /// Non-nil exactly once per fire.
        public var fired: GestureType?
        /// Match ratio over the trailing hold window (0 when not tracking a candidate).
        public var matchRatio: Double
        /// True when the hand has been seen at low confidence for several frames ("Can't see hand").
        public var showLowConfidence: Bool
    }

    public var settings: Settings
    public private(set) var state: State = .idle

    private struct Sample { var t: TimeInterval; var match: Bool }
    private var samples: [Sample] = []
    private var consecutiveMisses = 0
    private var releaseCount = 0
    private var lastTimestamp: TimeInterval?
    private var lowConfidenceStreak = 0

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    public init(config: AppConfig) {
        self.init(settings: Settings(config: config))
    }

    public mutating func reset() {
        state = .idle
        samples.removeAll()
        consecutiveMisses = 0
        releaseCount = 0
        lastTimestamp = nil
        lowConfidenceStreak = 0
    }

    /// Feeds one classified frame.
    @discardableResult
    public mutating func process(gesture: GestureType, timestamp t: TimeInterval, isLowConfidence: Bool = false) -> Output {
        lowConfidenceStreak = isLowConfidence ? lowConfidenceStreak + 1 : 0
        let showLow = lowConfidenceStreak >= settings.lowConfidenceFramesForIndicator

        let gap = lastTimestamp.map { t - $0 } ?? 0
        lastTimestamp = t

        var fired: GestureType?
        var ratio = 0.0

        switch state {
        case .idle:
            startCandidateIfTriggerable(gesture, at: t)
            if case .candidate = state { ratio = 1 }

        case let .candidate(target, start, _), let .armed(target, start, _):
            if gap > settings.maxFrameGap {
                abortCandidate()
                startCandidateIfTriggerable(gesture, at: t)
                break
            }
            let match = gesture == target
            samples.append(Sample(t: t, match: match))
            consecutiveMisses = match ? 0 : consecutiveMisses + 1
            if consecutiveMisses >= settings.maxConsecutiveMisses {
                abortCandidate()
                startCandidateIfTriggerable(gesture, at: t)
                break
            }
            let hold = settings.holdSeconds[target] ?? .infinity
            let elapsed = t - start
            // Trailing window of `hold` seconds.
            let windowStart = t - hold - 1e-9
            samples.removeAll { $0.t < windowStart }
            let matches = samples.filter(\.match).count
            ratio = samples.isEmpty ? 0 : Double(matches) / Double(samples.count)
            let progress = hold > 0 ? min(elapsed / hold, 1) : 1

            if elapsed + 1e-9 >= hold, ratio + 1e-9 >= settings.minMatchRatio, match {
                fired = target
                state = .fired(gesture: target, firedAt: t)
            } else if progress >= settings.armDisplayFraction {
                state = .armed(gesture: target, startedAt: start, progress: progress)
            } else {
                state = .candidate(gesture: target, startedAt: start, progress: progress)
            }

        case let .fired(g, firedAt):
            // `.fired` is reported for exactly one frame; this frame starts the cooldown.
            enterCooldown(g, firedAt: firedAt)
            fallthrough

        case .cooldown:
            guard case let .cooldown(g, until, released) = state else { break }
            releaseCount = gesture == g ? 0 : releaseCount + 1
            let nowReleased = released || releaseCount >= settings.releaseFramesRequired
            if t + 1e-9 >= until, nowReleased {
                state = .idle
                samples.removeAll()
                consecutiveMisses = 0
                // A *different* gesture may start immediately; the fired one needed release anyway.
                startCandidateIfTriggerable(gesture, at: t)
            } else {
                state = .cooldown(gesture: g, until: until, released: nowReleased)
            }
        }

        // When firing, `.fired` is visible for this output only; the next frame moves to cooldown.
        return Output(state: state, fired: fired, matchRatio: ratio, showLowConfidence: showLow)
    }

    private mutating func startCandidateIfTriggerable(_ gesture: GestureType, at t: TimeInterval) {
        guard gesture != .none, settings.holdSeconds[gesture] != nil else {
            state = .idle
            return
        }
        samples = [Sample(t: t, match: true)]
        consecutiveMisses = 0
        state = .candidate(gesture: gesture, startedAt: t, progress: 0)
    }

    private mutating func abortCandidate() {
        state = .idle
        samples.removeAll()
        consecutiveMisses = 0
    }

    private mutating func enterCooldown(_ g: GestureType, firedAt: TimeInterval) {
        samples.removeAll()
        consecutiveMisses = 0
        releaseCount = 0
        state = .cooldown(gesture: g, until: firedAt + settings.cooldownSeconds, released: false)
    }
}
