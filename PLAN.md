# WalkPad Control — Engineering & Implementation Plan

> Derived from `Hands-free Mac: gesture and voice control plan.pdf` and tailored to this machine (`Mac16,8` Apple Silicon, macOS 15.7.7, Xcode 16.2, Swift 6.0.3).

## 1. Goal & Design Principles

Build **WalkPad Control**, a native Swift macOS menu-bar app (no Dock icon, no Python, no third-party ML) that watches the camera for an intentional hand gesture and sends FluidVoice's dictation shortcut via `CGEvent`, so dictation can be toggled hands-free from a walking pad.

**Core design rule:** *False triggers are worse than missed triggers.* Every gesture must be intentionally held across a configurable time window and frame-match ratio, followed by a cooldown and pose-release gate.

**Environment facts (detected on this Mac):**
- Hardware: `Mac16,8` (Apple Silicon `arm64`), built-in `MacBook Pro Camera`
- OS / Toolchain: macOS 15.7.7, Swift 6.0.3, Xcode 16.2 (`xcodegen` not installed)
- Code signing: No developer signing identity currently installed in Keychain (support ad-hoc signing out of the box + document local self-signed cert setup so Accessibility permissions persist across rebuilds)

---

## 2. Project Structure & Packaging

Use a **Swift Package Manager (`Package.swift`)** project targeting **macOS 14.0+** (`arm64`) with a clean library/app split so all core logic is fast-tested via `swift test` without a camera, plus a build script (`scripts/build-app.sh`) that produces an unsandboxed `WalkPadControl.app` bundle (with `Info.plist`, `LSUIElement = true`, `NSCameraUsageDescription`) so permissions and `SMAppService` work properly.

```text
hands-off/
  PLAN.md
  README.md
  Package.swift
  Resources/
    Info.plist
  scripts/
    build-app.sh             # Builds release/debug .app bundle + signs (ad-hoc or CODESIGN_IDENTITY)
  Sources/
    WalkPadControlCore/      # Headless, camera-free, unit-testable core library
      Config/
        AppConfig.swift      # Codable config schema + defaults + minimal-JSON compatibility
        ConfigStore.swift    # Load/save/watch ~/Library/Application Support/WalkPadControl/config.json
      Vision/
        HandPoseModels.swift # HandPoseFrame, JointName (21 joints), JointPoint, HandChirality
        JointSmoother.swift  # Per-joint EMA smoothing with reset on hand loss
        HandCropTracker.swift# ROI crop & enlarge tracking for 1–1.5 m distance + full-frame fallback
        HandPoseDetector.swift # VNDetectHumanHandPoseRequest wrapper (up to 2 hands + crop)
      Gestures/
        GestureModels.swift  # GestureType, Finger, FingerState, GestureClassification
        PoseClassifier.swift # PoseClassifying protocol + RuleBasedPoseClassifier (wrist-relative)
      Engine/
        DebounceStateMachine.swift # Pure deterministic state machine (idle/candidate/armed/fired/cooldown)
        GestureRouter.swift  # Maps fired gestures -> configured actions + dictation toggle tracking
        SessionRecorder.swift# 30s JSON joint-frame recording & replay format
      Actions/
        ShortcutParser.swift # Parses "ctrl+opt+space", etc. -> CGKeyCode + CGEventFlags
        KeySender.swift      # KeyEventPosting protocol + CGEventKeySender (tap & hold-toggle)
    WalkPadControlApp/       # macOS SwiftUI + AppKit menu bar application executable
      App/
        WalkPadControlApp.swift   # @main MenuBarExtra (LSUIElement, no Dock icon)
        AppController.swift       # Wires pipeline stages, manages tracking & dictation state
        PermissionManager.swift   # Camera + AXIsProcessTrusted checks & System Settings deep links
        LoginItemManager.swift    # SMAppService.mainApp wrapper with graceful bundle-check fallback
      Capture/
        CameraSessionManager.swift# AVCaptureSession 640x480 @ ~15 fps, camera selection, full teardown on pause
      Feedback/
        FloatingOverlayController.swift # Non-activating NSPanel + SwiftUI HUD (ring, Listening, dim-light)
        SoundFeedback.swift       # System NSSound feedback (distinct start vs stop sounds)
      Debug/
        CameraDebugWindow.swift   # Live camera preview + 21 joints + crop box + finger readout + 30s recorder
  Tests/
    WalkPadControlTests/
      ClassifierTests.swift
      StateMachineTests.swift
      ShortcutParserTests.swift
      ConfigTests.swift
      SessionReplayTests.swift
      Fixtures/
        walking_fixtures.json
```

