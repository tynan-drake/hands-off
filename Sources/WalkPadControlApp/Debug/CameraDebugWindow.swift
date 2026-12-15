import AppKit
import SwiftUI
import WalkPadControlCore

/// Hosts the debug view in a regular window. Closing it turns the preview image stream off.
@MainActor
final class CameraDebugWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let onClose: () -> Void

    init(controller: AppController, model: DebugModel, onClose: @escaping () -> Void) {
        self.onClose = onClose
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = "Hands Off — Camera Debug"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: CameraDebugView(controller: controller, model: model))
        window.delegate = self
        window.center()
    }

    var isVisible: Bool { window.isVisible }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated { onClose() }
    }
}

struct CameraDebugView: View {
    @ObservedObject var controller: AppController
    @ObservedObject var model: DebugModel

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VideoOverlayView(model: model)
                .aspectRatio(4.0 / 3.0, contentMode: .fit)
                .frame(minWidth: 480)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            ReadoutPanel(controller: controller, model: model)
                .frame(width: 320)
        }
        .padding(16)
        .frame(minWidth: 860, minHeight: 520)
    }
}

/// Mirrored video with 21 joints, skeleton, and crop ROI. Vision coordinates are bottom-left origin;
/// the view mirrors horizontally (like a selfie) and flips Y.
struct VideoOverlayView: View {
    @ObservedObject var model: DebugModel

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let image = model.preview {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaleEffect(x: -1, y: 1)
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    Text("No camera frames — enable tracking")
                        .foregroundStyle(.secondary)
                }
                Canvas { ctx, size in
                    guard let result = model.result else { return }
                    func pt(_ x: Double, _ y: Double) -> CGPoint {
                        CGPoint(x: (1 - x) * size.width, y: (1 - y) * size.height)
                    }
                    func rect(_ r: NormalizedRect) -> CGRect {
                        let a = pt(r.maxX, r.maxY)
                        return CGRect(x: a.x, y: a.y, width: r.width * size.width, height: r.height * size.height)
                    }
                    if let roi = result.detectionRegion {
                        ctx.stroke(Path(rect(roi)), with: .color(.yellow), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    }
                    if let next = result.nextRegion, next != result.detectionRegion {
                        ctx.stroke(Path(rect(next)), with: .color(.yellow.opacity(0.35)), lineWidth: 1)
                    }
                    let minConf = 0.5
                    for hand in result.allHands {
                        draw(hand, ctx: ctx, pt: pt, color: .gray.opacity(0.6), minConf: minConf)
                    }
                    if let hand = result.hand {
                        draw(hand, ctx: ctx, pt: pt, color: .green, minConf: minConf)
                    }
                }
            }
        }
    }

    private func draw(_ hand: HandPoseFrame, ctx: GraphicsContext, pt: (Double, Double) -> CGPoint, color: Color, minConf: Double) {
        for (a, b) in JointName.skeleton {
            guard let pa = hand.joints[a], let pb = hand.joints[b], pa.confidence >= minConf, pb.confidence >= minConf else { continue }
            var path = Path()
            path.move(to: pt(pa.x, pa.y))
            path.addLine(to: pt(pb.x, pb.y))
            ctx.stroke(path, with: .color(color), lineWidth: 2)
        }
        for (_, p) in hand.joints {
            let c = pt(p.x, p.y)
            let r: CGFloat = 4
            let dot = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            ctx.fill(dot, with: .color(p.confidence >= minConf ? color : .red.opacity(0.7)))
        }
    }
}

struct ReadoutPanel: View {
    @ObservedObject var controller: AppController
    @ObservedObject var model: DebugModel

    var body: some View {
        let result = model.result
        let c = result?.classification
        VStack(alignment: .leading, spacing: 12) {
            GroupBox("Gesture") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(c?.gesture.displayName ?? "—").font(.title2.weight(.semibold))
                        Spacer()
                        Text(String(format: "%.0f%%", (c?.confidence ?? 0) * 100)).monospacedDigit()
                    }
                    Text("Note: \(c?.note.rawValue ?? "—")").font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach(Finger.allCases, id: \.self) { finger in
                            FingerChip(finger: finger, state: c?.state(of: finger) ?? .unknown)
                        }
                    }
                    if let hand = result?.hand {
                        Text(String(format: "Hand: %@ · wrist y %.2f · scale %.3f",
                                    hand.chirality.rawValue,
                                    hand.joints[.wrist]?.y ?? 0,
                                    c?.handScale ?? 0))
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("Debounce") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(result?.debounce.state.name ?? "idle").font(.headline)
                        if let g = result?.debounce.state.gesture { Text("(\(g.displayName))").foregroundStyle(.secondary) }
                        Spacer()
                        Text(String(format: "match %.0f%%", (result?.debounce.matchRatio ?? 0) * 100))
                            .font(.caption).monospacedDigit()
                    }
                    ProgressView(value: result?.debounce.state.progress ?? 0)
                    if result?.debounce.showLowConfidence == true {
                        Text("Low confidence: can't see hand clearly").font(.caption).foregroundStyle(.orange)
                    }
                    Text(controller.isDictating ? "Dictation: Listening" : "Dictation: Idle").font(.caption)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("Performance") {
                HStack {
                    Text(String(format: "%.1f fps", model.fps)).monospacedDigit()
                    Spacer()
                    Text(String(format: "%.1f ms / frame", (result?.processingTime ?? 0) * 1000)).monospacedDigit()
                    Spacer()
                    Text(result?.detectionRegion == nil ? "full" : "crop").foregroundStyle(.secondary)
                }
                .font(.caption)
            }

            GroupBox("Camera") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Camera", selection: Binding<String>(
                        get: { controller.selectedCameraID ?? "" },
                        set: { controller.selectCamera($0.isEmpty ? nil : $0) }
                    )) {
                        Text("Default (built-in)").tag("")
                        ForEach(model.cameras) { cam in Text(cam.name).tag(cam.id) }
                    }
                    .labelsHidden()
                    Button(controller.trackingEnabled ? "Pause Tracking" : "Enable Tracking") {
                        controller.toggleTracking()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("Session Recorder") {
                VStack(alignment: .leading, spacing: 6) {
                    if let elapsed = model.recordingElapsed {
                        ProgressView(value: min(elapsed / 30, 1)) {
                            Text(String(format: "Recording… %.0f / 30 s", elapsed)).font(.caption)
                        }
                        Button("Stop & Save") { controller.stopRecording() }
                    } else {
                        Button("Record 30s Session") { controller.startRecording() }
                    }
                    if let url = model.lastRecordingURL {
                        Button("Saved \(url.lastPathComponent) — Reveal") {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                    if let err = model.recordingError {
                        Text(err).font(.caption).foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 0)
        }
    }
}

struct FingerChip: View {
    let finger: Finger
    let state: FingerState

    var body: some View {
        VStack(spacing: 2) {
            Text(finger.rawValue.capitalized).font(.caption2)
            Image(systemName: symbol).foregroundStyle(color)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(color.opacity(0.12)))
        .help("\(finger.rawValue): \(state.rawValue)")
    }

    private var symbol: String {
        switch state {
        case .extended: return "arrow.up"
        case .curled: return "arrow.uturn.down"
        case .unknown: return "questionmark"
        }
    }

    private var color: Color {
        switch state {
        case .extended: return .green
        case .curled: return .blue
        case .unknown: return .gray
        }
    }
}
