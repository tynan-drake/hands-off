import XCTest
@testable import WalkPadControlCore

final class ClassifierTests: XCTestCase {
    let classifier = RuleBasedPoseClassifier()
    let config = AppConfig.default

    func classify(_ pose: HandFixtures.Pose, _ placement: HandFixtures.Placement = .init(), config: AppConfig? = nil, overrides: [JointName: Double] = [:]) -> GestureClassification {
        classifier.classify(HandFixtures.frame(pose, placement: placement, overrides: overrides), config: config ?? self.config)
    }

    func testTelephone() {
        let c = classify(.telephone)
        XCTAssertEqual(c.gesture, .telephone)
        XCTAssertEqual(c.note, .ok)
        XCTAssertGreaterThan(c.confidence, 0.8)
        XCTAssertEqual(c.state(of: .thumb), .extended)
        XCTAssertEqual(c.state(of: .pinky), .extended)
        XCTAssertEqual(c.state(of: .index), .curled)
        XCTAssertEqual(c.state(of: .middle), .curled)
        XCTAssertEqual(c.state(of: .ring), .curled)
    }

    func testOpenPalm() {
        let c = classify(.openPalm)
        XCTAssertEqual(c.gesture, .openPalm)
        for f in Finger.allCases { XCTAssertEqual(c.state(of: f), .extended, "\(f)") }
    }

    func testFist() {
        let c = classify(.fist)
        XCTAssertEqual(c.gesture, .fist)
        for f in Finger.allCases { XCTAssertEqual(c.state(of: f), .curled, "\(f)") }
    }

    func testPeace() {
        let c = classify(.peace)
        XCTAssertEqual(c.gesture, .peace)
        XCTAssertEqual(c.state(of: .index), .extended)
        XCTAssertEqual(c.state(of: .middle), .extended)
        XCTAssertEqual(c.state(of: .ring), .curled)
        XCTAssertEqual(c.state(of: .pinky), .curled)
    }

    func testNone() {
        XCTAssertEqual(classify(.point).gesture, .none)
        XCTAssertEqual(classify(.relaxed).gesture, .none)
        XCTAssertEqual(classify(.relaxed).note, .noMatchingPose)
        XCTAssertEqual(classifier.classify(nil, config: config), .noHand)
    }

    /// Body bobbing on the walking pad moves the whole hand around the frame; result must not change.
    func testWristPositionInvariance() {
        for x in stride(from: 0.2, through: 0.8, by: 0.15) {
            for y in stride(from: 0.15, through: 0.6, by: 0.15) {
                let p = HandFixtures.Placement(wristX: x, wristY: y, scale: 0.15)
                XCTAssertEqual(classify(.telephone, p).gesture, .telephone, "at \(x),\(y)")
                XCTAssertEqual(classify(.openPalm, p).gesture, .openPalm, "at \(x),\(y)")
                XCTAssertEqual(classify(.fist, p).gesture, .fist, "at \(x),\(y)")
            }
        }
    }

    /// At 1.5 m the hand is tiny in a 640x480 frame; normalization by hand scale keeps results identical.
    func testScaleInvariance() {
        for scale in [0.06, 0.08, 0.12, 0.2, 0.3] {
            let p = HandFixtures.Placement(wristX: 0.55, wristY: 0.4, scale: scale)
            let near = classify(.telephone, HandFixtures.Placement(scale: 0.25))
            let far = classify(.telephone, p)
            XCTAssertEqual(far.gesture, .telephone, "scale \(scale)")
            XCTAssertEqual(far.fingerStates, near.fingerStates, "scale \(scale)")
        }
    }

    func testRotationTolerance() {
        for degrees in [-30.0, -15, 0, 15, 30] {
            let p = HandFixtures.Placement(rotation: degrees * .pi / 180)
            XCTAssertEqual(classify(.telephone, p).gesture, .telephone, "\(degrees)°")
        }
    }

    func testDifferentAspectRatios() {
        for aspect in [4.0 / 3.0, 16.0 / 9.0, 1.0] {
            let p = HandFixtures.Placement(scale: 0.12, imageAspect: aspect)
            XCTAssertEqual(classify(.telephone, p).gesture, .telephone, "aspect \(aspect)")
        }
    }

    func testLowConfidenceJointsAreIgnored() {
        // Index finger joints unreliable -> index state unknown -> cannot claim telephone.
        let c = classify(.telephone, overrides: [.indexPIP: 0.2, .indexTip: 0.1])
        XCTAssertEqual(c.state(of: .index), .unknown)
        XCTAssertEqual(c.gesture, .none)

        // Wrist missing -> everything is relative to the wrist, so low confidence.
        let noWrist = classify(.telephone, overrides: [.wrist: 0.1])
        XCTAssertEqual(noWrist.gesture, .none)
        XCTAssertTrue(noWrist.isLowConfidence)

        // Whole hand dim -> low confidence (drives "Can't see hand").
        let dim = classifier.classify(HandFixtures.frame(.telephone, confidence: 0.3), config: config)
        XCTAssertEqual(dim.gesture, .none)
        XCTAssertTrue(dim.isLowConfidence)
    }

    func testLowConfidenceJointsNotUsedEvenIfWildlyPlaced() {
        var frame = HandFixtures.frame(.fist)
        // A spurious, low-confidence pinky tip far away must not turn the fist into something else.
        frame.joints[.pinkyTip] = JointPoint(x: 0.95, y: 0.95, confidence: 0.1)
        let c = classifier.classify(frame, config: config)
        XCTAssertEqual(c.state(of: .pinky), .unknown)
        XCTAssertNotEqual(c.gesture, .telephone)
        XCTAssertNotEqual(c.gesture, .openPalm)
    }

