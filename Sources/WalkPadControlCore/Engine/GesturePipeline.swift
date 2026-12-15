import CoreVideo
import Foundation

/// Everything one frame produced, for the action router, overlay and debug window.
public struct PipelineResult: Sendable {
    public var timestamp: TimeInterval
    /// All hands Vision reported (full-frame coordinates).
    public var allHands: [HandPoseFrame]
    /// The selected + smoothed hand.
    public var hand: HandPoseFrame?
    /// Region detection ran on this frame (nil = full frame).
    public var detectionRegion: NormalizedRect?
    /// Region that will be used next frame.
    public var nextRegion: NormalizedRect?
    public var classification: GestureClassification
    public var debounce: DebounceStateMachine.Output
    /// Time spent in detection + classification (seconds).
    public var processingTime: TimeInterval
    public var error: String?
}

/// Stages 2–4 wired together: detect -> select -> smooth -> crop-track -> classify -> debounce.
/// Not thread-safe: call from a single serial queue (the camera's video queue).
public final class GesturePipeline {
    public private(set) var config: AppConfig
    public let detector: HandPoseDetecting?
    public var classifier: PoseClassifying
    public private(set) var smoother: JointSmoother
    public private(set) var cropTracker: HandCropTracker
    public private(set) var stateMachine: DebounceStateMachine

    public init(config: AppConfig, detector: HandPoseDetecting?, classifier: PoseClassifying = RuleBasedPoseClassifier()) {
        self.config = config
        self.detector = detector
        self.classifier = classifier
        smoother = JointSmoother(alpha: config.smoothingAlpha, minConfidence: config.minJointConfidence)
        cropTracker = HandCropTracker(enabled: config.enableHandCrop)
        stateMachine = DebounceStateMachine(config: config)
    }

    public func updateConfig(_ config: AppConfig) {
        self.config = config
        smoother.alpha = min(max(config.smoothingAlpha, 0.01), 1)
        smoother.minConfidence = config.minJointConfidence
        cropTracker.enabled = config.enableHandCrop
        if !config.enableHandCrop { cropTracker.reset() }
        stateMachine.settings = DebounceStateMachine.Settings(config: config)
        stateMachine.reset()
    }

    public func reset() {
        smoother.reset()
        cropTracker.reset()
        stateMachine.reset()
    }

    /// Runs detection on a camera frame.
    public func process(pixelBuffer: CVPixelBuffer, timestamp: TimeInterval) -> PipelineResult {
        let start = DispatchTime.now().uptimeNanoseconds
        let region = cropTracker.nextRegion()
        var hands: [HandPoseFrame] = []
        var errorText: String?
        if let detector {
            do {
                hands = try detector.detect(pixelBuffer: pixelBuffer, region: region, timestamp: timestamp)
            } catch {
                errorText = error.localizedDescription
            }
        }
        var result = process(hands: hands, detectionRegion: region, timestamp: timestamp)
        result.processingTime = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        result.error = errorText
        return result
    }

    /// Runs the post-detection stages on already-detected hands (used for replay and tests).
    public func process(hands: [HandPoseFrame], detectionRegion: NormalizedRect? = nil, timestamp: TimeInterval) -> PipelineResult {
        let selected = HandSelector.select(hands, mode: config.handSelection)
        cropTracker.update(detected: selected, usedRegion: detectionRegion, minConfidence: config.minJointConfidence)
        let smoothed = smoother.smooth(selected)
        let classification = classifier.classify(smoothed, config: config)
        let output = stateMachine.process(
            gesture: classification.gesture,
            timestamp: timestamp,
            isLowConfidence: classification.isLowConfidence
        )
        return PipelineResult(
            timestamp: timestamp,
            allHands: hands,
            hand: smoothed,
            detectionRegion: detectionRegion,
            nextRegion: cropTracker.region,
            classification: classification,
            debounce: output,
            processingTime: 0,
            error: nil
        )
    }
}
