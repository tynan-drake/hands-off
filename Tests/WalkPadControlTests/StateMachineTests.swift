import XCTest
@testable import WalkPadControlCore

final class StateMachineTests: XCTestCase {
    let dt = 1.0 / 15.0 // 15 fps

    func makeMachine() -> DebounceStateMachine {
        DebounceStateMachine(config: AppConfig.default) // telephone 600 ms, 80 %, 1500 ms cooldown
    }

    /// Feeds a sequence of gestures at 15 fps starting at `start`; returns fire timestamps.
    @discardableResult
    func feed(_ sm: inout DebounceStateMachine, _ gestures: [GestureType], start: TimeInterval = 0, outputs: inout [DebounceStateMachine.Output]) -> [TimeInterval] {
        var fires: [TimeInterval] = []
        for (i, g) in gestures.enumerated() {
            let t = start + Double(i) * dt
            let out = sm.process(gesture: g, timestamp: t)
            outputs.append(out)
            if out.fired != nil { fires.append(t) }
        }
        return fires
    }

    @discardableResult
    func feed(_ sm: inout DebounceStateMachine, _ gestures: [GestureType], start: TimeInterval = 0) -> [TimeInterval] {
        var outs: [DebounceStateMachine.Output] = []
        return feed(&sm, gestures, start: start, outputs: &outs)
    }

    func repeated(_ g: GestureType, seconds: Double) -> [GestureType] {
        Array(repeating: g, count: Int((seconds * 15).rounded()))
    }

    func testSwingingHandFlashesNeverFire() {
        var sm = makeMachine()
        // Arm swings: the pose classifier sees "telephone" for 1–3 frames at a time.
        var seq: [GestureType] = []
        for i in 0..<60 {
            seq += Array(repeating: .telephone, count: 1 + i % 3)
            seq += Array(repeating: .none, count: 3 + i % 4)
        }
        XCTAssertTrue(feed(&sm, seq).isEmpty)
    }

    func testAlternatingFlickerNeverFires() {
        var sm = makeMachine()
        // 50 % match, never 3 misses in a row: still far below 80 %.
        let seq = (0..<300).map { $0 % 2 == 0 ? GestureType.telephone : .none }
        XCTAssertTrue(feed(&sm, seq).isEmpty)
    }

    func testHeldPoseFiresOnceAfterHold() {
        var sm = makeMachine()
        var outs: [DebounceStateMachine.Output] = []
        let fires = feed(&sm, repeated(.telephone, seconds: 1.0), outputs: &outs)
        XCTAssertEqual(fires.count, 1)
        XCTAssertEqual(fires[0], 0.6, accuracy: dt / 2, "fires when holdMs elapses")
        // Sequence of states: candidate -> armed -> fired -> cooldown.
        XCTAssertEqual(outs.first?.state.name, "candidate")
        XCTAssertTrue(outs.contains { $0.state.name == "armed" })
        XCTAssertTrue(outs.contains { $0.state.name == "fired" })
        XCTAssertEqual(outs.last?.state.name, "cooldown")
        // Progress rises monotonically before firing.
        let progress = outs.prefix { $0.fired == nil }.map(\.state.progress)
        XCTAssertEqual(progress, progress.sorted())
    }

    func testHoldWithAtLeast80PercentMatchFires() {
        var sm = makeMachine()
        // 9 of every 10 frames match (90 %), single-frame dropouts.
        let seq = (0..<20).map { $0 % 10 == 4 ? GestureType.none : .telephone }
        XCTAssertEqual(feed(&sm, seq).count, 1)
    }

    func testNoisyFramesBelow80PercentDoNotFire() {
        var sm = makeMachine()
        // 60 % match, never 3 consecutive misses, sustained for 5 s.
        let pattern: [GestureType] = [.telephone, .telephone, .none, .telephone, .none, .telephone, .telephone, .none, .telephone, .none]
        let seq = Array((0..<8).map { _ in pattern }.joined())
        XCTAssertTrue(feed(&sm, seq).isEmpty)
    }

    func testShortHoldDoesNotFire() {
        var sm = makeMachine()
        let seq = repeated(.telephone, seconds: 0.45) + repeated(.none, seconds: 1)
        XCTAssertTrue(feed(&sm, seq).isEmpty)
    }

