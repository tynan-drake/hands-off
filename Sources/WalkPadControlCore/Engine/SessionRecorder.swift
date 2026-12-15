import Foundation

/// One recorded frame: the selected hand (nil when no hand was seen) at a time relative to start.
public struct RecordedFrame: Codable, Equatable, Sendable {
    public var t: TimeInterval
    public var hand: HandPoseFrame?

    public init(t: TimeInterval, hand: HandPoseFrame?) {
        self.t = t
        self.hand = hand
    }
}

/// JSON file format for 30-second joint recordings (also used by test fixtures).
public struct SessionRecording: Codable, Equatable, Sendable {
    public var version: Int
    public var createdAt: Date
    public var durationSeconds: TimeInterval
    public var targetFps: Double
    public var notes: String?
    public var frames: [RecordedFrame]

    public init(version: Int = 1, createdAt: Date = Date(), durationSeconds: TimeInterval, targetFps: Double, notes: String? = nil, frames: [RecordedFrame]) {
        self.version = version
        self.createdAt = createdAt
        self.durationSeconds = durationSeconds
        self.targetFps = targetFps
        self.notes = notes
        self.frames = frames
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public func encoded() throws -> Data { try Self.encoder.encode(self) }

    public static func decode(_ data: Data) throws -> SessionRecording { try decoder.decode(SessionRecording.self, from: data) }

    public static func load(from url: URL) throws -> SessionRecording { try decode(Data(contentsOf: url)) }
}

/// Collects frames for a fixed duration (default 30 s). Not thread-safe: drive it from one queue.
public final class SessionRecorder {
    public let duration: TimeInterval
    public let targetFps: Double
    public private(set) var isRecording = false
    public private(set) var startTime: TimeInterval?
    private var frames: [RecordedFrame] = []

    public init(duration: TimeInterval = 30, targetFps: Double = 15) {
        self.duration = duration
        self.targetFps = targetFps
    }

    public func start() {
        frames.removeAll()
        startTime = nil
        isRecording = true
    }

    public func cancel() {
        isRecording = false
        frames.removeAll()
        startTime = nil
    }

    public var elapsed: TimeInterval { frames.last?.t ?? 0 }

    public var frameCount: Int { frames.count }

    /// Appends a frame. Returns the finished recording once `duration` has elapsed, else nil.
    public func append(hand: HandPoseFrame?, timestamp: TimeInterval) -> SessionRecording? {
        guard isRecording else { return nil }
        if startTime == nil { startTime = timestamp }
        let t = timestamp - (startTime ?? timestamp)
        var h = hand
        h?.timestamp = t
        frames.append(RecordedFrame(t: t, hand: h))
        if t >= duration { return finish() }
        return nil
    }

    /// Stops and returns what was recorded so far.
    public func finish() -> SessionRecording? {
        guard isRecording else { return nil }
        isRecording = false
        let rec = SessionRecording(durationSeconds: frames.last?.t ?? 0, targetFps: targetFps, frames: frames)
        frames.removeAll()
        startTime = nil
        return rec
    }

    /// Writes to `<directory>/session-YYYYMMDD-HHmmss.json` and returns the URL.
    @discardableResult
    public static func save(_ recording: SessionRecording, to directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let url = directory.appendingPathComponent("session-\(f.string(from: recording.createdAt)).json")
        try recording.encoded().write(to: url, options: .atomic)
        return url
    }
}
