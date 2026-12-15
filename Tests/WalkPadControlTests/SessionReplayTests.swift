import XCTest
@testable import WalkPadControlCore

/// Replays recorded joint frames through classifier + state machine (no camera / Vision needed).
/// Recordings from the debug window's "Record 30s Session" button use the same format, so a real
/// walking session can be dropped into Fixtures/ and replayed the same way.
final class SessionReplayTests: XCTestCase {
    static let fixtureName = "walking_fixtures"

    func loadFixture() throws -> SessionRecording {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: Self.fixtureName, withExtension: "json", subdirectory: "Fixtures"),
            "fixture missing from test bundle"
        )
        return try SessionRecording.load(from: url)
    }

    func replay(_ recording: SessionRecording, config: AppConfig = .default) -> [(t: TimeInterval, gesture: GestureType)] {
        let pipeline = GesturePipeline(config: config, detector: nil)
        var fires: [(TimeInterval, GestureType)] = []
        for frame in recording.frames {
            let result = pipeline.process(hands: frame.hand.map { [$0] } ?? [], timestamp: frame.t)
            if let g = result.debounce.fired { fires.append((frame.t, g)) }
        }
        return fires
    }

    func testFixtureLoads() throws {
        let rec = try loadFixture()
        XCTAssertEqual(rec.version, 1)
        XCTAssertGreaterThan(rec.frames.count, 200)
        let withHand = rec.frames.compactMap(\.hand)
        XCTAssertFalse(withHand.isEmpty)
        XCTAssertEqual(withHand[0].joints.count, 21)
    }

    /// The fixture contains walking with swinging/bobbing hands, brief telephone flashes, two
    /// deliberate telephone holds separated by a release, and one long hold. Exactly the deliberate
    /// holds must fire — never the flashes, and the long hold only once.
    func testReplayFiresOnlyOnDeliberateHolds() throws {
        let rec = try loadFixture()
        let fires = replay(rec)
        XCTAssertEqual(fires.map(\.gesture), [.telephone, .telephone, .telephone], "fires: \(fires)")
        let windows = FixtureGenerator.deliberateHoldWindows
        XCTAssertEqual(fires.count, windows.count)
        for (fire, window) in zip(fires, windows) {
            XCTAssertTrue(window.contains(fire.t), "fire at \(fire.t) outside \(window); all fires: \(fires.map(\.t))")
        }
    }

    func testReplayWithRaisedHandRequirementSuppressesLowHands() throws {
        let rec = try loadFixture()
        var config = AppConfig.default
        config.requireRaisedHand = true
        config.raisedHandMinY = 0.9 // nothing in the fixture is that high
        XCTAssertTrue(replay(rec, config: config).isEmpty)
    }

    func testRecorderRoundTrip() throws {
        let recorder = SessionRecorder(duration: 1, targetFps: 15)
        recorder.start()
        var finished: SessionRecording?
        var i = 0
        while finished == nil, i < 100 {
            let hand = i % 5 == 0 ? nil : HandFixtures.frame(.telephone, timestamp: 100 + Double(i) / 15)
            finished = recorder.append(hand: hand, timestamp: 100 + Double(i) / 15)
            i += 1
        }
        let rec = try XCTUnwrap(finished)
        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(rec.frames.first?.t, 0)
        XCTAssertGreaterThanOrEqual(rec.durationSeconds, 1)
        XCTAssertNil(rec.frames[0].hand)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("walkpad-rec-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try SessionRecorder.save(rec, to: dir)
        XCTAssertTrue(url.lastPathComponent.hasPrefix("session-"))
        let loaded = try SessionRecording.load(from: url)
        XCTAssertEqual(loaded.frames.count, rec.frames.count)
        XCTAssertEqual(loaded.frames[1].hand?.joints[.wrist], rec.frames[1].hand?.joints[.wrist])
    }

    /// Regenerates Fixtures/walking_fixtures.json. Run with:
    ///   WALKPAD_REGENERATE_FIXTURES=1 swift test --filter SessionReplayTests/testRegenerateFixture
    func testRegenerateFixture() throws {
        guard ProcessInfo.processInfo.environment["WALKPAD_REGENERATE_FIXTURES"] == "1" else {
            throw XCTSkip("Set WALKPAD_REGENERATE_FIXTURES=1 to regenerate the fixture")
        }
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(Self.fixtureName).json")
        try FixtureGenerator.walkingSession().encoded().write(to: url, options: .atomic)
    }
}

