import AppKit
import AVFoundation
import SwiftUI
import WalkPadControlCore

struct SwitcherAppItem: Identifiable {
    let id: pid_t
    let number: Int
    let name: String
    let icon: NSImage?
    let app: NSRunningApplication
}

@MainActor
final class AppSwitcherModel: ObservableObject {
    @Published var items: [SwitcherAppItem] = []
    @Published var highlightedNumber: Int?
    @Published var holdProgress: Double = 0
    @Published var searchText: String = ""
    @Published var fluidVoiceActive: Bool = false
    @Published var waitingForPaste: Bool = false
    @Published var focusToken: Int = 0
}

/// Borderless NSPanel that can become key AND supports Cmd+V paste (essential for LSUIElement
/// menu-bar apps, which don't have a standard Edit menu, so FluidVoice's Cmd+V paste would otherwise be dropped).
private final class KeyablePanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 { // Escape
            onEscape?()
            return true
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
            switch chars {
            case "v": return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
            case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
            case "x": return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
            case "a": return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// AppKit NSTextField wrapper that reliably claims first-responder focus every time `focusToken` increments.
private struct AutoFocusTextField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var focusToken: Int
    var onTextChanged: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let tf = NSTextField()
        tf.isBordered = false
        tf.drawsBackground = false
        tf.focusRingType = .none
        tf.font = .systemFont(ofSize: 13)
        tf.textColor = .white
        tf.placeholderString = placeholder
        tf.delegate = context.coordinator
        return tf
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        nsView.placeholderString = placeholder
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AutoFocusTextField
        var lastFocusToken = -1

        init(_ parent: AutoFocusTextField) { self.parent = parent }

        func controlTextDidChange(_ obj: Notification) {
            guard let tf = obj.object as? NSTextField else { return }
            let val = tf.stringValue
            parent.text = val
            parent.onTextChanged(val)
        }
    }
}

/// Lightweight audio-level Voice Activity Detector (no ML, zero storage, ~0.1% CPU).
/// Runs ONLY while the App Switcher is open so Hands Off can automatically stop FluidVoice
/// ~0.55s after you finish speaking an app name or number—no Thumbs Up needed!
private final class SpeechEndDetector {
    private let engine = AVAudioEngine()
    private var running = false
    private var startedAt: TimeInterval = 0
    private var ambientSamples: [Float] = []
    private var ambientFloor: Float = 0.008
    private var speechFrames = 0
    private var speechDetected = false
    private var lastSpeechAt: TimeInterval = 0
    private let silenceDuration: TimeInterval = 0.55

    var onSpeechStarted: (() -> Void)?
    var onSpeechEnded: (() -> Void)?

    func start() {
        stop()
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                if granted { DispatchQueue.main.async { self?.beginAudio() } }
            }
            return
        }
        guard status == .authorized else { return }
        beginAudio()
    }

    func stop() {
        running = false
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        ambientSamples.removeAll()
        speechFrames = 0
        speechDetected = false
    }

    private func beginAudio() {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return }

        startedAt = ProcessInfo.processInfo.systemUptime
        ambientSamples.removeAll()
        ambientFloor = 0.008
        speechFrames = 0
        speechDetected = false
        lastSpeechAt = 0

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.process(buffer: buffer)
        }
        do {
            engine.prepare()
            try engine.start()
            running = true
        } catch {
            stop()
        }
    }

    private func process(buffer: AVAudioPCMBuffer) {
        guard running, let data = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }

        var sum: Float = 0
        for i in 0..<count {
            let s = data[i]
            sum += s * s
        }
        let rms = sqrt(sum / Float(count))
        let now = ProcessInfo.processInfo.systemUptime

        // Calibrate ambient noise floor (e.g. walking pad hum) during first 0.25s.
        if now - startedAt < 0.25 {
            ambientSamples.append(rms)
            let avg = ambientSamples.reduce(0, +) / Float(ambientSamples.count)
            ambientFloor = max(avg, 0.005)
            return
        }

        let threshold = max(0.015, ambientFloor * 2.4)
        if rms >= threshold {
            speechFrames += 1
            lastSpeechAt = now
            if !speechDetected && speechFrames >= 3 {
                speechDetected = true
                DispatchQueue.main.async { [weak self] in self?.onSpeechStarted?() }
            }
        } else if speechDetected && (now - lastSpeechAt >= silenceDuration) {
            running = false
            DispatchQueue.main.async { [weak self] in
                self?.stop()
                self?.onSpeechEnded?()
            }
        }
    }
}

/// Floating numbered App Switcher HUD controlled by:
/// - FluidVoice dictation into its focused search box (just say app name or number — auto-submits when you finish speaking!)
/// - Holding up 1–5 fingers silently
/// - Thumbs Down to cancel
@MainActor
final class AppSwitcherController {
    private let model = AppSwitcherModel()
    private let speechDetector = SpeechEndDetector()
    private var panel: KeyablePanel?
    private var dismissTimer: Timer?
    private var openedAt: TimeInterval = 0
    private var waitingForInitialRelease = true
    private var waitingForVoicePasteUntil: TimeInterval = 0
    private var candidateNumber: Int?
    private var candidateStart: TimeInterval = 0
    private let holdToSelectSeconds: TimeInterval = 0.45
    private let graceAfterOpenSeconds: TimeInterval = 0.55

