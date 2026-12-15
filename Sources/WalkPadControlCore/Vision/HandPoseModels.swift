import CoreGraphics
import Foundation

/// The 21 hand joints reported by `VNDetectHumanHandPoseRequest`.
public enum JointName: String, Codable, CaseIterable, Sendable, CodingKeyRepresentable {
    case wrist
    case thumbCMC, thumbMP, thumbIP, thumbTip
    case indexMCP, indexPIP, indexDIP, indexTip
    case middleMCP, middlePIP, middleDIP, middleTip
    case ringMCP, ringPIP, ringDIP, ringTip
    case pinkyMCP, pinkyPIP, pinkyDIP, pinkyTip

    /// Bones used to draw the skeleton in the debug window.
    public static let skeleton: [(JointName, JointName)] = [
        (.wrist, .thumbCMC), (.thumbCMC, .thumbMP), (.thumbMP, .thumbIP), (.thumbIP, .thumbTip),
        (.wrist, .indexMCP), (.indexMCP, .indexPIP), (.indexPIP, .indexDIP), (.indexDIP, .indexTip),
        (.wrist, .middleMCP), (.middleMCP, .middlePIP), (.middlePIP, .middleDIP), (.middleDIP, .middleTip),
        (.wrist, .ringMCP), (.ringMCP, .ringPIP), (.ringPIP, .ringDIP), (.ringDIP, .ringTip),
        (.wrist, .pinkyMCP), (.pinkyMCP, .pinkyPIP), (.pinkyPIP, .pinkyDIP), (.pinkyDIP, .pinkyTip),
        (.indexMCP, .middleMCP), (.middleMCP, .ringMCP), (.ringMCP, .pinkyMCP),
    ]
}

/// A joint location in Vision normalized image coordinates (origin bottom-left, 0...1 on both axes).
public struct JointPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var confidence: Double

    public init(x: Double, y: Double, confidence: Double) {
        self.x = x
        self.y = y
        self.confidence = confidence
    }
}

public enum HandChirality: String, Codable, Sendable {
    case left, right, unknown
}

/// A rectangle in normalized image coordinates (origin bottom-left).
public struct NormalizedRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static let full = NormalizedRect(x: 0, y: 0, width: 1, height: 1)

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }

    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    /// Maps a point that is normalized *within this rect* back to full-frame normalized coordinates.
    public func mapToFullFrame(x px: Double, y py: Double) -> (x: Double, y: Double) {
        (x + px * width, y + py * height)
    }
}

/// One detected hand in one camera frame. Pure data, `Codable` so it can be recorded and replayed.
public struct HandPoseFrame: Codable, Equatable, Sendable {
    public var timestamp: TimeInterval
    public var joints: [JointName: JointPoint]
    public var chirality: HandChirality
    /// Region of the full frame the detector ran on (nil = full frame).
    public var cropRect: NormalizedRect?
    /// Image width / height. Used to make geometry isotropic (Vision normalizes x and y independently).
    public var imageAspect: Double

    public init(
        timestamp: TimeInterval,
        joints: [JointName: JointPoint],
        chirality: HandChirality = .unknown,
        cropRect: NormalizedRect? = nil,
        imageAspect: Double = 4.0 / 3.0
    ) {
        self.timestamp = timestamp
        self.joints = joints
        self.chirality = chirality
        self.cropRect = cropRect
        self.imageAspect = imageAspect
    }

    public func joint(_ name: JointName) -> JointPoint? { joints[name] }

    /// Returns the joint only when its confidence meets `minConfidence`.
    public func confidentJoint(_ name: JointName, minConfidence: Double) -> JointPoint? {
        guard let p = joints[name], p.confidence >= minConfidence else { return nil }
        return p
    }

    /// Mean confidence over all 21 joints (missing joints count as 0).
    public var overallConfidence: Double {
        let total = JointName.allCases.reduce(0.0) { $0 + (joints[$1]?.confidence ?? 0) }
        return total / Double(JointName.allCases.count)
    }

    public func confidentJointCount(minConfidence: Double) -> Int {
        joints.values.filter { $0.confidence >= minConfidence }.count
    }

    /// Bounding box of confident joints in normalized coordinates.
    public func boundingBox(minConfidence: Double) -> NormalizedRect? {
        let pts = joints.values.filter { $0.confidence >= minConfidence }
        guard pts.count >= 3,
              let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(),
              let minY = pts.map(\.y).min(), let maxY = pts.map(\.y).max()
        else { return nil }
        return NormalizedRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// Selects one hand when Vision reports several.
public enum HandSelectionMode: String, Codable, Sendable, CaseIterable {
    case nearestCenter
    case left
    case right
}

public enum HandSelector {
    /// Picks the hand to track. `left`/`right` prefer a matching chirality and fall back to nearest-center.
    public static func select(_ hands: [HandPoseFrame], mode: HandSelectionMode) -> HandPoseFrame? {
        guard !hands.isEmpty else { return nil }
        switch mode {
        case .left, .right:
            let wanted: HandChirality = mode == .left ? .left : .right
            let matches = hands.filter { $0.chirality == wanted }
            if !matches.isEmpty { return nearestCenter(matches) }
            return nearestCenter(hands)
        case .nearestCenter:
            return nearestCenter(hands)
        }
    }

    static func nearestCenter(_ hands: [HandPoseFrame]) -> HandPoseFrame? {
        hands.min { distanceToCenter($0) < distanceToCenter($1) }
    }

    static func distanceToCenter(_ hand: HandPoseFrame) -> Double {
        let anchor = hand.joints[.wrist] ?? hand.joints[.middleMCP]
        guard let p = anchor else { return .infinity }
        let dx = (p.x - 0.5) * hand.imageAspect
        let dy = p.y - 0.5
        return (dx * dx + dy * dy).squareRoot()
    }
}
