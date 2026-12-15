import CoreImage
import CoreVideo
import Foundation
import WalkPadControlCore

/// Snapshot delivered to the main thread after each processed frame.
struct FrameUpdate {
    var result: PipelineResult
    var preview: CGImage?
    var fps: Double
    var recordingElapsed: TimeInterval?
    var isIdlePowerMode: Bool
}

/// Runs the gesture pipeline on the camera's video queue. All mutable state here is only touched on
/// that queue; the main thread talks to it through `queue.async`.
final class FrameProcessor {
    let queue: DispatchQueue
    private let pipeline: GesturePipeline
    private let recorder = SessionRecorder(duration: 30)
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var previewEnabled = false
    private var lastTimestamp: TimeInterval?
    private var lastHandSeenAt: TimeInterval?
    private var isIdlePowerMode = false
    private var config: AppConfig
    private var fps: Double = 0

    /// Main-queue callbacks.
    var onUpdate: ((FrameUpdate) -> Void)?
    var onRecordingFinished: ((SessionRecording) -> Void)?
    /// Called on `videoQueue` whenever adaptive FPS switches between active and idle rates.
    var onEffectiveFpsChange: ((Double) -> Void)?

    init(queue: DispatchQueue, config: AppConfig) {
        self.queue = queue
        self.config = config
        pipeline = GesturePipeline(config: config, detector: HandPoseDetector(maximumHandCount: 2))
    }

    // MARK: main-thread API

    func setPreviewEnabled(_ enabled: Bool) {
        queue.async {
            self.previewEnabled = enabled
            if enabled {
                self.setIdleMode(false)
            }
        }
    }

    func updateConfig(_ config: AppConfig) {
        queue.async {
            self.config = config
            self.pipeline.updateConfig(config)
            if !config.adaptiveFps {
                self.setIdleMode(false)
            }
        }
    }

    func reset() {
        queue.async {
            self.pipeline.reset()
            self.lastTimestamp = nil
            self.lastHandSeenAt = nil
            self.setIdleMode(false)
            self.fps = 0
        }
    }

    func startRecording() { queue.async { self.recorder.start() } }

    func stopRecording() {
        queue.async {
            guard let rec = self.recorder.finish() else { return }
            DispatchQueue.main.async { self.onRecordingFinished?(rec) }
        }
    }

    // MARK: video queue

    func process(pixelBuffer: CVPixelBuffer, timestamp: TimeInterval) {
        if let last = lastTimestamp, timestamp > last {
            let instant = 1 / (timestamp - last)
            fps = fps == 0 ? instant : fps * 0.85 + instant * 0.15
        }
        lastTimestamp = timestamp

        let result = pipeline.process(pixelBuffer: pixelBuffer, timestamp: timestamp)

        // Adaptive FPS: ramp immediately to active FPS when a hand appears; drop to idle FPS
        // after `idleAfterSeconds` with no hand (unless debug preview is open).
        if config.adaptiveFps && !previewEnabled {
            if result.hand != nil {
                lastHandSeenAt = timestamp
                setIdleMode(false)
            } else {
                let reference = lastHandSeenAt ?? timestamp
                if lastHandSeenAt == nil { lastHandSeenAt = timestamp }
                if timestamp - reference >= config.idleAfterSeconds {
                    setIdleMode(true)
                }
            }
        } else {
            setIdleMode(false)
        }

        var recordingElapsed: TimeInterval?
        if recorder.isRecording {
            if let finished = recorder.append(hand: result.hand, timestamp: timestamp) {
                DispatchQueue.main.async { self.onRecordingFinished?(finished) }
            } else {
                recordingElapsed = recorder.elapsed
            }
        }

        var preview: CGImage?
        if previewEnabled {
            let image = CIImage(cvPixelBuffer: pixelBuffer)
            preview = ciContext.createCGImage(image, from: image.extent)
        }

        let update = FrameUpdate(
            result: result,
            preview: preview,
            fps: fps,
            recordingElapsed: recordingElapsed,
            isIdlePowerMode: isIdlePowerMode
        )
        DispatchQueue.main.async { self.onUpdate?(update) }
    }

    private func setIdleMode(_ idle: Bool) {
        guard idle != isIdlePowerMode else { return }
        isIdlePowerMode = idle
        let rate = idle ? config.idleFps : config.targetFps
        onEffectiveFpsChange?(rate)
    }
}