    var isVisible: Bool { panel?.isVisible == true }
    var onSelect: ((NSRunningApplication) -> Void)?
    var onDismiss: (() -> Void)?
    /// Toggles FluidVoice's dictation shortcut so FluidVoice transcribes directly into the switcher.
    var onToggleFluidVoice: (() -> Void)?

    func show() {
        let apps = Self.runningApps(limit: 15)
        guard !apps.isEmpty else { return }
        model.items = apps.enumerated().map { idx, app in
            SwitcherAppItem(
                id: app.processIdentifier,
                number: idx + 1,
                name: app.localizedName ?? "App",
                icon: app.icon,
                app: app
            )
        }
        model.highlightedNumber = nil
        model.holdProgress = 0
        model.searchText = ""
        model.fluidVoiceActive = false
        model.waitingForPaste = false
        openedAt = ProcessInfo.processInfo.systemUptime
        waitingForInitialRelease = true
        waitingForVoicePasteUntil = 0
        candidateNumber = nil

        if panel == nil {
            let p = KeyablePanel(
                contentRect: NSRect(x: 0, y: 0, width: 580, height: 220),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            p.level = .statusBar
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.onEscape = { [weak self] in self?.hide() }
            let hosting = NSHostingView(rootView: AppSwitcherHUDView(
                model: model,
                onTextChanged: { [weak self] text in self?.evaluateVoiceText(text) },
                onClick: { [weak self] item in self?.confirm(item) },
                onCancel: { [weak self] in self?.hide() }
            ))
            p.contentView = hosting
            panel = p
        }

        if let p = panel, let screen = NSScreen.main {
            let size = p.contentView?.fittingSize ?? NSSize(width: 580, height: 220)
            let w = max(size.width, 540)
            let h = max(size.height, 180)
            let x = screen.visibleFrame.midX - w / 2
            let y = screen.visibleFrame.midY - h / 2 + 40
            p.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
            NSApp.activate(ignoringOtherApps: true)
            p.makeKeyAndOrderFront(nil)
        }

        // Re-focus the NSTextField on every open.
        model.focusToken += 1

        // Start FluidVoice dictation + silence detector automatically once the search field is focused.
        speechDetector.onSpeechEnded = { [weak self] in
            guard let self, self.isVisible, self.model.fluidVoiceActive else { return }
            self.finishFluidVoiceAndWaitForPaste()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.isVisible else { return }
            self.model.fluidVoiceActive = true
            self.onToggleFluidVoice?()
            self.speechDetector.start()
        }

        scheduleAutoDismiss()
    }

    func hide() {
        speechDetector.stop()
        stopFluidVoiceIfActive()
        dismissTimer?.invalidate()
        dismissTimer = nil
        panel?.orderOut(nil)
        candidateNumber = nil
        waitingForVoicePasteUntil = 0
        model.highlightedNumber = nil
        model.holdProgress = 0
        model.waitingForPaste = false
        model.searchText = ""
        onDismiss?()
    }

    /// Processes a live classified frame while the switcher is open.
    func handleFrame(_ classification: GestureClassification) {
        guard isVisible else { return }
        let now = ProcessInfo.processInfo.systemUptime

        // Brief grace period after opening so the 3-finger trigger pose doesn't immediately pick #3.
        if waitingForInitialRelease {
            if now - openedAt < graceAfterOpenSeconds && classification.gesture == .threeFingers {
                return
            }
            if classification.gesture != .threeFingers || now - openedAt >= 1.0 {
                waitingForInitialRelease = false
            } else {
                return
            }
        }

        if classification.gesture == .thumbsDown {
            hide()
            return
        }

        // Thumbs Up while dictating still works as an instant manual stop if desired.
        if classification.gesture == .thumbsUp && model.fluidVoiceActive {
            finishFluidVoiceAndWaitForPaste()
            return
        }

        if now < waitingForVoicePasteUntil {
            return
        } else if model.waitingForPaste {
            model.waitingForPaste = false
        }

        guard classification.note != .noHand, classification.note != .lowConfidence else {
            resetCandidate()
            return
        }

        let extendedCount = Finger.allCases.filter { classification.state(of: $0) == .extended }.count
        guard extendedCount >= 1 && extendedCount <= min(5, model.items.count) else {
            resetCandidate()
            return
        }

        scheduleAutoDismiss()

        if candidateNumber != extendedCount {
            candidateNumber = extendedCount
            candidateStart = now
            model.highlightedNumber = extendedCount
            model.holdProgress = 0
            return
        }

        let elapsed = now - candidateStart
        model.holdProgress = min(elapsed / holdToSelectSeconds, 1.0)
        if elapsed >= holdToSelectSeconds {
            let item = model.items[extendedCount - 1]
            confirm(item)
        }
    }

    private func evaluateVoiceText(_ text: String) {
        let lower = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty else { return }

        if lower.contains("cancel") || lower.contains("close") || lower.contains("dismiss") || lower.contains("never mind") {
            hide()
            return
        }

        let tokens = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        for token in tokens.reversed() {
            if let num = Self.numberMap[token], num >= 1, num <= model.items.count {
                confirm(model.items[num - 1])
                return
            }
        }

        // Exact / substring / word match against open app names.
        for item in model.items {
            let name = item.name.lowercased()
            if lower.contains(name) || name.contains(lower) {
                confirm(item)
                return
            }
            let nameWords = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            for word in nameWords where word.count >= 2 && tokens.contains(word) {
                confirm(item)
                return
            }
        }
    }

    private func finishFluidVoiceAndWaitForPaste() {
        speechDetector.stop()
        stopFluidVoiceIfActive()
        model.waitingForPaste = true
        waitingForVoicePasteUntil = ProcessInfo.processInfo.systemUptime + 2.5
        resetCandidate()
        scheduleAutoDismiss()
    }

    private func stopFluidVoiceIfActive() {
        guard model.fluidVoiceActive else { return }
        model.fluidVoiceActive = false
        onToggleFluidVoice?()
    }

    private func confirm(_ item: SwitcherAppItem) {
        let app = item.app
        hide()
        app.activate(options: [.activateAllWindows])
        onSelect?(app)
    }

    private func resetCandidate() {
        candidateNumber = nil
        model.highlightedNumber = nil
        model.holdProgress = 0
    }

    private func scheduleAutoDismiss() {
        dismissTimer?.invalidate()
        dismissTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    private static func runningApps(limit: Int) -> [NSRunningApplication] {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let regular = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != selfPID
        }
        let ordered = regular.sorted { a, b in
            if a.processIdentifier == frontPID { return false }
            if b.processIdentifier == frontPID { return true }
            return (a.localizedName ?? "") < (b.localizedName ?? "")
        }
        return Array(ordered.prefix(limit))
    }

    private static let numberMap: [String: Int] = [
        "1": 1, "one": 1, "won": 1,
        "2": 2, "two": 2, "to": 2, "too": 2,
        "3": 3, "three": 3,
        "4": 4, "four": 4, "for": 4,
        "5": 5, "five": 5,
        "6": 6, "six": 6,
        "7": 7, "seven": 7,
        "8": 8, "eight": 8, "ate": 8,
        "9": 9, "nine": 9,
        "10": 10, "ten": 10,
        "11": 11, "eleven": 11,
        "12": 12, "twelve": 12,
        "13": 13, "thirteen": 13,
        "14": 14, "fourteen": 14,
        "15": 15, "fifteen": 15,
    ]
}

private struct AppSwitcherHUDView: View {
    @ObservedObject var model: AppSwitcherModel
    var onTextChanged: (String) -> Void
    var onClick: (SwitcherAppItem) -> Void
    var onCancel: () -> Void