---

## 3. Pipeline Architecture (6 Decoupled Stages)

Every stage is an independent type communicating via immutable `Sendable` structs so Phases 2–5 (more gestures/actions, modifier poses, personal k-NN training, voice commands, cursor control, AirPods stem press) plug in without rewriting the core:

```text
[1. Camera Capture] -> [2. Vision Hand Pose] -> [3. Gesture Classifier]
        -> [4. Debounce State Machine] -> [5. Action Router / Key Sender] -> [6. Feedback]
```

### Stage 1: Camera Capture (`CameraSessionManager`)
- `AVCaptureSession` configured for `640x480` (`.vga640x480`, fallback `.medium`).
- Frame rate capped to `config.targetFps` (default `15` fps) via device frame duration when supported AND timestamp throttling in the video output delegate (ensures CPU stays well below 15% even on webcams that ignore frame duration).
- Supports selecting default built-in camera or a specific camera `uniqueID` from config, and lists available cameras in the debug view.
- **Pause guarantee:** Pausing calls `session.stopRunning()` and tears down active capture so the macOS green camera light turns completely OFF.

### Stage 2: Vision Hand Pose (`HandPoseDetector`, `HandCropTracker`, `JointSmoother`)
- Uses `VNDetectHumanHandPoseRequest` with `maximumHandCount = 2`.
- **Two-hand disambiguation** (`config.handSelection`):
  - `"nearestCenter"` (default): pick the hand whose wrist is closest to `(0.5, 0.5)`.
  - `"left"` / `"right"`: prefer matching `observation.chirality`.
- **Small-hand crop & enlarge** (for 1–1.5 m walking-pad distance, toggleable via `config.enableHandCrop`):
  - Once a hand is found, compute a padded normalized bounding box (~2.4x hand extent, minimum side `0.32`, clamped to `[0, 1]`).
  - On the next frame, crop the `CIImage` to that ROI and render/upscale to `384x384` before running `VNDetectHumanHandPoseRequest`, then map the 21 normalized joint points back into full-frame normalized coordinates.
  - On miss (after 2 consecutive cropped misses) or periodically, automatically fall back to full-frame detection.
- **Joint filtering & smoothing:**
  - Joints below `config.minJointConfidence` (default `0.5`) are marked low-confidence and ignored by geometry checks.
  - `JointSmoother` applies per-joint EMA (`config.smoothingAlpha`, default `0.55`) while a hand stays tracked, resetting when the hand disappears.

### Stage 3: Gesture Classifier (`PoseClassifying` / `RuleBasedPoseClassifier`)
- Pure function of `HandPoseFrame` + `AppConfig` (no Vision or camera types required, directly testable with JSON fixtures).
- **Wrist-relative, scale-normalized geometry** (immune to body bobbing and distance changes):
  - Hand scale = distance(`wrist`, `middleMCP`) (fallback to mean distance from `wrist` to any confident MCP).
  - **Index, Middle, Ring, Pinky:** Extended if tip-to-wrist distance exceeds PIP-to-wrist distance by a configurable ratio (default `1.15`) AND the finger is sufficiently straight (dot product of normalized `MCP->PIP` and `PIP->TIP` above threshold); curled if tip is closer to wrist/MCP or bent sharply.
  - **Thumb:** Evaluated via lateral distance (`thumbTip` to `indexMCP` and `pinkyMCP`, normalized by hand scale) and thumb IP straightness, since thumb extension is orthogonal to the four fingers.
  - Produces per-finger `FingerState` (`.extended`, `.curled`, `.unknown`) for the live debug readout.
