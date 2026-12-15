import CoreGraphics
import XCTest
@testable import WalkPadControlCore

final class ShortcutParserTests: XCTestCase {
    func testModifierCombos() throws {
        let s = try ShortcutParser.parse("ctrl+opt+space")
        XCTAssertEqual(s.keyCode, 49)
        XCTAssertEqual(s.flags, [.maskControl, .maskAlternate])
        XCTAssertFalse(s.isModifierOnly)

        let d = try ShortcutParser.parse("cmd+shift+d")
        XCTAssertEqual(d.keyCode, 2)
        XCTAssertEqual(d.flags, [.maskCommand, .maskShift])
    }

    func testSingleKeys() throws {
        XCTAssertEqual(try ShortcutParser.parse("return").keyCode, 36)
        XCTAssertEqual(try ShortcutParser.parse("enter").keyCode, 36)
        XCTAssertEqual(try ShortcutParser.parse("escape").keyCode, 53)
        XCTAssertEqual(try ShortcutParser.parse("esc").keyCode, 53)
        XCTAssertEqual(try ShortcutParser.parse("tab").keyCode, 48)
        XCTAssertEqual(try ShortcutParser.parse("space").keyCode, 49)
        XCTAssertEqual(try ShortcutParser.parse("f5").keyCode, 96)
        XCTAssertEqual(try ShortcutParser.parse("up").keyCode, 126)
        XCTAssertEqual(try ShortcutParser.parse("return").flags, [])
    }

    func testAliasesWhitespaceAndCase() throws {
        let a = try ShortcutParser.parse(" Control + Option + Space ")
        let b = try ShortcutParser.parse("ctrl+alt+space")
        XCTAssertEqual(a, b)
        XCTAssertEqual(try ShortcutParser.parse("command+tab"), try ShortcutParser.parse("cmd+tab"))
    }

    func testModifierOnly() throws {
        let s = try ShortcutParser.parse("rightopt")
        XCTAssertTrue(s.isModifierOnly)
        XCTAssertEqual(s.keyCode, 61)
        XCTAssertEqual(s.flags, CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x00000040))
    }

    func testErrors() {
        XCTAssertThrowsError(try ShortcutParser.parse("")) { XCTAssertEqual($0 as? ShortcutParseError, .empty) }
        XCTAssertThrowsError(try ShortcutParser.parse("ctrl+banana")) { XCTAssertEqual($0 as? ShortcutParseError, .unknownToken("banana")) }
        XCTAssertThrowsError(try ShortcutParser.parse("a+b")) { XCTAssertEqual($0 as? ShortcutParseError, .multipleKeys("a", "b")) }
    }
}

/// Records posted events instead of sending them.
final class MockKeyPoster: KeyEventPosting {
    struct Event: Equatable {
        var keyCode: CGKeyCode
        var flags: UInt64
        var down: Bool
    }

    var isTrusted = true
    var events: [Event] = []

    func postKey(keyCode: CGKeyCode, flags: CGEventFlags, keyDown: Bool, isModifierKey: Bool) throws {
        events.append(Event(keyCode: keyCode, flags: flags.rawValue, down: keyDown))
    }

    /// Keys currently down (down without matching up).
    var stuckKeys: [CGKeyCode] {
        var down: [CGKeyCode: Int] = [:]
        for e in events { down[e.keyCode, default: 0] += e.down ? 1 : -1 }
        return down.filter { $0.value > 0 }.map(\.key)
    }
}

final class GestureRouterTests: XCTestCase {
    func makeRouter(mode: ShortcutMode, keys: String = "ctrl+opt+space") -> (GestureRouter, MockKeyPoster) {
        let poster = MockKeyPoster()
        var config = AppConfig.default
        config.gestures = [GestureBinding(gesture: .telephone, action: ActionConfig(keys: keys, mode: mode))]
        let router = GestureRouter(config: config, sender: CGEventKeySender(poster: poster, tapDelay: 0))
        return (router, poster)
    }

    let ctrlOpt = CGEventFlags([.maskControl, .maskAlternate]).rawValue

