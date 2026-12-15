import Foundation

public enum ConfigStoreError: Error, LocalizedError {
    case decode(URL, Error)

    public var errorDescription: String? {
        switch self {
        case let .decode(url, error):
            return "Could not parse \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }
}

/// Loads, saves and watches `config.json`. Creates the file with defaults on first launch.
public final class ConfigStore {
    public let directory: URL
    public var configURL: URL { directory.appendingPathComponent("config.json") }
    public var recordingsURL: URL { directory.appendingPathComponent("recordings", isDirectory: true) }

    private var watchSource: DispatchSourceFileSystemObject?
    private var pendingReload: DispatchWorkItem?

    /// `~/Library/Application Support/WalkPadControl`
    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("WalkPadControl", isDirectory: true)
    }

    public init(directory: URL = ConfigStore.defaultDirectory) {
        self.directory = directory
    }

    deinit { stopWatching() }

    public static func decode(_ data: Data) throws -> AppConfig {
        try JSONDecoder().decode(AppConfig.self, from: data)
    }

    public static func encode(_ config: AppConfig) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(config)
    }

    /// Loads the config, writing defaults if the file does not exist yet.
    /// Throws `ConfigStoreError.decode` if the file exists but is invalid (the file is left untouched).
    public func load() throws -> AppConfig {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        guard fm.fileExists(atPath: configURL.path) else {
            let config = AppConfig.default
            try save(config)
            return config
        }
        let data = try Data(contentsOf: configURL)
        do {
            return try Self.decode(data)
        } catch {
            throw ConfigStoreError.decode(configURL, error)
        }
    }

    public func save(_ config: AppConfig) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.encode(config).write(to: configURL, options: .atomic)
    }

    /// Watches the config directory (editors usually replace files atomically) and calls `onChange`
    /// on the main queue, debounced.
    public func startWatching(onChange: @escaping () -> Void) {
        stopWatching()
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.pendingReload?.cancel()
            let work = DispatchWorkItem(block: onChange)
            self.pendingReload = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watchSource = source
    }

    public func stopWatching() {
        pendingReload?.cancel()
        watchSource?.cancel()
        watchSource = nil
    }
}
