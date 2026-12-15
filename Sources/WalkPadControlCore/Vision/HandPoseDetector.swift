import CoreImage
import CoreVideo
import Foundation
import Vision

/// Abstraction over hand-pose detection so the pipeline can be driven by recordings in tests.
public protocol HandPoseDetecting: AnyObject {
    /// Detects up to two hands. `region` (normalized, origin bottom-left) crops & enlarges the input;
    /// returned joints are always in full-frame normalized coordinates.
    func detect(pixelBuffer: CVPixelBuffer, region: NormalizedRect?, timestamp: TimeInterval) throws -> [HandPoseFrame]
}

/// `VNDetectHumanHandPoseRequest` wrapper with optional ROI crop + upscale.
public final class HandPoseDetector: HandPoseDetecting {
    public var maximumHandCount: Int
    /// Side length (pixels) that cropped regions are rendered at before detection.
    public var cropRenderSize: CGFloat

    private let request = VNDetectHumanHandPoseRequest()

    public init(maximumHandCount: Int = 2, cropRenderSize: CGFloat = 384) {
        self.maximumHandCount = maximumHandCount
        self.cropRenderSize = cropRenderSize
    }

    private static let jointMap: [(VNHumanHandPoseObservation.JointName, JointName)] = [
        (.wrist, .wrist),
        (.thumbCMC, .thumbCMC), (.thumbMP, .thumbMP), (.thumbIP, .thumbIP), (.thumbTip, .thumbTip),
        (.indexMCP, .indexMCP), (.indexPIP, .indexPIP), (.indexDIP, .indexDIP), (.indexTip, .indexTip),
        (.middleMCP, .middleMCP), (.middlePIP, .middlePIP), (.middleDIP, .middleDIP), (.middleTip, .middleTip),
        (.ringMCP, .ringMCP), (.ringPIP, .ringPIP), (.ringDIP, .ringDIP), (.ringTip, .ringTip),
        (.littleMCP, .pinkyMCP), (.littlePIP, .pinkyPIP), (.littleDIP, .pinkyDIP), (.littleTip, .pinkyTip),
    ]

    public func detect(pixelBuffer: CVPixelBuffer, region: NormalizedRect?, timestamp: TimeInterval) throws -> [HandPoseFrame] {
        let width = Double(CVPixelBufferGetWidth(pixelBuffer))
        let height = Double(CVPixelBufferGetHeight(pixelBuffer))
        let aspect = height > 0 ? width / height : 4.0 / 3.0
        request.maximumHandCount = maximumHandCount

        let handler: VNImageRequestHandler
        if let region, region != .full {
            let image = CIImage(cvPixelBuffer: pixelBuffer)
            let ext = image.extent
            let rect = CGRect(
                x: ext.minX + region.x * ext.width,
                y: ext.minY + region.y * ext.height,
                width: region.width * ext.width,
                height: region.height * ext.height
            ).integral.intersection(ext)
            guard rect.width >= 8, rect.height >= 8 else { return [] }
            let scaleX = cropRenderSize / rect.width
            let scaleY = cropRenderSize / rect.height
            let cropped = image
                .cropped(to: rect)
                .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
                .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            handler = VNImageRequestHandler(ciImage: cropped, options: [:])
            // Use the integral rect actually cropped for the inverse mapping.
            let used = NormalizedRect(
                x: (rect.minX - ext.minX) / ext.width,
                y: (rect.minY - ext.minY) / ext.height,
                width: rect.width / ext.width,
                height: rect.height / ext.height
            )
            try handler.perform([request])
            return frames(from: request.results ?? [], region: used, timestamp: timestamp, aspect: aspect)
        } else {
            handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
            try handler.perform([request])
            return frames(from: request.results ?? [], region: nil, timestamp: timestamp, aspect: aspect)
        }
    }

    private func frames(from observations: [VNHumanHandPoseObservation], region: NormalizedRect?, timestamp: TimeInterval, aspect: Double) -> [HandPoseFrame] {
        observations.compactMap { obs in
            guard let points = try? obs.recognizedPoints(.all) else { return nil }
            var joints: [JointName: JointPoint] = [:]
            for (vnName, name) in Self.jointMap {
                guard let p = points[vnName] else { continue }
                var x = Double(p.location.x)
                var y = Double(p.location.y)
                if let region {
                    (x, y) = region.mapToFullFrame(x: x, y: y)
                }
                joints[name] = JointPoint(x: x, y: y, confidence: Double(p.confidence))
            }
            let chirality: HandChirality
            switch obs.chirality {
            case .left: chirality = .left
            case .right: chirality = .right
            default: chirality = .unknown
            }
            return HandPoseFrame(timestamp: timestamp, joints: joints, chirality: chirality, cropRect: region, imageAspect: aspect)
        }
    }
}