    func testTapModeTogglesDictation() {
        let (router, poster) = makeRouter(mode: .tap)
        XCTAssertEqual(router.handle(fired: .telephone), .started(.telephone))
        XCTAssertTrue(router.isDictating)
        XCTAssertEqual(poster.events, [
            .init(keyCode: 59, flags: ctrlOpt, down: true),
            .init(keyCode: 58, flags: ctrlOpt, down: true),
            .init(keyCode: 49, flags: ctrlOpt, down: true),
            .init(keyCode: 49, flags: ctrlOpt, down: false),
            .init(keyCode: 58, flags: 0, down: false),
            .init(keyCode: 59, flags: 0, down: false),
        ])
        XCTAssertEqual(router.handle(fired: .telephone), .stopped(.telephone))
        XCTAssertFalse(router.isDictating)
        XCTAssertEqual(poster.events.count, 12)
        XCTAssertTrue(poster.stuckKeys.isEmpty)
    }

    func testHoldToggleMode() {
        let (router, poster) = makeRouter(mode: .holdToggle)
        XCTAssertEqual(router.handle(fired: .telephone), .started(.telephone))
        XCTAssertEqual(poster.events, [.init(keyCode: 49, flags: ctrlOpt, down: true)])
        XCTAssertEqual(poster.stuckKeys, [49], "held until the next fire")
        XCTAssertEqual(router.handle(fired: .telephone), .stopped(.telephone))
        XCTAssertEqual(poster.events.last, .init(keyCode: 49, flags: ctrlOpt, down: false))
        XCTAssertTrue(poster.stuckKeys.isEmpty)
    }

    func testHoldToggleReleasedOnPauseAndShutdown() {
        let (router, poster) = makeRouter(mode: .holdToggle)
        router.handle(fired: .telephone)
        XCTAssertEqual(poster.stuckKeys, [49])
        router.releaseAll() // pause / quit
        XCTAssertTrue(poster.stuckKeys.isEmpty)
        XCTAssertFalse(router.isDictating)
        // Calling again is harmless (no extra key-ups).
        let count = poster.events.count
        router.releaseAll()
        XCTAssertEqual(poster.events.count, count)
        // Next fire starts cleanly again.
        XCTAssertEqual(router.handle(fired: .telephone), .started(.telephone))
    }

    func testResetDictationState() {
        let (router, poster) = makeRouter(mode: .tap)
        router.handle(fired: .telephone)
        XCTAssertTrue(router.isDictating)
        router.resetDictationState()
        XCTAssertFalse(router.isDictating)
        XCTAssertEqual(router.handle(fired: .telephone), .started(.telephone))
        XCTAssertTrue(poster.stuckKeys.isEmpty)
    }

    func testConfigReloadReleasesHeldKeys() {
        let (router, poster) = makeRouter(mode: .holdToggle)
        router.handle(fired: .telephone)
        var newConfig = router.config
        newConfig.gestures[0].action.keys = "cmd+shift+d"
        router.updateConfig(newConfig)
        XCTAssertTrue(poster.stuckKeys.isEmpty)
    }

    func testRefusesWithoutAccessibility() {
        let (router, poster) = makeRouter(mode: .tap)
        poster.isTrusted = false
        XCTAssertEqual(router.handle(fired: .telephone), .failed(.telephone, .accessibilityNotTrusted))
        XCTAssertTrue(poster.events.isEmpty)
        XCTAssertFalse(router.isDictating)
    }

    func testUnboundAndInvalidBindings() {
        let (router, poster) = makeRouter(mode: .tap)
        XCTAssertEqual(router.handle(fired: .openPalm), .unbound(.openPalm))
        XCTAssertTrue(poster.events.isEmpty)

        let (bad, _) = makeRouter(mode: .tap, keys: "ctrl+nope")
        if case .failed(.telephone, .invalidShortcut) = bad.handle(fired: .telephone) {} else { XCTFail("expected invalidShortcut") }
    }

    func testRoutingIsDataDriven() {
        let poster = MockKeyPoster()
        var config = AppConfig.default
        config.gestures = [
            GestureBinding(gesture: .fist, action: ActionConfig(keys: "escape")),
            GestureBinding(gesture: .openPalm, action: ActionConfig(keys: "return")),
        ]
        let router = GestureRouter(config: config, sender: CGEventKeySender(poster: poster, tapDelay: 0))
        router.handle(fired: .openPalm)
        router.handle(fired: .fist)
        XCTAssertEqual(poster.events.filter(\.down).map(\.keyCode), [36, 53])
        XCTAssertEqual(router.handle(fired: .telephone), .unbound(.telephone))
    }
}