    func testCooldownBlocksRefire() {
        var sm = makeMachine()
        // Hold, release briefly, hold again inside the 1.5 s cooldown.
        let seq = repeated(.telephone, seconds: 0.7) + repeated(.none, seconds: 0.3) + repeated(.telephone, seconds: 0.7)
        let fires = feed(&sm, seq)
        XCTAssertEqual(fires.count, 1)
    }

    func testContinuousHoldPastCooldownDoesNotRefireUntilRelease() {
        var sm = makeMachine()
        // Keep holding for 6 s (4x the cooldown).
        var fires = feed(&sm, repeated(.telephone, seconds: 6))
        XCTAssertEqual(fires.count, 1)
        guard case let .cooldown(g, _, released) = sm.state else { return XCTFail("expected cooldown, got \(sm.state)") }
        XCTAssertEqual(g, .telephone)
        XCTAssertFalse(released)

        // Two non-matching frames are not a release (needs 3).
        fires = feed(&sm, [.none, .none] + repeated(.telephone, seconds: 1.5), start: 6)
        XCTAssertTrue(fires.isEmpty)
    }

    func testSecondHoldAfterReleaseFiresCleanly() {
        var sm = makeMachine()
        var fires = feed(&sm, repeated(.telephone, seconds: 1))
        XCTAssertEqual(fires.count, 1)
        // Release well past cooldown, then hold again.
        fires = feed(&sm, repeated(.none, seconds: 1.5), start: 1)
        XCTAssertTrue(fires.isEmpty)
        XCTAssertEqual(sm.state, .idle)
        fires = feed(&sm, repeated(.telephone, seconds: 1), start: 2.5)
        XCTAssertEqual(fires.count, 1)
        XCTAssertEqual(fires[0], 3.1, accuracy: dt / 2)
    }

    func testReleaseDuringCooldownThenHoldAfterCooldownFires() {
        var sm = makeMachine()
        feed(&sm, repeated(.telephone, seconds: 0.7)) // fires at 0.6
        // Release early (inside cooldown), keep released until cooldown ends, then hold.
        feed(&sm, repeated(.none, seconds: 1.6), start: 0.7)
        let fires = feed(&sm, repeated(.telephone, seconds: 0.8), start: 2.3)
        XCTAssertEqual(fires.count, 1)
    }

    func testUnboundGesturesNeverArm() {
        var sm = makeMachine()
        XCTAssertTrue(feed(&sm, repeated(.openPalm, seconds: 3) + repeated(.fist, seconds: 3)).isEmpty)
        XCTAssertEqual(sm.state, .idle)
    }

    func testFrameGapResetsCandidate() {
        var sm = makeMachine()
        // 0.4 s of holding, a 1 s camera stall, then 0.3 s: total "hold" never continuous for 600 ms.
        var fires = feed(&sm, repeated(.telephone, seconds: 0.4))
        fires += feed(&sm, repeated(.telephone, seconds: 0.3), start: 1.4)
        XCTAssertTrue(fires.isEmpty)
    }

    func testPerGestureHoldAndConfigValues() {
        var config = AppConfig.default
        config.gestures = [GestureBinding(gesture: .fist, holdMs: 1000, action: ActionConfig(keys: "return"))]
        config.cooldownMs = 500
        var sm = DebounceStateMachine(config: config)
        XCTAssertEqual(sm.settings.holdSeconds[.fist], 1.0)
        XCTAssertNil(sm.settings.holdSeconds[.telephone])
        let fires = feed(&sm, repeated(.fist, seconds: 1.5))
        XCTAssertEqual(fires.count, 1)
        XCTAssertEqual(fires[0], 1.0, accuracy: dt / 2)
    }

    func testLowConfidenceIndicator() {
        var sm = makeMachine()
        var last: DebounceStateMachine.Output?
        for i in 0..<4 { last = sm.process(gesture: .none, timestamp: Double(i) * dt, isLowConfidence: true) }
        XCTAssertEqual(last?.showLowConfidence, false)
        last = sm.process(gesture: .none, timestamp: 4 * dt, isLowConfidence: true)
        XCTAssertEqual(last?.showLowConfidence, true)
        last = sm.process(gesture: .none, timestamp: 5 * dt, isLowConfidence: false)
        XCTAssertEqual(last?.showLowConfidence, false)
    }

    func testDeterministic() {
        var rng = SeededRandom(seed: 7)
        let seq: [GestureType] = (0..<600).map { _ in rng.uniform() < 0.7 ? .telephone : .none }
        var a = makeMachine(), b = makeMachine()
        XCTAssertEqual(feed(&a, seq), feed(&b, seq))
    }
}
