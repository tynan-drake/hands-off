# WalkPad Control

A native macOS menu-bar app that watches the camera for a deliberately held hand gesture and sends
FluidVoice's dictation shortcut, so you can toggle dictation hands-free from a walking pad.
It has no Dock icon, no Python and no third-party ML. Everything runs on-device with Apple Vision.

Hold the **telephone** sign (thumb and pinky out, other fingers curled) for 0.6 s. A ring fills on
screen, then the shortcut fires. Hold it again to stop. A swinging arm or a brief flash never
triggers it. There's a cooldown after each fire, and you have to drop the pose before it can fire
again. See [PLAN.md](PLAN.md) for the design.

## Build and run

Requirements: macOS 14+, Xcode 16 / Swift 6 toolchain (Apple Silicon).

```sh
swift build                 # compile
swift test                  # run the unit tests (no camera needed)
./scripts/build-app.sh      # package build/WalkPadControl.app (release, ad-hoc signed)
open build/WalkPadControl.app
```

Always run the packaged `.app`. It carries the `Info.plist` with `NSCameraUsageDescription`, and
macOS ties the Camera and Accessibility permissions to the app bundle. `swift run` works for poking
at the UI, but camera access and Launch at Login need the bundle.

Build script options:

| Variable | Default | Effect |
| --- | --- | --- |
| `CONFIGURATION` | `release` | `debug` for a debug build |
| `CODESIGN_IDENTITY` | `-` (ad-hoc) | Name of a signing identity in your keychain |
| `HARDENED_RUNTIME` | `0` | `1` signs with the hardened runtime and the camera entitlement |

## Configure FluidVoice

1. In FluidVoice, set the dictation shortcut to **Control-Option-Space** in toggle mode. That's
   the default in WalkPad Control's config.
2. Use a normal modifier+key combo. macOS doesn't reliably synthesize a lone `Fn`/Globe key press
   through `CGEvent`.
3. If FluidVoice uses push-to-talk (hold to speak), set `"mode": "hold-toggle"`. The first gesture
   presses the key and holds it, and the second releases it. Held keys are always released when
   you pause tracking or quit.

## Permissions

The menu bar names whichever permission is missing and has a button that opens the exact System
Settings pane.

- **Camera** (System Settings › Privacy & Security › Camera). macOS asks on first launch.
- **Accessibility** (System Settings › Privacy & Security › Accessibility). Needed to post
  keyboard events. Add or enable **WalkPadControl**. Without it, gestures are still detected, but
  the overlay shows "Accessibility permission needed" and nothing is sent.

**Pause Tracking** stops and tears down the capture session, so the green camera light goes fully
off.

### Keeping Accessibility permission across rebuilds (optional)

Ad-hoc signatures change on every build, so macOS forgets the Accessibility grant each time you
rebuild. A self-signed code-signing certificate gives the app a stable identity:

1. Open **Keychain Access** › menu **Keychain Access › Certificate Assistant › Create a Certificate…**
2. Name: `WalkPadControl Dev`, Identity Type: **Self-Signed Root**, Certificate Type: **Code Signing**. Click Create.
3. Build with it:
   ```sh
   CODESIGN_IDENTITY="WalkPadControl Dev" ./scripts/build-app.sh
   ```
4. Grant Accessibility once. Later builds signed with the same certificate keep the grant.

If permissions get into a confused state, reset them and grant them again:

```sh
tccutil reset Accessibility com.walkpadcontrol.app
tccutil reset Camera com.walkpadcontrol.app
```

## Menu bar

- **Pause / Enable Tracking**: turns the camera fully off or on.
- **Dictation: Listening / Idle**: WalkPad Control's logical state. If it gets out of sync with
  FluidVoice (say you toggled dictation by hand), use **Reset Dictation State**.
- **Open Camera Debug Window**: shows the mirrored live video with the 21 joints, the skeleton and
  the crop box, a per-finger extended/curled readout, the classified gesture and its confidence,
  the debounce state and progress, FPS and frame time, and a camera picker. **Record 30s Session**
  saves the joint data to `~/Library/Application Support/WalkPadControl/recordings/`.
- **Reload Config**, **Open Config File**, **Show Recordings in Finder**.
- **Launch at Login** (`SMAppService`; only available from the `.app`).

## Config

`~/Library/Application Support/WalkPadControl/config.json` is created with defaults on first
launch. Saving the file reloads it automatically; **Reload Config** also works. Every key except
`gestures` is optional:

```json
{
  "gestures": [
    { "gesture": "telephone", "holdMs": 600,
      "action": { "type": "shortcut", "keys": "ctrl+opt+space", "mode": "tap" } }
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

- Gestures: `telephone`, `openPalm`, `fist`. A gesture only fires if it's listed in `gestures`.
- Keys: modifiers `cmd`, `ctrl`, `opt`/`alt`, `shift`, `fn`, plus a key: letters, digits,
  `space`, `return`, `escape`, `tab`, `delete`, arrows, `f1`–`f20`, and so on.
- `requireRaisedHand` only accepts gestures while the wrist is above `raisedHandMinY`. Vision's Y
  axis runs from 0 at the bottom of the frame to 1 at the top.
- `handSelection`: `nearestCenter`, `left` or `right`.
- An optional `classifier` object tunes the finger geometry thresholds. Use the debug window's
  finger readout while you adjust them.

## Testing on the walking pad

1. `./scripts/build-app.sh && open build/WalkPadControl.app`, then grant Camera and Accessibility.
2. Open the Camera Debug Window. Stand at your normal walking distance and check that the joints
   track your hand. The yellow box is the crop region.
3. Hold the telephone sign. The ring fills and the Tink sound plays, and FluidVoice should start.
   Hold it again: Pop, and dictation stops.
4. Walk normally for 10 minutes and watch for false triggers. If one happens, raise `holdMs`, set
   `requireRaisedHand`, or tighten the `classifier` thresholds.
5. Record a 30 s session of any misbehaviour. Recordings use the same JSON format as
   `Tests/WalkPadControlTests/Fixtures/walking_fixtures.json`, so you can replay them in tests.

## Layout

```
Sources/WalkPadControlCore/   headless, testable core
  Config/    AppConfig, ConfigStore
  Vision/    HandPoseModels, JointSmoother, HandCropTracker, HandPoseDetector
  Gestures/  GestureModels, PoseClassifier (PoseClassifying + RuleBasedPoseClassifier)
  Engine/    DebounceStateMachine, GestureRouter, SessionRecorder, GesturePipeline
  Actions/   ShortcutParser, KeySender (KeyEventPosting + CGEventKeySender)
Sources/WalkPadControlApp/    menu-bar app
  App/       WalkPadControlApp, AppController, FrameProcessor, PermissionManager, LoginItemManager
  Capture/   CameraSessionManager
  Feedback/  FloatingOverlayController, SoundFeedback
  Debug/     CameraDebugWindow
Tests/WalkPadControlTests/    classifier, state machine, shortcuts/router, config, replay
```

To regenerate the synthetic replay fixture:
`WALKPAD_REGENERATE_FIXTURES=1 swift test --filter SessionReplayTests/testRegenerateFixture`
