import AppKit
import SwiftUI

/// What the HUD shows. Priority is decided by `AppController`.
enum OverlayMode: Equatable {
    case hidden
    case arming(gestureName: String, progress: Double)
    case listening
    case stopped
    case cantSeeHand
    case message(String)
}

final class OverlayModel: ObservableObject {
    @Published var mode: OverlayMode = .hidden
    @Published var dimmed = false
}

/// Stage 6. Non-activating, click-through floating panel visible on all Spaces and over full-screen apps.
/// It never becomes key or main, so it never steals focus from the app being dictated into.
final class FloatingOverlayController {
    private let model = OverlayModel()
    private let panel: NSPanel
    private var hideWork: DispatchWorkItem?
    private var dimWork: DispatchWorkItem?

    init() {
        let size = NSSize(width: 240, height: 96)
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: OverlayView(model: model))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
    }

    var mode: OverlayMode { model.mode }

    func show(_ mode: OverlayMode) {
        guard mode != model.mode else { return }
        hideWork?.cancel()
        dimWork?.cancel()
        model.dimmed = false
        model.mode = mode
        switch mode {
        case .hidden:
            panel.orderOut(nil)
            return
        case .stopped, .message:
            // Brief confirmation, then fade away.
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.model.mode == mode else { return }
                self.show(.hidden)
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
        case .listening:
            // Stay visible while dictating, but dim after a few seconds so it isn't distracting.
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.model.mode == .listening else { return }
                withAnimation(.easeOut(duration: 0.6)) { self.model.dimmed = true }
            }
            dimWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
        default:
            break
        }
        position()
        panel.orderFrontRegardless()
    }

    /// Updates arming progress without resetting timers.
    func updateArming(gestureName: String, progress: Double) {
        if case .arming = model.mode {
            model.mode = .arming(gestureName: gestureName, progress: progress)
        } else {
            show(.arming(gestureName: gestureName, progress: progress))
        }
    }

    private func position() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let frame = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 16))
    }
}

struct OverlayView: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        ZStack {
            switch model.mode {
            case .hidden:
                EmptyView()
            case let .arming(name, progress):
                HStack(spacing: 12) {
                    ZStack {
                        Circle().stroke(Color.white.opacity(0.2), lineWidth: 5)
                        Circle()
                            .trim(from: 0, to: progress)
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 0.08), value: progress)
                    }
                    .frame(width: 34, height: 34)
                    Text(name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .pill()
            case .listening:
                HStack(spacing: 8) {
                    Circle().fill(Color.red).frame(width: 10, height: 10)
                    Text("Listening")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .pill()
                .opacity(model.dimmed ? 0.45 : 1)
            case .stopped:
                HStack(spacing: 8) {
                    Image(systemName: "stop.circle.fill").foregroundStyle(.white.opacity(0.85))
                    Text("Stopped")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .pill()
                .transition(.opacity)
            case .cantSeeHand:
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.slash")
                    Text("Can't see hand")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.75))
                .pill(opacity: 0.45)
            case let .message(text):
                Text(text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .pill()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension View {
    func pill(opacity: Double = 0.72) -> some View {
        padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Capsule().fill(Color.black.opacity(opacity)))
    }
}
