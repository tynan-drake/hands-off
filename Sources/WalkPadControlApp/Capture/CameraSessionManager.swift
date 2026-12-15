import AVFoundation
import CoreMedia
import Foundation

struct CameraInfo: Identifiable, Hashable {
    let id: String // AVCaptureDevice.uniqueID
    let name: String
}

/// Stage 1. Owns the AVCaptureSession. Frames are delivered on `videoQueue`, throttled to `targetFps`.
///
/// `stop()` fully tears the session down (stopRunning + remove inputs/outputs + release device) so the
/// green camera indicator turns off completely while tracking is paused.
final class CameraSessionManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    /// Serial queue on which `onFrame` is called. `.utility` lets macOS prefer Apple Silicon
    /// Efficiency cores over Performance cores to minimize power draw.
    let videoQueue = DispatchQueue(label: "com.walkpadcontrol.video", qos: .utility)
    private let sessionQueue = DispatchQueue(label: "com.walkpadcontrol.session")

    /// Called on `videoQueue` with each (throttled) frame and its presentation time in seconds.
    var onFrame: ((CVPixelBuffer, TimeInterval) -> Void)?
    /// Called on the main queue when running state changes or an error occurs.
    var onStateChange: ((_ running: Bool, _ error: String?) -> Void)?

    private var session: AVCaptureSession?
    private var targetFps: Double = 15
    private var lastDelivered: TimeInterval = -1

    static func availableCameras() -> [CameraInfo] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
        return discovery.devices.map { CameraInfo(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func resolveDevice(id: String?) -> AVCaptureDevice? {
        if let id, let device = AVCaptureDevice(uniqueID: id) { return device }
        if let builtIn = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified) { return builtIn }
        return AVCaptureDevice.default(for: .video)
    }

    /// Adjusts the frame-delivery throttle live (called on `videoQueue` for adaptive FPS).
    func setEffectiveFps(_ fps: Double) {
        targetFps = max(fps, 1)
    }

    func start(deviceID: String?, targetFps: Double) {
        sessionQueue.async { [weak self] in
            self?.startOnSessionQueue(deviceID: deviceID, targetFps: targetFps)
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            self?.teardownOnSessionQueue()
            DispatchQueue.main.async { self?.onStateChange?(false, nil) }
        }
    }

    /// Synchronous stop for app termination.
    func stopSync() {
        sessionQueue.sync { teardownOnSessionQueue() }
    }

    private func startOnSessionQueue(deviceID: String?, targetFps: Double) {
        teardownOnSessionQueue()
        self.targetFps = max(targetFps, 1)
        lastDelivered = -1

        guard let device = Self.resolveDevice(id: deviceID) else {
            report(false, "No camera found")
            return
        }
        let session = AVCaptureSession()
        session.beginConfiguration()
        if session.canSetSessionPreset(.vga640x480) {
            session.sessionPreset = .vga640x480
        } else if session.canSetSessionPreset(.medium) {
            session.sessionPreset = .medium
        }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                report(false, "Cannot use camera \(device.localizedName)")
                return
            }
            session.addInput(input)
        } catch {
            session.commitConfiguration()
            report(false, "Camera error: \(error.localizedDescription)")
            return
        }

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        output.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()

        configureFrameRate(device: device, fps: self.targetFps)

        self.session = session
        session.startRunning()
        report(session.isRunning, session.isRunning ? nil : "Camera failed to start")
    }

    /// Caps the device frame rate when the active format supports it (timestamp throttling is the backstop).
    private func configureFrameRate(device: AVCaptureDevice, fps: Double) {
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        guard ranges.contains(where: { $0.minFrameRate <= fps && fps <= $0.maxFrameRate }) else { return }
        do {
            try device.lockForConfiguration()
            let duration = CMTime(value: 1, timescale: CMTimeScale(fps.rounded()))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            // Not fatal: throttling in the delegate still caps processing to targetFps.
        }
    }

    private func teardownOnSessionQueue() {
        guard let session else { return }
        session.stopRunning()
        session.beginConfiguration()
        for output in session.outputs {
            (output as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil, queue: nil)
            session.removeOutput(output)
        }
        for input in session.inputs { session.removeInput(input) }
        session.commitConfiguration()
        self.session = nil
    }

    private func report(_ running: Bool, _ error: String?) {
        DispatchQueue.main.async { [weak self] in self?.onStateChange?(running, error) }
    }

    // MARK: AVCaptureVideoDataOutputSampleBufferDelegate (videoQueue)

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let ts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard ts.isFinite else { return }
        let minInterval = 0.9 / targetFps
        if lastDelivered >= 0, ts - lastDelivered < minInterval { return }
        lastDelivered = ts
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame?(pixelBuffer, ts)
    }
}
