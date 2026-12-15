import AppKit
import Combine
import SwiftUI
import os
import WalkPadControlCore

let log = Logger(subsystem: "com.walkpadcontrol.app", category: "app")

/// Live data for the camera debug window.
final class DebugModel: ObservableObject {
    @Published var preview: CGImage?
    @Published var result: PipelineResult?
    @Published var fps: Double = 0
    @Published var cameras: [CameraInfo] = []
    @Published var recordingElapsed: TimeInterval?
    @Published var lastRecordingURL: URL?
    @Published var recordingError: String?
}

/// Wires the six pipeline stages together and owns app-level state shown in the menu bar.
@MainActor
final class AppController: ObservableObject {
    static let shared = AppController()

    // Menu bar state
    @Published private(set) var trackingEnabled = false
    @Published private(set) var cameraRunning = false
    @Published private(set) var isIdlePowerMode = false
    @Published private(set) var cameraError: String?
    @Published private(set) var cameraStatus: PermissionManager.CameraStatus = PermissionManager.cameraStatus
    @Published private(set) var accessibilityTrusted = PermissionManager.isAccessibilityTrusted
    @Published private(set) var isDictating = false
    @Published private(set) var configError: String?
    @Published private(set) var launchAtLogin = LoginItemManager.isEnabled
    @Published private(set) var statusMessage: String?
    @Published private(set) var lastGesture: String?

    let debugModel = DebugModel()
    let configStore = ConfigStore()
    @Published private(set) var config: AppConfig

    private let camera = CameraSessionManager()
    private let processor: FrameProcessor
    private let router: GestureRouter
    // Lazy: AppKit windows must not be created before NSApplication has finished launching.
    private lazy var overlay = FloatingOverlayController()
    private lazy var appSwitcher = AppSwitcherController()
    private let sounds = SoundFeedback()
    private var debugWindow: CameraDebugWindowController?
    private var controlWindow: NSWindow?
    private var permissionTimer: Timer?
    private var hotKeyManager: GlobalHotKeyManager?
    private var wasTrackingBeforeSleep = false
    /// Suppresses normal gestures after closing the App Switcher until the hand is lowered/cleared
    /// and a short cooldown passes, preventing #2 (Peace), #3 (Three Fingers), or #5 (Open Palm)
    /// from immediately re-firing as normal gestures.
    private var postSwitcherCooldownUntil: TimeInterval = 0
    private var waitingForPostSwitcherRelease = false
    private var postSwitcherClearFrames = 0

