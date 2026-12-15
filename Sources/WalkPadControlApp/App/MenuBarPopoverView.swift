import AppKit
import SwiftUI
import WalkPadControlCore

/// Interactive menu bar popover widget (also reused in the standalone Control Window if re-opened).
struct MenuBarPopoverView: View {
    @ObservedObject var controller: AppController
    @State private var showGestures = false
    @State private var showTuning = false

    private let selectableGestures: [GestureType] = [.telephone, .peace, .threeFingers, .thumbsUp, .thumbsDown, .openPalm, .fist]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if controller.cameraStatus != .authorized || !controller.accessibilityTrusted {
                permissionsBanner
            }

            Divider()

            speedSection

            Divider()

            DisclosureGroup("Gestures (\(controller.config.gestures.count))", isExpanded: $showGestures) {
                gesturesSection
                    .padding(.top, 6)
            }
            .font(.subheadline.weight(.medium))

            DisclosureGroup("Feedback & Tuning", isExpanded: $showTuning) {
                tuningSection
                    .padding(.top, 6)
            }
            .font(.subheadline.weight(.medium))

            if let error = controller.configError ?? controller.cameraError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let status = controller.statusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            footerSection
        }
        .padding(14)
        .frame(width: 340)
        .onAppear {
            controller.refreshPermissions()
            controller.refreshCameras()
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 10) {
            Image(systemName: controller.menuBarSymbol)
                .font(.title3)
                .foregroundStyle(statusColor)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text("Hands Off")
                    .font(.headline)
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                    Text(statusLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Toggle("", isOn: Binding(
                get: { controller.trackingEnabled },
                set: { enabled in
                    if enabled { controller.enableTracking() } else { controller.pauseTracking() }
                }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
        }
    }

    private var statusColor: Color {
        if !controller.trackingEnabled { return .secondary }
        if controller.isDictating { return .red }
        return controller.cameraRunning ? .green : .orange
    }

    private var statusLabel: String {
        if !controller.trackingEnabled { return "Paused (camera off)" }
        if controller.isDictating { return "Listening" }
        if !controller.cameraRunning { return "Starting camera…" }
        if controller.isIdlePowerMode { return "Idle (\(Int(controller.config.idleFps)) fps)" }
        return "Tracking (\(Int(controller.config.targetFps)) fps)"
    }

    // MARK: - Permissions

    private var permissionsBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            if controller.cameraStatus != .authorized {
                HStack {
                    Image(systemName: "camera.fill")
                        .foregroundStyle(.orange)
                    Text("Camera access needed")
                        .font(.caption)
                    Spacer()
                    Button(controller.cameraStatus == .notDetermined ? "Grant" : "Settings…") {
                        controller.requestCameraAccess()
                    }
                    .controlSize(.small)
                }
            }
            if !controller.accessibilityTrusted {
                HStack {
                    Image(systemName: "hand.raised.square.fill")
                        .foregroundStyle(.orange)
                    Text("Accessibility access needed")
                        .font(.caption)
                    Spacer()
                    Button("Settings…") {
                        controller.requestAccessibility()
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(8)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Activation Speed & Cooldown

    private var speedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Activation Hold")
                        .font(.subheadline)
                    Spacer()
                    Text("\(Int(primaryHoldMs.rounded())) ms")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { primaryHoldMs },
                        set: { newMs in
                            controller.updateConfig { cfg in
                                if cfg.gestures.isEmpty { return }
                                for idx in cfg.gestures.indices {
                                    cfg.gestures[idx].holdMs = newMs
                                }
                            }
                        }
                    ),
                    in: 200...1500,
                    step: 50
                )
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Cooldown")
                        .font(.subheadline)
                    Spacer()
                    Text(String(format: "%.1f s", controller.config.cooldownMs / 1000))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { controller.config.cooldownMs },
                        set: { newMs in
                            controller.updateConfig { $0.cooldownMs = newMs }
                        }
                    ),
                    in: 500...4000,
                    step: 100
                )
            }
        }
    }

    private var primaryHoldMs: Double {
        controller.config.gestures.first?.holdMs ?? 600
    }

    // MARK: - Gestures

    private var gesturesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(controller.config.gestures.enumerated()), id: \.offset) { index, binding in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Picker("", selection: Binding(
                            get: { binding.gesture },
                            set: { newGesture in
                                controller.updateConfig { cfg in
                                    guard cfg.gestures.indices.contains(index) else { return }
                                    cfg.gestures[index].gesture = newGesture
                                }
                            }
                        )) {
                            ForEach(selectableGestures, id: \.self) { g in
                                Text(g.displayName).tag(g)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)

                        Picker("", selection: Binding(
                            get: { binding.action.mode },
                            set: { newMode in
                                controller.updateConfig { cfg in
                                    guard cfg.gestures.indices.contains(index) else { return }
                                    cfg.gestures[index].action.mode = newMode
                                }
                            }
                        )) {
                            Text("Tap").tag(ShortcutMode.tap)
                            Text("Hold-Toggle").tag(ShortcutMode.holdToggle)
                            Text("One-Shot").tag(ShortcutMode.oneShot)
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 104)

                        if controller.config.gestures.count > 1 {
                            Button {
                                controller.updateConfig { cfg in
                                    guard cfg.gestures.indices.contains(index) else { return }
                                    cfg.gestures.remove(at: index)
                                }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Remove gesture")
                        }
                    }

                    ShortcutRecorderView(shortcutString: Binding(
                        get: { binding.action.keys },
                        set: { newKeys in
                            controller.updateConfig { cfg in
                                guard cfg.gestures.indices.contains(index) else { return }
                                cfg.gestures[index].action.keys = newKeys
                            }
                        }
                    ))
                }
                .padding(8)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            let usedGestures = Set(controller.config.gestures.map(\.gesture))
            if let nextGesture = selectableGestures.first(where: { !usedGestures.contains($0) }) {
                Button {
                    controller.updateConfig { cfg in
                        cfg.gestures.append(
                            GestureBinding(
                                gesture: nextGesture,
                                holdMs: primaryHoldMs,
                                action: ActionConfig(keys: "return", mode: .tap)
                            )
                        )
                    }
                } label: {
                    Label("Add Gesture", systemImage: "plus.circle")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    // MARK: - Feedback & Tuning

    private var tuningSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Pause / Resume Shortcut")
                    .font(.caption)
                ShortcutRecorderView(shortcutString: Binding(
                    get: { controller.config.pauseShortcut ?? "" },
                    set: { newKeys in
                        controller.updateConfig { $0.pauseShortcut = newKeys.isEmpty ? nil : newKeys }
                    }
                ))
            }

            Toggle("Adaptive FPS (power saver)", isOn: Binding(
                get: { controller.config.adaptiveFps },
                set: { val in controller.updateConfig { $0.adaptiveFps = val } }
            ))
            .font(.caption)

            Toggle("Sound feedback", isOn: Binding(
                get: { controller.config.soundEnabled },
                set: { val in controller.updateConfig { $0.soundEnabled = val } }
            ))
            .font(.caption)

            Toggle("Show \"Can't see hand\" overlay", isOn: Binding(
                get: { controller.config.showLowConfidenceOverlay },
                set: { val in controller.updateConfig { $0.showLowConfidenceOverlay = val } }
            ))
            .font(.caption)

            Toggle("Require raised hand", isOn: Binding(
                get: { controller.config.requireRaisedHand },
                set: { val in controller.updateConfig { $0.requireRaisedHand = val } }
            ))
            .font(.caption)

            Toggle("Hand crop zoom (walking distance)", isOn: Binding(
                get: { controller.config.enableHandCrop },
                set: { val in controller.updateConfig { $0.enableHandCrop = val } }
            ))
            .font(.caption)

            HStack {
                Text("Hand")
                    .font(.caption)
                Spacer()
                Picker("", selection: Binding(
                    get: { controller.config.handSelection },
                    set: { val in controller.updateConfig { $0.handSelection = val } }
                )) {
                    Text("Nearest Center").tag(HandSelectionMode.nearestCenter)
                    Text("Left").tag(HandSelectionMode.left)
                    Text("Right").tag(HandSelectionMode.right)
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 140)
            }

            HStack {
                Text("Camera")
                    .font(.caption)
                Spacer()
                Picker("", selection: Binding(
                    get: { controller.config.cameraDeviceId ?? "" },
                    set: { val in controller.selectCamera(val.isEmpty ? nil : val) }
                )) {
                    Text("System Default").tag("")
                    ForEach(controller.debugModel.cameras) { cam in
                        Text(cam.name).tag(cam.id)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 140)
            }

            HStack(spacing: 8) {
                Button("Reset Listening") { controller.resetDictationState() }
                    .controlSize(.small)
                Button("Reload") { controller.reloadConfig() }
                    .controlSize(.small)
                    .help("Reload config.json from disk")
            }
            .padding(.top, 2)
            HStack(spacing: 8) {
                Button("Open JSON") { controller.openConfigFile() }
                    .controlSize(.small)
                Button("Recordings") { controller.revealRecordings() }
                    .controlSize(.small)
                    .help("Show saved session recordings in Finder")
            }
            .padding(.top, 2)
        }
    }

    // MARK: - Footer

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if controller.canUseLoginItem {
                Toggle("Launch at Login", isOn: Binding(
                    get: { controller.launchAtLogin },
                    set: { controller.setLaunchAtLogin($0) }
                ))
                .font(.caption)
            }

            HStack {
                Button {
                    controller.openDebugWindow()
                } label: {
                    Label("Camera Debug", systemImage: "video")
                }
                .controlSize(.small)

                Spacer()

                Button("Quit") {
                    NSApp.terminate(nil)
                }
                .controlSize(.small)
                .keyboardShortcut("q")
            }
        }
    }
}
