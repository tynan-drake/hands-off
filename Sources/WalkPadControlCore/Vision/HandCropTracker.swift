import Foundation

/// Tracks a region of interest around the last detected hand so the next frame can be cropped and
/// enlarged before running Vision. At walking-pad distance (1–1.5 m) the hand is small in a 640x480
/// frame; cropping to ~2.4x the hand extent and upscaling makes Vision far more reliable.
///
/// Pure value type: no Vision or camera types, fully unit-testable.
public struct HandCropTracker: Sendable {
    public var enabled: Bool
    /// ROI side length relative to the larger hand extent.
    public var paddingScale: Double
    /// Minimum ROI side (normalized to frame height).
    public var minSide: Double
    /// Consecutive cropped misses before falling back to full-frame detection.
    public var maxCroppedMisses: Int
    /// Force a full-frame pass every N frames even while tracking (picks up re-centred / other hands).
    public var periodicFullFrameInterval: Int

    public private(set) var region: NormalizedRect?
    public private(set) var consecutiveMisses = 0
    private var framesSinceFullFrame = 0

    public init(
        enabled: Bool = true,
        paddingScale: Double = 2.4,
        minSide: Double = 0.32,
        maxCroppedMisses: Int = 2,
        periodicFullFrameInterval: Int = 45
    ) {
        self.enabled = enabled
        self.paddingScale = paddingScale
        self.minSide = minSide
        self.maxCroppedMisses = maxCroppedMisses
        self.periodicFullFrameInterval = periodicFullFrameInterval
    }

    public mutating func reset() {
        region = nil
        consecutiveMisses = 0
        framesSinceFullFrame = 0
    }

    /// The region to run detection on for the next frame (nil = full frame).
    public mutating func nextRegion() -> NormalizedRect? {
        guard enabled, let region else {
            framesSinceFullFrame = 0
            return nil
        }
        framesSinceFullFrame += 1
        if periodicFullFrameInterval > 0, framesSinceFullFrame >= periodicFullFrameInterval {
            framesSinceFullFrame = 0
            return nil
        }
        return region
    }

    /// Feeds back the result of the detection pass that used `usedRegion`.
    public mutating func update(detected hand: HandPoseFrame?, usedRegion: NormalizedRect?, minConfidence: Double) {
        guard enabled else {
            region = nil
            return
        }
        if let hand, let box = hand.boundingBox(minConfidence: minConfidence) {
            consecutiveMisses = 0
            region = Self.roi(around: box, aspect: hand.imageAspect, paddingScale: paddingScale, minSide: minSide)
            return
        }
        if usedRegion != nil {
            consecutiveMisses += 1
            if consecutiveMisses >= maxCroppedMisses {
                region = nil
                consecutiveMisses = 0
            }
        } else {
            // Full-frame miss: nothing to track.
            region = nil
            consecutiveMisses = 0
        }
    }

    /// Computes a padded ROI that is *square in pixels* (so upscaling does not distort the hand),
    /// clamped inside the frame.
    public static func roi(around box: NormalizedRect, aspect: Double, paddingScale: Double, minSide: Double) -> NormalizedRect {
        // Work in units of frame height: x extent in pixels-equivalent = width * aspect.
        let extent = max(box.width * aspect, box.height)
        var side = max(extent * paddingScale, minSide)
        side = min(side, 1.0, aspect) // cannot exceed the frame
        let h = side
        let w = side / aspect
        var x = box.midX - w / 2
        var y = box.midY - h / 2
        x = min(max(x, 0), 1 - w)
        y = min(max(y, 0), 1 - h)
        return NormalizedRect(x: x, y: y, width: w, height: h)
    }
}