    init() {
        var loaded = AppConfig.default
        var loadError: String?
        do {
            loaded = try configStore.load()
        } catch {
            loadError = "\(error.localizedDescription) — using defaults."
            log.error("Config load failed: \(error.localizedDescription, privacy: .public)")
        }
        config = loaded
        configError = loadError
        processor = FrameProcessor(queue: camera.videoQueue, config: loaded)
        router = GestureRouter(config: loaded, sender: CGEventKeySender())
        sounds.apply(enabled: loaded.soundEnabled, start: loaded.startSound, stop: loaded.stopSound)

        camera.onFrame = { [processor] pixelBuffer, ts in
            processor.process(pixelBuffer: pixelBuffer, timestamp: ts)
        }
        camera.onStateChange = { [weak self] running, error in
            MainActor.assumeIsolated {
                self?.cameraRunning = running
                self?.cameraError = error
            }
        }
        processor.onUpdate = { [weak self] update in
            MainActor.assumeIsolated { self?.handle(update) }
        }
        processor.onRecordingFinished = { [weak self] recording in
            MainActor.assumeIsolated { self?.saveRecording(recording) }
        }
        processor.onEffectiveFpsChange = { [camera] fps in
            camera.setEffectiveFps(fps)
        }

        configStore.startWatching { [weak self] in
            MainActor.assumeIsolated { self?.reloadConfig(silent: true) }
        }
        if cameraStatus != .authorized || !accessibilityTrusted {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.refreshPermissions()
                    if self.cameraStatus == .authorized && self.accessibilityTrusted {
                        self.permissionTimer?.invalidate()
                        self.permissionTimer = nil
                    }
                }
            }
        }
        observeSleepAndLock()
        hotKeyManager = GlobalHotKeyManager { [weak self] in
            MainActor.assumeIsolated { self?.toggleTrackingFromHotKey() }
        }
        hotKeyManager?.register(shortcutString: loaded.pauseShortcut)
    }

    private func toggleTrackingFromHotKey() {
        if trackingEnabled {
            pauseTracking()
            sounds.playStop()
            overlay.show(.message("Hands Off Paused"))
        } else {
            enableTracking()
            sounds.playStart()
            overlay.show(.message("Hands Off Resumed"))
        }
    }

    private func observeSleepAndLock() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleSystemSleepOrLock() }
        }
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleSystemSleepOrLock() }
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleSystemWakeOrUnlock() }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleSystemWakeOrUnlock() }
        }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleSystemSleepOrLock() }
        }
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleSystemWakeOrUnlock() }
        }
    }

    private func handleSystemSleepOrLock() {
        guard trackingEnabled else { return }
        wasTrackingBeforeSleep = true
        pauseTracking()
    }

    private func handleSystemWakeOrUnlock() {
        guard wasTrackingBeforeSleep else { return }
        wasTrackingBeforeSleep = false
        enableTracking()
    }

    // MARK: Tracking

    func toggleTracking() {
        trackingEnabled ? pauseTracking() : enableTracking()
    }

    func enableTracking() {
        refreshPermissions()
        switch PermissionManager.cameraStatus {
        case .authorized:
            trackingEnabled = true
            cameraError = nil
            processor.reset()
            camera.start(deviceID: config.cameraDeviceId, targetFps: config.targetFps)
        case .notDetermined:
            PermissionManager.requestCamera { [weak self] granted in
                guard let self else { return }
                self.refreshPermissions()
                if granted { self.enableTracking() } else { self.cameraError = "Camera permission denied" }
            }
        case .denied, .restricted:
            trackingEnabled = false
            cameraError = "Camera permission missing"
        }
    }

    /// Fully stops the camera (green light off) and releases any held keys.
    func pauseTracking() {
        trackingEnabled = false
        isIdlePowerMode = false
        camera.stop()
        processor.reset()
        router.releaseAll()
        isDictating = router.isDictating
        overlay.show(isDictating ? .listening : .hidden)
        debugModel.result = nil
        debugModel.preview = nil
    }

    func resetDictationState() {
        router.resetDictationState()
        isDictating = false
        overlay.show(.hidden)
    }

    /// Called from applicationWillTerminate: never leave a key stuck down or the camera running.
    func shutdown() {
        hotKeyManager?.unregister()
        router.releaseAll()
        camera.stopSync()
        configStore.stopWatching()
        permissionTimer?.invalidate()
    }

    // MARK: Frame handling

    private func handle(_ update: FrameUpdate) {
        guard trackingEnabled else { return }
        if isIdlePowerMode != update.isIdlePowerMode {
            isIdlePowerMode = update.isIdlePowerMode
        }
        let result = update.result
        if debugWindow?.isVisible == true {
            debugModel.preview = update.preview
            debugModel.result = result
            debugModel.fps = update.fps
            debugModel.recordingElapsed = update.recordingElapsed
        }

        // While the App Switcher HUD is open, route finger counts to it instead of normal gestures.
        if appSwitcher.isVisible {
            appSwitcher.handleFrame(result.classification)
            return
        }

        // After closing the App Switcher, wait for both a short cooldown AND hand release
        // (hand lowered/gone or closed) before allowing normal gestures again.
        if waitingForPostSwitcherRelease {
            let now = ProcessInfo.processInfo.systemUptime
            let isClear = result.classification.note == .noHand
                || result.classification.gesture == .none
                || result.classification.gesture == .fist
            if isClear {
                postSwitcherClearFrames += 1
            } else {
                postSwitcherClearFrames = 0
            }
            if now >= postSwitcherCooldownUntil && postSwitcherClearFrames >= 3 {
                waitingForPostSwitcherRelease = false
                processor.reset()
            } else {
                return
            }
        }

        if let fired = result.debounce.fired {
            fire(fired)
            return
        }

        switch result.debounce.state {
        case let .armed(g, _, progress):
            overlay.updateArming(gestureName: g.displayName, progress: progress)
        default:
            if case .arming = overlay.mode {
                overlay.show(isDictating ? .listening : .hidden)
            }
            let showLow = config.showLowConfidenceOverlay && result.debounce.showLowConfidence
            if showLow, overlay.mode == .hidden {
                overlay.show(.cantSeeHand)
            } else if !showLow, overlay.mode == .cantSeeHand {
                overlay.show(isDictating ? .listening : .hidden)
            }
        }
    }

    private func beginPostSwitcherCooldown() {
        processor.reset()
        waitingForPostSwitcherRelease = true
        postSwitcherClearFrames = 0
        postSwitcherCooldownUntil = ProcessInfo.processInfo.systemUptime + 1.0
    }

    private func fire(_ gesture: GestureType) {
        lastGesture = gesture.displayName

        // Seamless dictation -> send transition: if this action requests finishing dictation first
        // and dictation is active, stop dictation now, wait briefly for text paste, then send this action.
        if let binding = config.binding(for: gesture),
           binding.action.finishDictationFirst,
           let dictationGesture = router.activeGestures.first,
           dictationGesture != gesture {
            _ = router.handle(fired: dictationGesture)
            isDictating = router.isDictating
            sounds.playStop()
            overlay.show(.message("Finishing & sending…"))
            let delay = max(binding.action.finishDictationDelayMs, 0) / 1000
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.dispatchAction(for: gesture)
            }
            return
        }

        dispatchAction(for: gesture)
    }

    private func dispatchAction(for gesture: GestureType) {
        let outcome = router.handle(fired: gesture)
        isDictating = router.isDictating
        log.info("Fired \(gesture.rawValue, privacy: .public): \(String(describing: outcome), privacy: .public)")
        switch outcome {
        case .started:
            sounds.playStart()
            overlay.show(.listening)
            statusMessage = nil
        case .stopped:
            sounds.playStop()
            overlay.show(.stopped)
            statusMessage = nil
        case .triggered:
            sounds.playStart()
            overlay.show(.message("\(gesture.displayName) sent"))
            statusMessage = nil
        case .appSwitcher:
            sounds.playStart()
            appSwitcher.onToggleFluidVoice = { [weak self] in
                guard let self,
                      let dictationBinding = self.config.gestures.first(where: { $0.action.type == .shortcut && $0.action.mode == .tap }),
                      let shortcut = try? ShortcutParser.parse(dictationBinding.action.keys)
                else { return }
                try? self.router.sender.tap(shortcut)
            }
            appSwitcher.onSelect = { [weak self] app in
                guard let self else { return }
                self.sounds.playStart()
                self.beginPostSwitcherCooldown()
                self.overlay.show(.message("Switched to \(app.localizedName ?? "App")"))
            }
            appSwitcher.onDismiss = { [weak self] in
                self?.beginPostSwitcherCooldown()
            }
            appSwitcher.show()
            statusMessage = nil
        case .unbound:
            overlay.show(isDictating ? .listening : .hidden)
        case let .failed(_, error):
            sounds.playError()
            refreshPermissions()
            statusMessage = error.localizedDescription
            if error == .accessibilityNotTrusted {
                overlay.show(.message("Accessibility permission needed"))
            } else {
                overlay.show(.message(error.localizedDescription))
            }
        }
    }

    // MARK: Config

    func reloadConfig(silent: Bool = false) {
        do {
            let newConfig = try configStore.load()
            configError = nil
            apply(newConfig)
            if !silent { statusMessage = "Config reloaded" }
        } catch {
            configError = "\(error.localizedDescription) — keeping previous config."
        }
    }

    private func apply(_ newConfig: AppConfig) {
        guard newConfig != config else { return }
        let cameraChanged = newConfig.cameraDeviceId != config.cameraDeviceId || newConfig.targetFps != config.targetFps
        config = newConfig
        router.updateConfig(newConfig)
        isDictating = router.isDictating
        processor.updateConfig(newConfig)
        sounds.apply(enabled: newConfig.soundEnabled, start: newConfig.startSound, stop: newConfig.stopSound)
        hotKeyManager?.register(shortcutString: newConfig.pauseShortcut)
        if cameraChanged, trackingEnabled {
            camera.start(deviceID: newConfig.cameraDeviceId, targetFps: newConfig.targetFps)
        }
    }

    func openConfigFile() {
        _ = try? configStore.load() // ensure it exists
        NSWorkspace.shared.open(configStore.configURL)
    }

    func revealRecordings() {
        try? FileManager.default.createDirectory(at: configStore.recordingsURL, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([configStore.recordingsURL])
    }

    /// Mutates the live config, persists it to config.json and applies it to the pipeline.
    /// The change is applied even if saving fails, so the UI never fights the user.
    func updateConfig(_ mutate: (inout AppConfig) -> Void) {
        var c = config
        mutate(&c)
        guard c != config else { return }
        do {
            try configStore.save(c)
            configError = nil
        } catch {
            configError = "Couldn't save config: \(error.localizedDescription)"
            log.error("Config save failed: \(error.localizedDescription, privacy: .public)")
        }
        apply(c)
    }

    func selectCamera(_ id: String?) {
        updateConfig { $0.cameraDeviceId = id }
    }

    func refreshCameras() {
        debugModel.cameras = CameraSessionManager.availableCameras()
    }

    // MARK: Control window (fallback when the menu bar icon is hidden, e.g. behind the notch)

    func openControlWindow() {
        if controlWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 340, height: 520),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Hands Off"
            window.isReleasedWhenClosed = false
            let hosting = NSHostingView(rootView: MenuBarPopoverView(controller: self))
            hosting.sizingOptions = [.preferredContentSize]
            window.contentView = hosting
            window.center()
            controlWindow = window
        }
        refreshCameras()
        NSApp.activate(ignoringOtherApps: true)
        controlWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Permissions & login item

    func refreshPermissions() {
        let cam = PermissionManager.cameraStatus
        if cam != cameraStatus { cameraStatus = cam }
        let ax = PermissionManager.isAccessibilityTrusted
        if ax != accessibilityTrusted { accessibilityTrusted = ax }
        let login = LoginItemManager.isEnabled
        if login != launchAtLogin { launchAtLogin = login }
    }

    func requestCameraAccess() {
        if PermissionManager.cameraStatus == .notDetermined {
            PermissionManager.requestCamera { [weak self] _ in self?.refreshPermissions() }
        } else {
            PermissionManager.openCameraSettings()
        }
    }

    func requestAccessibility() {
        PermissionManager.promptForAccessibility()
        PermissionManager.openAccessibilitySettings()
    }

    var canUseLoginItem: Bool { LoginItemManager.isRunningFromAppBundle }

    func setLaunchAtLogin(_ enabled: Bool) {
        statusMessage = LoginItemManager.setEnabled(enabled)
        refreshPermissions()
    }

    // MARK: Debug window & recording

    func openDebugWindow() {
        if debugWindow == nil {
            debugWindow = CameraDebugWindowController(controller: self, model: debugModel) { [weak self] in
                self?.processor.setPreviewEnabled(false)
            }
        }
        refreshCameras()
        processor.setPreviewEnabled(true)
        debugWindow?.show()
        if !trackingEnabled { enableTracking() }
    }

    var selectedCameraID: String? { config.cameraDeviceId }

    func startRecording() {
        guard trackingEnabled else {
            debugModel.recordingError = "Enable tracking first."
            return
        }
        debugModel.recordingError = nil
        debugModel.recordingElapsed = 0
        processor.startRecording()
    }

    func stopRecording() { processor.stopRecording() }

    private func saveRecording(_ recording: SessionRecording) {
        debugModel.recordingElapsed = nil
        do {
            let url = try SessionRecorder.save(recording, to: configStore.recordingsURL)
            debugModel.lastRecordingURL = url
            log.info("Saved recording \(url.path, privacy: .public)")
        } catch {
            debugModel.recordingError = error.localizedDescription
        }
    }

    // MARK: Menu bar icon

    var menuBarSymbol: String {
        if !trackingEnabled { return "hand.raised.slash" }
        if isDictating { return "mic.fill" }
        return "hand.raised"
    }
}
