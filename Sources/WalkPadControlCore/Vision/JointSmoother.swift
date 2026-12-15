import Foundation

/// Per-joint exponential moving average. Resets whenever the hand is lost (or jumps far),
/// so a newly-found hand never inherits stale positions.
public struct JointSmoother: Sendable {
    /// Weight of the newest sample (1 = no smoothing).
    public var alpha: Double
    /// Joints below this confidence are passed through unsmoothed and do not update the filter.
    public var minConfidence: Double
    /// Wrist jump (normalized, isotropic) that is treated as a different hand -> reset.
    public var resetJumpDistance: Double

    private var state: [JointName: JointPoint] = [:]

    public init(alpha: Double = 0.55, minConfidence: Double = 0.5, resetJumpDistance: Double = 0.25) {
        self.alpha = min(max(alpha, 0.01), 1)
        self.minConfidence = minConfidence
        self.resetJumpDistance = resetJumpDistance
    }

    public var isEmpty: Bool { state.isEmpty }

    public mutating func reset() { state.removeAll() }

    /// Smooths `frame`, or resets when `frame` is nil (hand lost).
    public mutating func smooth(_ frame: HandPoseFrame?) -> HandPoseFrame? {
        guard var frame else {
            reset()
            return nil
        }
        if let prev = state[.wrist], let cur = frame.joints[.wrist], cur.confidence >= minConfidence {
            let dx = (cur.x - prev.x) * frame.imageAspect
            let dy = cur.y - prev.y
            if (dx * dx + dy * dy).squareRoot() > resetJumpDistance { reset() }
        }
        var out: [JointName: JointPoint] = [:]
        for (name, point) in frame.joints {
            guard point.confidence >= minConfidence else {
                out[name] = point
                continue
            }
            if let prev = state[name] {
                let s = JointPoint(
                    x: prev.x + alpha * (point.x - prev.x),
                    y: prev.y + alpha * (point.y - prev.y),
                    confidence: point.confidence
                )
                state[name] = s
                out[name] = s
            } else {
                state[name] = point
                out[name] = point
            }
        }
        frame.joints = out
        return frame
    }
}