- **Optional raised-hand filter:** If `config.requireRaisedHand == true`, require `wrist.y >= config.raisedHandMinY` (Vision normalized Y: `0` bottom, `1` top) to prevent accidental mid-sentence fires while arms are low.
- **Phase 1 gestures:**
  - `telephone`: thumb extended + pinky extended; index, middle, ring curled (primary default trigger).
  - `openPalm`: all 5 fingers extended (detected and logged).
  - `fist`: all 5 fingers curled (detected and logged).
  - `none`: anything else or insufficient joint confidence.

### Stage 4: Debounce State Machine (`DebounceStateMachine`)
- Pure deterministic state machine driven by explicit `timestamp: TimeInterval` (zero wall-clock calls inside the core logic).
- **States:**
  1. `.idle`
  2. `.candidate(gesture, startedAt, progress)` — gesture seen, building evidence before showing UI.
  3. `.armed(gesture, startedAt, progress)` — gesture held past arm-display threshold (e.g., 15% of `holdMs`), driving the filling ring on the overlay.
  4. `.fired(gesture, firedAt)` — emitted once when `elapsed >= holdMs` AND matching frames within the hold window >= `minMatchRatio` (default `0.80`). Immediately enters `.cooldown`.
  5. `.cooldown(gesture, until, released)` — suppresses all triggers until BOTH:
     - `timestamp >= until` (`cooldownMs`, default `1500` ms), AND
     - the hand has left the fired gesture (at least `releaseFramesRequired`, default `3` consecutive non-matching frames).
- Tracks low-confidence hand observations so the overlay can optionally show a `"Can't see hand"` indicator in dim lighting.

### Stage 5: Action Router & Key Sender (`GestureRouter`, `ShortcutParser`, `CGEventKeySender`)
- Routes fired gestures purely from `config.gestures` (never hardcoded).
- `ShortcutParser` parses strings such as `"ctrl+opt+space"`, `"cmd+shift+d"`, `"return"`, `"escape"`, `"tab"` into `(CGKeyCode, CGEventFlags)`.
- `CGEventKeySender`:
  - Checks `AXIsProcessTrusted()` before posting; if missing, refuses gracefully and surfaces the Accessibility permission alert.
  - **`tap` mode** (FluidVoice toggle mode): posts key-down with modifiers, short delay (~15 ms), then key-up. Toggles logical `isListening` state for UI/sound differentiation.
  - **`hold-toggle` mode** (push-to-talk shortcuts): first fire posts key-down (`isListening = true`), second fire posts key-up (`isListening = false`). Automatically sends key-up on pause or app termination so keys are never left stuck.
  - Note: Normal modifier+key combos (e.g., `ctrl+opt+space`) are recommended over lone `Fn` keys, which macOS does not reliably synthesize via `CGEvent`.

### Stage 6: Feedback (`FloatingOverlayController`, `SoundFeedback`)
- **Overlay:** Non-activating floating `NSPanel` (`ignoresMouseEvents = true`, `.nonactivatingPanel`, `.floating`, visible across all Spaces and full-screen apps). Never steals focus from the active app.
  - Idle: hidden.
  - Arming: smooth circular progress ring filling toward 100% + gesture name.
  - Listening (started): clean pill badge showing `"Listening"` (stays subtly visible or auto-dims cleanly while dictation is active; can also be reset from menu bar).
  - Stopped: brief `"Stopped"` confirmation fade-out.
  - Dim light / low confidence (when `showLowConfidenceOverlay` is enabled): subtle `"Can't see hand"` message when a hand is partially seen below confidence threshold.
- **Sounds:** Distinct system `NSSound` effects on start (default `"Tink"`) and stop (default `"Pop"`), configurable in JSON and muteable via `soundEnabled`.

---

## 4. Configuration Schema

Stored at `~/Library/Application Support/WalkPadControl/config.json` (auto-created on first launch). All extra tuning keys are optional on decode so even the minimal JSON from the spec loads cleanly:

