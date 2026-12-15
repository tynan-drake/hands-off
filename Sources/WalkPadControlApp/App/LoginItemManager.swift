import Foundation
import ServiceManagement

/// `SMAppService.mainApp` wrapper. Login items only work when running from a real `.app` bundle,
/// so this degrades gracefully when launched via `swift run`.
enum LoginItemManager {
    static var isRunningFromAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    static var isEnabled: Bool {
        guard isRunningFromAppBundle else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    static var requiresApproval: Bool {
        isRunningFromAppBundle && SMAppService.mainApp.status == .requiresApproval
    }

    /// Returns an error message, or nil on success.
    static func setEnabled(_ enabled: Bool) -> String? {
        guard isRunningFromAppBundle else {
            return "Launch at Login needs the packaged Hands Off.app (run scripts/build-app.sh)."
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            if SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
                return "Approve Hands Off in System Settings › General › Login Items."
            }
            return nil
        } catch {
            return "Launch at Login failed: \(error.localizedDescription)"
        }
    }
}