/// Deterministic synthetic walking session (15 fps).
enum FixtureGenerator {
    static let fps = 15.0

    /// Segments: (duration seconds, pose or nil for no hand, deliberate?)
    static let script: [(Double, HandFixtures.Pose?, String)] = [
        (3.0, .relaxed, "walking, hands swinging"),
        (0.13, .telephone, "flash"),
        (1.0, .relaxed, "walking"),
        (0.2, .telephone, "flash"),
        (0.6, nil, "hand out of frame"),
        (0.13, .telephone, "flash"),
        (1.5, .openPalm, "wave / open palm (unbound)"),
        (1.0, .fist, "fist (unbound)"),
        (1.2, .telephone, "DELIBERATE 1"),
        (2.0, .relaxed, "release"),
        (1.0, .telephone, "DELIBERATE 2"),
        (1.0, nil, "hand down"),
        (1.5, .relaxed, "walking"),
        (5.0, .telephone, "DELIBERATE 3 (long hold, must fire once)"),
        (2.0, .relaxed, "walking"),
    ]

    /// Expected fire windows: never before the 600 ms hold, and within ~0.4 s of smoothing/transition lag after it.
    static var deliberateHoldWindows: [ClosedRange<Double>] {
        var t = 0.0
        var out: [ClosedRange<Double>] = []
        for (dur, _, label) in script {
            if label.hasPrefix("DELIBERATE") { out.append((t + 0.6 - 1e-6)...(t + 1.0)) }
            t += framesFor(dur) * (1 / fps)
        }
        return out
    }

    static func framesFor(_ dur: Double) -> Double { (dur * fps).rounded() }

    static func walkingSession() -> SessionRecording {
        var rng = SeededRandom(seed: 2024)
        var frames: [RecordedFrame] = []
        var i = 0
        for (dur, pose, _) in script {
            for _ in 0..<Int(framesFor(dur)) {
                let t = Double(i) / fps
                // Walking bob (~1.8 Hz step) + lateral sway + arm swing for relaxed hands.
                let bob = 0.025 * sin(2 * .pi * 1.8 * t)
                let sway = 0.02 * sin(2 * .pi * 0.9 * t)
                let swinging = pose.map { $0.index == .unknown } ?? false
                let swing = swinging ? 0.12 * sin(2 * .pi * 0.9 * t) : 0
                var hand: HandPoseFrame?
                if let pose {
                    let placement = HandFixtures.Placement(
                        wristX: 0.52 + sway + swing * 0.3,
                        wristY: 0.42 + bob + swing,
                        scale: 0.09 + 0.005 * sin(2 * .pi * 0.3 * t), // 1–1.5 m, slight distance drift
                        rotation: swinging ? 0.5 * sin(2 * .pi * 0.9 * t) : 0.08 * sin(2 * .pi * 0.5 * t)
                    )
                    var f = HandFixtures.frame(pose, placement: placement, timestamp: t, confidence: 0.85, jitter: 0.015, rng: &rng)
                    // Occasional dim frames with a couple of low-confidence joints.
                    if rng.uniform() < 0.05 {
                        f.joints[.ringTip]?.confidence = 0.3
                        f.joints[.thumbIP]?.confidence = 0.35
                    }
                    f.joints = f.joints.mapValues { JointPoint(x: round4($0.x), y: round4($0.y), confidence: round4($0.confidence)) }
                    f.timestamp = round4(t)
                    hand = f
                }
                frames.append(RecordedFrame(t: round4(t), hand: hand))
                i += 1
            }
        }
        return SessionRecording(
            createdAt: Date(timeIntervalSince1970: 1_765_000_000),
            durationSeconds: round4(Double(i - 1) / fps),
            targetFps: fps,
            notes: "Synthetic walking-pad session: swinging/bobbing hands, telephone flashes, unbound poses, 3 deliberate telephone holds.",
            frames: frames
        )
    }

    static func round4(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }
}
