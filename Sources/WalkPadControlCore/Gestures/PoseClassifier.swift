import Foundation

/// Stage 3. Pure function from a hand frame (+ config) to a gesture. Phase 3 can add a
/// k-NN classifier conforming to the same protocol.
public protocol PoseClassifying {
    func classify(_ frame: HandPoseFrame?, config: AppConfig) -> GestureClassification
}

/// Rule-based classifier using wrist-relative, scale-normalized geometry.
///
/// Everything is computed from vectors relative to the wrist and divided by hand scale, so moving the
/// whole hand (walking bob) or changing distance from the camera does not change the result.
public struct RuleBasedPoseClassifier: PoseClassifying {
    public init() {}

    struct Vec {
        var x: Double
        var y: Double
        static func - (a: Vec, b: Vec) -> Vec { Vec(x: a.x - b.x, y: a.y - b.y) }
        var length: Double { (x * x + y * y).squareRoot() }
        func dot(_ o: Vec) -> Double { x * o.x + y * o.y }
        var normalized: Vec? {
            let l = length
            return l > 1e-9 ? Vec(x: x / l, y: y / l) : nil
        }
    }

    public func classify(_ frame: HandPoseFrame?, config: AppConfig) -> GestureClassification {
        guard let frame else { return .noHand }
        let t = config.classifier
        let minConf = config.minJointConfidence

        // Isotropic point lookup (Vision normalizes x by width and y by height).
        func p(_ j: JointName) -> Vec? {
            guard let jp = frame.confidentJoint(j, minConfidence: minConf) else { return nil }
            return Vec(x: jp.x * frame.imageAspect, y: jp.y)
        }

        guard let wrist = p(.wrist),
              frame.confidentJointCount(minConfidence: minConf) >= t.minConfidentJoints,
              let scale = handScale(wrist: wrist, p: p), scale > 1e-4
        else {
            return GestureClassification(gesture: .none, confidence: 0, note: .lowConfidence)
        }

        var states: [Finger: FingerState] = [:]
        states[.thumb] = thumbState(wrist: wrist, scale: scale, p: p, t: t)
        states[.index] = fingerState(.indexMCP, .indexPIP, .indexTip, wrist: wrist, p: p, t: t)
        states[.middle] = fingerState(.middleMCP, .middlePIP, .middleTip, wrist: wrist, p: p, t: t)
        states[.ring] = fingerState(.ringMCP, .ringPIP, .ringTip, wrist: wrist, p: p, t: t)
        states[.pinky] = fingerState(.pinkyMCP, .pinkyPIP, .pinkyTip, wrist: wrist, p: p, t: t)

        if config.requireRaisedHand, let w = frame.joint(.wrist), w.y < config.raisedHandMinY {
            return GestureClassification(gesture: .none, confidence: 0, fingerStates: states, handScale: scale, note: .handNotRaised)
        }

        let s = { (f: Finger) in states[f] ?? .unknown }
        let gesture: GestureType
        if s(.thumb) == .extended, s(.pinky) == .extended,
           s(.index) == .curled, s(.middle) == .curled, s(.ring) == .curled {
            gesture = .telephone
        } else if s(.thumb) == .extended,
                  [Finger.index, .middle, .ring, .pinky].allSatisfy({ s($0) == .curled }),
                  let tip = p(.thumbTip), let mp = p(.thumbMP) {
            gesture = tip.y > mp.y ? .thumbsUp : .thumbsDown
        } else if s(.index) == .extended, s(.middle) == .extended,
                  s(.ring) == .extended, s(.pinky) == .curled, s(.thumb) != .extended {
            gesture = .threeFingers
        } else if s(.index) == .extended, s(.middle) == .extended,
                  s(.ring) == .curled, s(.pinky) == .curled, s(.thumb) != .extended {
            gesture = .peace
        } else if Finger.allCases.allSatisfy({ s($0) == .extended }) {
            gesture = .openPalm
        } else if [Finger.index, .middle, .ring, .pinky].allSatisfy({ s($0) == .curled }), s(.thumb) != .extended {
            gesture = .fist
        } else {
            gesture = .none
        }

        guard gesture != .none else {
            return GestureClassification(gesture: .none, confidence: 0, fingerStates: states, handScale: scale, note: .noMatchingPose)
        }
        let used: [JointName] = JointName.allCases
        let confs = used.compactMap { frame.confidentJoint($0, minConfidence: minConf)?.confidence }
        let confidence = confs.isEmpty ? 0 : confs.reduce(0, +) / Double(confs.count)
        return GestureClassification(gesture: gesture, confidence: confidence, fingerStates: states, handScale: scale, note: .ok)
    }

    /// wrist -> middleMCP, falling back to the mean wrist -> MCP distance of any confident MCP.
    func handScale(wrist: Vec, p: (JointName) -> Vec?) -> Double? {
        if let m = p(.middleMCP) { return (m - wrist).length }
        let mcps = [JointName.indexMCP, .ringMCP, .pinkyMCP].compactMap(p)
        guard !mcps.isEmpty else { return nil }
        return mcps.map { ($0 - wrist).length }.reduce(0, +) / Double(mcps.count)
    }

    func fingerState(_ mcpJ: JointName, _ pipJ: JointName, _ tipJ: JointName, wrist: Vec, p: (JointName) -> Vec?, t: ClassifierTuning) -> FingerState {
        guard let mcp = p(mcpJ), let pip = p(pipJ), let tip = p(tipJ) else { return .unknown }
        let pipDist = (pip - wrist).length
        guard pipDist > 1e-6 else { return .unknown }
        let ratio = (tip - wrist).length / pipDist
        let straightness: Double
        if let a = (pip - mcp).normalized, let b = (tip - pip).normalized {
            straightness = a.dot(b)
        } else {
            straightness = 0
        }
        if ratio >= t.fingerExtendedRatio, straightness >= t.fingerStraightnessMin { return .extended }
        if ratio <= t.fingerCurledRatio || straightness <= t.fingerCurledStraightnessMax { return .curled }
        return .unknown
    }

    func thumbState(wrist: Vec, scale: Double, p: (JointName) -> Vec?, t: ClassifierTuning) -> FingerState {
        guard let tip = p(.thumbTip), let indexMCP = p(.indexMCP) else { return .unknown }
        let dIndex = (tip - indexMCP).length / scale
        let dPinky = p(.pinkyMCP).map { (tip - $0).length / scale }
        var straightness: Double?
        if let mp = p(.thumbMP), let ip = p(.thumbIP), let a = (ip - mp).normalized, let b = (tip - ip).normalized {
            straightness = a.dot(b)
        }
        let straightEnough = straightness.map { $0 >= t.thumbStraightnessMin } ?? true
        if dIndex >= t.thumbExtendedIndexDistance, (dPinky ?? .infinity) >= t.thumbExtendedPinkyDistance, straightEnough {
            return .extended
        }
        if dIndex < t.thumbCurledIndexDistance || (dPinky.map { $0 < t.thumbCurledPinkyDistance } ?? false) {
            return .curled
        }
        return .unknown
    }
}