    func testMinJointConfidenceThresholdIsConfigurable() {
        var strict = config
        strict.minJointConfidence = 0.95
        let c = classifier.classify(HandFixtures.frame(.telephone, confidence: 0.9), config: strict)
        XCTAssertEqual(c.gesture, .none)
        XCTAssertTrue(c.isLowConfidence)
    }

    func testRaisedHandRule() {
        var cfg = config
        cfg.requireRaisedHand = true
        cfg.raisedHandMinY = 0.35

        let low = classify(.telephone, HandFixtures.Placement(wristY: 0.2), config: cfg)
        XCTAssertEqual(low.gesture, .none)
        XCTAssertEqual(low.note, .handNotRaised)
        // Finger readout still available for the debug window.
        XCTAssertEqual(low.state(of: .pinky), .extended)

        let raised = classify(.telephone, HandFixtures.Placement(wristY: 0.5), config: cfg)
        XCTAssertEqual(raised.gesture, .telephone)

        // Disabled -> low hands still classify.
        XCTAssertEqual(classify(.telephone, HandFixtures.Placement(wristY: 0.2)).gesture, .telephone)
    }

    func testRobustToSmallJitter() {
        var rng = SeededRandom(seed: 42)
        var hits = 0
        for i in 0..<200 {
            let f = HandFixtures.frame(.telephone, placement: .init(scale: 0.1), timestamp: Double(i), jitter: 0.02, rng: &rng)
            if classifier.classify(f, config: config).gesture == .telephone { hits += 1 }
        }
        XCTAssertGreaterThan(hits, 190)
    }

    // MARK: Supporting Vision-stage logic

    func testHandSelectorNearestCenterAndChirality() {
        var left = HandFixtures.frame(.fist, placement: .init(wristX: 0.2, wristY: 0.5))
        left.chirality = .left
        var right = HandFixtures.frame(.telephone, placement: .init(wristX: 0.55, wristY: 0.5))
        right.chirality = .right
        XCTAssertEqual(HandSelector.select([left, right], mode: .nearestCenter)?.chirality, .right)
        XCTAssertEqual(HandSelector.select([left, right], mode: .left)?.chirality, .left)
        XCTAssertEqual(HandSelector.select([left], mode: .right)?.chirality, .left, "falls back when no match")
        XCTAssertNil(HandSelector.select([], mode: .nearestCenter))
    }

    func testCropTrackerEnlargesAroundHandAndFallsBack() {
        var tracker = HandCropTracker()
        XCTAssertNil(tracker.nextRegion(), "starts full-frame")
        let hand = HandFixtures.frame(.openPalm, placement: .init(wristX: 0.7, wristY: 0.3, scale: 0.08))
        tracker.update(detected: hand, usedRegion: nil, minConfidence: 0.5)
        let roi = try! XCTUnwrap(tracker.nextRegion())
        let box = hand.boundingBox(minConfidence: 0.5)!
        XCTAssertLessThanOrEqual(roi.minX, box.minX)
        XCTAssertGreaterThanOrEqual(roi.maxX, box.maxX)
        XCTAssertLessThanOrEqual(roi.minY, box.minY)
        XCTAssertGreaterThanOrEqual(roi.maxY, box.maxY)
        XCTAssertGreaterThanOrEqual(roi.height, 0.32 - 1e-9)
        XCTAssertEqual(roi.width * hand.imageAspect, roi.height, accuracy: 1e-9, "square in pixels")
        XCTAssertGreaterThanOrEqual(roi.minX, 0)
        XCTAssertLessThanOrEqual(roi.maxX, 1 + 1e-9)

        // One cropped miss keeps the ROI, the second falls back to full frame.
        tracker.update(detected: nil, usedRegion: roi, minConfidence: 0.5)
        XCTAssertNotNil(tracker.nextRegion())
        tracker.update(detected: nil, usedRegion: roi, minConfidence: 0.5)
        XCTAssertNil(tracker.nextRegion())
    }

    func testCropTrackerPeriodicFullFrame() {
        var tracker = HandCropTracker(periodicFullFrameInterval: 5)
        let hand = HandFixtures.frame(.openPalm)
        tracker.update(detected: hand, usedRegion: nil, minConfidence: 0.5)
        var fullFrames = 0
        for _ in 0..<20 where tracker.nextRegion() == nil { fullFrames += 1 }
        XCTAssertEqual(fullFrames, 4)
    }

    func testJointSmootherResetsOnLoss() {
        var smoother = JointSmoother(alpha: 0.5)
        let a = HandFixtures.frame(.openPalm, placement: .init(wristX: 0.5))
        let b = HandFixtures.frame(.openPalm, placement: .init(wristX: 0.52))
        _ = smoother.smooth(a)
        let s = smoother.smooth(b)!
        XCTAssertEqual(s.joints[.wrist]!.x, 0.51, accuracy: 1e-9)
        XCTAssertNil(smoother.smooth(nil))
        XCTAssertTrue(smoother.isEmpty)
        let fresh = smoother.smooth(b)!
        XCTAssertEqual(fresh.joints[.wrist]!.x, 0.52, accuracy: 1e-9)
    }
}
