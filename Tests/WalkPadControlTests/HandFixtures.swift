import Foundation
@testable import WalkPadControlCore

/// Builds synthetic, anatomically plausible hands for tests and fixture generation.
///
/// Hands are built in an isotropic "hand space" (wrist at origin, fingers pointing +y, palm length
/// wrist->middleMCP = 1), then scaled, rotated and translated into Vision normalized image coordinates.
enum HandFixtures {
    struct Pose {
        var thumb: FingerState
        var index: FingerState
        var middle: FingerState
        var ring: FingerState
        var pinky: FingerState

        static let telephone = Pose(thumb: .extended, index: .curled, middle: .curled, ring: .curled, pinky: .extended)
        static let openPalm = Pose(thumb: .extended, index: .extended, middle: .extended, ring: .extended, pinky: .extended)
        static let fist = Pose(thumb: .curled, index: .curled, middle: .curled, ring: .curled, pinky: .curled)
        /// Pointing: index extended only.
        static let point = Pose(thumb: .curled, index: .extended, middle: .curled, ring: .curled, pinky: .curled)
        /// Peace sign.
        static let peace = Pose(thumb: .curled, index: .extended, middle: .extended, ring: .curled, pinky: .curled)
        /// Relaxed, half-bent hand as when swinging arms while walking.
        static let relaxed = Pose(thumb: .unknown, index: .unknown, middle: .unknown, ring: .unknown, pinky: .unknown)
    }

    struct Placement {
        /// Wrist position in normalized image coordinates.
        var wristX: Double = 0.5
        var wristY: Double = 0.45
        /// Palm length as a fraction of frame height (≈0.18 at arm's length, ≈0.08 at 1.5 m).
        var scale: Double = 0.18
        /// Rotation in radians (0 = fingers up).
        var rotation: Double = 0
        var imageAspect: Double = 4.0 / 3.0
    }

    typealias P = (Double, Double)

    static let mcp: [Finger: P] = [
        .index: (0.25, 0.95), .middle: (0.05, 1.0), .ring: (-0.15, 0.95), .pinky: (-0.33, 0.85),
    ]

    /// Hand-space joints for a pose.
    static func handSpace(_ pose: Pose) -> [JointName: P] {
        var j: [JointName: P] = [.wrist: (0, 0)]
        // Thumb
        j[.thumbCMC] = (0.25, 0.25)
        switch pose.thumb {
        case .extended:
            j[.thumbMP] = (0.45, 0.35); j[.thumbIP] = (0.65, 0.5); j[.thumbTip] = (0.85, 0.62)
        case .curled:
            j[.thumbMP] = (0.35, 0.35); j[.thumbIP] = (0.3, 0.55); j[.thumbTip] = (0.1, 0.6)
        case .unknown:
            // Loosely held next to the index finger.
            j[.thumbMP] = (0.4, 0.4); j[.thumbIP] = (0.5, 0.6); j[.thumbTip] = (0.55, 0.78)
        }
        func finger(_ f: Finger, _ state: FingerState, _ names: (JointName, JointName, JointName, JointName)) {
            let (mx, my) = mcp[f]!
            j[names.0] = (mx, my)
            let splay = mx * 0.15
            switch state {
            case .extended:
                j[names.1] = (mx + splay * 0.45, my + 0.45)
                j[names.2] = (mx + splay * 0.75, my + 0.75)
                j[names.3] = (mx + splay * 1.0, my + 1.0)
            case .curled:
                j[names.1] = (mx, my + 0.3)
                j[names.2] = (mx, my + 0.1)
                j[names.3] = (mx, my - 0.1)
            case .unknown:
                // Half bent: tip roughly level with PIP, finger bent ~90°.
                j[names.1] = (mx, my + 0.35)
                j[names.2] = (mx - 0.12, my + 0.45)
                j[names.3] = (mx - 0.25, my + 0.45)
            }
        }
        finger(.index, pose.index, (.indexMCP, .indexPIP, .indexDIP, .indexTip))
        finger(.middle, pose.middle, (.middleMCP, .middlePIP, .middleDIP, .middleTip))
        finger(.ring, pose.ring, (.ringMCP, .ringPIP, .ringDIP, .ringTip))
        finger(.pinky, pose.pinky, (.pinkyMCP, .pinkyPIP, .pinkyDIP, .pinkyTip))
        return j
    }

    static func frame(
        _ pose: Pose,
        placement: Placement = Placement(),
        timestamp: TimeInterval = 0,
        confidence: Double = 0.9,
        overrides: [JointName: Double] = [:],
        jitter: Double = 0,
        rng: inout SeededRandom
    ) -> HandPoseFrame {
        let c = cos(placement.rotation), s = sin(placement.rotation)
        var joints: [JointName: JointPoint] = [:]
        for (name, (hx, hy)) in handSpace(pose) {
            let rx = hx * c - hy * s
            let ry = hx * s + hy * c
            var jx = rx * placement.scale
            var jy = ry * placement.scale
            if jitter > 0 {
                jx += rng.gaussian() * jitter * placement.scale
                jy += rng.gaussian() * jitter * placement.scale
            }
            // Isotropic -> Vision normalized: x is divided by aspect.
            let x = placement.wristX + jx / placement.imageAspect
            let y = placement.wristY + jy
            joints[name] = JointPoint(x: x, y: y, confidence: overrides[name] ?? confidence)
        }
        return HandPoseFrame(timestamp: timestamp, joints: joints, chirality: .right, imageAspect: placement.imageAspect)
    }

    static func frame(_ pose: Pose, placement: Placement = Placement(), timestamp: TimeInterval = 0, confidence: Double = 0.9, overrides: [JointName: Double] = [:]) -> HandPoseFrame {
        var rng = SeededRandom(seed: 1)
        return frame(pose, placement: placement, timestamp: timestamp, confidence: confidence, overrides: overrides, jitter: 0, rng: &rng)
    }
}

/// Deterministic RNG (SplitMix64) so fixtures and noisy tests are reproducible.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }

    mutating func gaussian() -> Double {
        let u1 = max(uniform(), 1e-12), u2 = uniform()
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}
