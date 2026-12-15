import AppKit
import ApplicationServices
import AVFoundation

/// Camera + Accessibility checks with deep links to the exact System Settings pane.
enum PermissionManager {
    enum CameraStatus: Equatable {
        case authorized, notDetermined, denied, restricted
    }

    static var cameraStatus: CameraStatus {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        @unknown default: return .denied
        }
    }

    static func requestCamera(completion: @escaping @MainActor (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            Task { @MainActor in completion(granted) }
        }
    }

    static var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system "would like to control this computer" prompt (only if not yet trusted).
    static func promptForAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static let cameraSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!
    static let accessibilitySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    static func openCameraSettings() { NSWorkspace.shared.open(cameraSettingsURL) }
    static func openAccessibilitySettings() { NSWorkspace.shared.open(accessibilitySettingsURL) }
}