    private let columns = Array(repeating: GridItem(.fixed(102), spacing: 10), count: 5)

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Text("Switch App")
                    .font(.headline)
                    .foregroundStyle(.white)

                HStack(spacing: 6) {
                    Image(systemName: model.fluidVoiceActive ? "mic.fill" : "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(model.fluidVoiceActive ? .red : .white.opacity(0.7))
                    AutoFocusTextField(
                        text: $model.searchText,
                        placeholder: model.waitingForPaste ? "Switching…" : "Just say app name or number…",
                        focusToken: model.focusToken,
                        onTextChanged: onTextChanged
                    )
                    .frame(height: 18)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                Text("1–5 fingers • 👎 cancel")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.65))
            }

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(model.items) { item in
                    let isSelected = model.highlightedNumber == item.number
                    Button { onClick(item) } label: {
                        VStack(spacing: 6) {
                            ZStack(alignment: .topLeading) {
                                if let icon = item.icon {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .frame(width: 48, height: 48)
                                } else {
                                    Image(systemName: "app.fill")
                                        .font(.system(size: 36))
                                        .frame(width: 48, height: 48)
                                }
                                Text("\(item.number)")
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                                    .frame(width: 20, height: 20)
                                    .background(isSelected ? Color.accentColor : Color.black.opacity(0.75), in: Circle())
                                    .offset(x: -6, y: -6)
                            }
                            Text(item.name)
                                .font(.caption)
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .frame(width: 82)

                            ProgressView(value: isSelected ? model.holdProgress : 0)
                                .progressViewStyle(.linear)
                                .tint(.accentColor)
                                .frame(width: 72)
                                .opacity(isSelected ? 1 : 0)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 12)
                                .fill(isSelected ? Color.accentColor.opacity(0.28) : Color.white.opacity(0.08))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 18))
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
        .environment(\.colorScheme, .dark)
    }
}
