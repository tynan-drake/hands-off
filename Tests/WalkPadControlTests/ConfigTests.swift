import XCTest
@testable import WalkPadControlCore

final class ConfigTests: XCTestCase {
    /// The minimal example from the spec PDF: only `gestures` + `cooldownMs`.
    let minimalJSON = """
    {
      "gestures": [
        {
          "gesture": "telephone",
          "holdMs": 600,
          "action": { "type": "shortcut", "keys": "ctrl+opt+space", "mode": "tap" }
        }
      ],
      "cooldownMs": 1500
    }
    """

    func testDecodesMinimalSpecJSON() throws {
        let config = try ConfigStore.decode(Data(minimalJSON.utf8))
        XCTAssertEqual(config.gestures.count, 1)
        XCTAssertEqual(config.gestures[0].gesture, .telephone)
        XCTAssertEqual(config.gestures[0].holdMs, 600)
        XCTAssertEqual(config.gestures[0].action, ActionConfig(type: .shortcut, keys: "ctrl+opt+space", mode: .tap))
        XCTAssertEqual(config.cooldownMs, 1500)
        // Everything else falls back to defaults.
        XCTAssertEqual(config.minMatchRatio, 0.8)
        XCTAssertEqual(config.minJointConfidence, 0.5)
        XCTAssertEqual(config.targetFps, 15)
        XCTAssertTrue(config.enableHandCrop)
        XCTAssertFalse(config.requireRaisedHand)
        XCTAssertEqual(config.handSelection, .nearestCenter)
        XCTAssertNil(config.cameraDeviceId)
        XCTAssertEqual(config.classifier, ClassifierTuning())
    }

    func testDefaults() {
        let c = AppConfig.default
        XCTAssertEqual(c.gestures.first?.gesture, .telephone)
        XCTAssertEqual(c.gestures.first?.holdMs, 600)
        XCTAssertEqual(c.gestures.first?.action.keys, "ctrl+opt+space")
        XCTAssertEqual(c.gestures.first?.action.mode, .tap)
        XCTAssertEqual(c.cooldownMs, 1500)
        XCTAssertEqual(c.minMatchRatio, 0.8)
        XCTAssertEqual(c.smoothingAlpha, 0.55)
        XCTAssertEqual(c.raisedHandMinY, 0.35)
        XCTAssertEqual(c.startSound, "Tink")
        XCTAssertEqual(c.stopSound, "Pop")
        XCTAssertTrue(c.soundEnabled)
        XCTAssertTrue(c.showLowConfidenceOverlay)
    }

    func testOptionalFieldsInsideBindings() throws {
        let json = #"{"gestures":[{"gesture":"fist","action":{"keys":"escape"}}]}"#
        let c = try ConfigStore.decode(Data(json.utf8))
        XCTAssertEqual(c.gestures[0].holdMs, 600)
        XCTAssertEqual(c.gestures[0].action.mode, .tap)
        XCTAssertEqual(c.gestures[0].action.type, .shortcut)
        XCTAssertEqual(c.cooldownMs, 1500)
    }

    func testHoldToggleModeString() throws {
        let json = #"{"gestures":[{"gesture":"telephone","action":{"keys":"rightopt","mode":"hold-toggle"}}]}"#
        XCTAssertEqual(try ConfigStore.decode(Data(json.utf8)).gestures[0].action.mode, .holdToggle)
    }

    func testInvalidJSONThrows() {
        XCTAssertThrowsError(try ConfigStore.decode(Data(#"{"gestures":[{"gesture":"wave"}]}"#.utf8)))
    }

    func testRoundTripPersistence() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("walkpad-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(directory: dir)

        // First load creates the file with defaults.
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.configURL.path))
        let first = try store.load()
        XCTAssertEqual(first, .default)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.configURL.path))

        var custom = first
        custom.cooldownMs = 2000
        custom.requireRaisedHand = true
        custom.cameraDeviceId = "abc-123"
        custom.handSelection = .right
        custom.classifier.fingerExtendedRatio = 1.2
        custom.gestures.append(GestureBinding(gesture: .fist, holdMs: 800, action: ActionConfig(keys: "cmd+shift+d", mode: .holdToggle)))
        try store.save(custom)
        XCTAssertEqual(try store.load(), custom)

        // Written JSON is human-editable and contains the documented keys.
        let text = try String(contentsOf: store.configURL, encoding: .utf8)
        XCTAssertTrue(text.contains("\"hold-toggle\""))
        XCTAssertTrue(text.contains("\"cameraDeviceId\""))
    }

    func testWrittenDefaultsIncludeNullCamera() throws {
        let text = String(decoding: try ConfigStore.encode(.default), as: UTF8.self)
        XCTAssertTrue(text.contains("\"cameraDeviceId\" : null"))
    }
}
