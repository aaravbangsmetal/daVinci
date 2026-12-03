import Foundation

/// The last good configuration plus the most recent rejection. Applying a
/// broken edit only records the error; the values stay exactly as they were.
public struct ConfigState: Sendable {
    public private(set) var config: AppConfig
    public private(set) var lastError: ConfigError?

    public init() {
        config = .default
        lastError = nil
    }

    /// Returns true when the visible configuration changed. `nil` data means
    /// the file is gone, which restores the defaults without an error.
    @discardableResult
    public mutating func apply(_ data: Data?) -> Bool {
        do {
            let next = try ConfigLoader.parse(data ?? Data())
            let changed = next != config
            config = next
            lastError = nil
            return changed
        } catch let error as ConfigError {
            lastError = error
            return false
        } catch {
            lastError = ConfigError(line: 1, reason: "could not parse the file")
            return false
        }
    }

    public mutating func record(_ error: ConfigError) {
        lastError = error
    }
}

/// Owns the app preference file, its live reload and the last good values.
/// Reads and writes run off the main thread; only the finished result touches
/// the main actor.
@MainActor
public final class ConfigStore {
    public private(set) var state = ConfigState()
    public var onChange: ((AppConfig) -> Void)?
    public var onError: ((ConfigError?) -> Void)?

    public var config: AppConfig { state.config }
    public var lastError: ConfigError? { state.lastError }
    public var fileURL: URL { url }

    private let url: URL
    private let queue = DispatchQueue(label: "davinci.config.load")
    private let watcher: ConfigWatcher
    private var started = false

    public init(url: URL) {
        self.url = url
        self.watcher = ConfigWatcher(url: url)
    }

    public func start() {
        guard !started else { return }
        started = true
        load(createIfMissing: true)
        watcher.onEvent = { [weak self] in
            Task { @MainActor [weak self] in
                self?.load(createIfMissing: false)
            }
        }
        watcher.start()
    }

    public func stop() {
        started = false
        watcher.stop()
    }

    /// Reload immediately. The watcher calls this after a debounce; tests use
    /// it to check retention without depending on an editor's write pattern.
    public func reload() {
        load(createIfMissing: false)
    }

    private func load(createIfMissing: Bool) {
        let url = self.url
        queue.async { [weak self] in
            let result = ConfigFile.read(at: url, createIfMissing: createIfMissing)
            DispatchQueue.main.async { [weak self] in
                self?.finish(result)
            }
        }
    }

    private func finish(_ result: Result<Data?, ConfigError>) {
        switch result {
        case .success(let data):
            let changed = state.apply(data)
            if changed {
                onChange?(state.config)
            }
            onError?(state.lastError)
        case .failure(let error):
            state.record(error)
            onError?(error)
        }
    }
}