```json
{
  "gestures": [
    {
      "gesture": "telephone",
      "holdMs": 600,
      "action": {
        "type": "shortcut",
        "keys": "ctrl+opt+space",
        "mode": "tap"
      }
    }
  ],
  "cooldownMs": 1500,
  "minMatchRatio": 0.8,
  "minJointConfidence": 0.5,
  "smoothingAlpha": 0.55,
  "enableHandCrop": true,
  "requireRaisedHand": false,
  "raisedHandMinY": 0.35,
  "handSelection": "nearestCenter",
  "cameraDeviceId": null,
  "targetFps": 15,
  "soundEnabled": true,
  "startSound": "Tink",
  "stopSound": "Pop",
  "showLowConfidenceOverlay": true
}
```

---

## 5. Phase 1 Build Steps (Initial Prototype Scope)

The initial prototype implements all 7 steps of Phase 1 plus the test suite and debug tooling:

1. **Project scaffold & Camera Spike:** Package + `.app` bundle builder, menu-bar app with no Dock icon, `CameraSessionManager`, `HandPoseDetector`, and `CameraDebugWindow` showing live mirrored camera video, 21 drawn hand joints + skeleton lines, ROI crop box, and live per-finger extended/curled readout.
2. **Gesture Classifier:** `RuleBasedPoseClassifier` detecting `telephone`, `openPalm`, and `fist` using wrist-relative normalized geometry, with confidence logging and optional raised-hand gate.
3. **Debounce State Machine:** `DebounceStateMachine` enforcing `holdMs` (600 ms default), `minMatchRatio` (80%), `cooldownMs` (1500 ms), and pose-release before re-arming.
4. **Key Sender & Config:** JSON `ConfigStore`, `ShortcutParser`, and `CGEventKeySender` supporting both `tap` and `hold-toggle` modes, with safe stuck-key cleanup on pause/quit.
5. **Feedback:** Non-activating floating `NSPanel` overlay (arming progress ring, `"Listening"` indicator, `"Can't see hand"` low-confidence state) + distinct start/stop system sounds.
6. **Menu Bar & Permissions:** Enable/Pause tracking (full camera off -> green light off), Show Camera Preview, Reload/Open Config, Reset Dictation State, Launch at Login (`SMAppService`), Quit, and explicit Camera + Accessibility permission diagnostics with one-click System Settings links.
7. **Testing & Session Recorder:**
   - `"Record 30s Session"` button in the debug window saving timestamped 21-joint JSON frames to `~/Library/Application Support/WalkPadControl/recordings/`.
   - Unit tests for classifier, state machine, shortcut parser, config defaults/round-trip, and recorded-session replay (`swift test`).

---

## 6. Roadmap After Phase 1 (Architectural Hooks Reserved)

Do **not** implement Phases 2–5 yet, but preserve clean boundaries so each plugs in directly:
- **Phase 2 (More gestures & actions):** Extend `ActionConfig` (`media`, `scroll`, `macosShortcut`, `Return`/`Escape`/`Tab`/`Cmd+Tab`/Mission Control) and add modifier-pose chaining in `GestureRouter`.
- **Phase 3 (Personal gesture training):** Add a `NearestNeighborPoseClassifier` conforming to `PoseClassifying` using wrist-normalized 20-sample recordings from `SessionRecorder`.
- **Phase 4 (Voice commands):** Add an on-device `SFSpeechRecognizer` listener triggered by an arming gesture (or trigger FluidVoice Command Mode).
- **Phase 5 (Hand cursor — stretch):** Consume `HandPoseFrame` stream directly for pointer movement/pinch/scroll.
- **Extra input (AirPods stem press):** Feed remote/media button events as an alternate input source into `GestureRouter`.

---

## 7. Verification & Acceptance Checklist

- [ ] `swift build` and `swift test` pass cleanly with zero errors.
- [ ] `scripts/build-app.sh` produces a launchable `build/WalkPadControl.app` with `LSUIElement = true` and `NSCameraUsageDescription`.
- [ ] Unit tests prove: swinging hand never fires; 600 ms hold at >= 80% frames fires once; < 80% match ratio does not fire; cooldown + release gate prevents double-firing; wrist-relative classifier is invariant to hand position & scale.
- [ ] Manual walking-pad test (by user): telephone gesture held 0.6 s toggles FluidVoice reliably (~19/20); 10 min normal walking produces zero false triggers; pausing turns off the green camera light; CPU stays under ~15%; missing Camera or Accessibility permission clearly names which one and opens the right System Settings pane.
