import Darwin
import Foundation

/// Watches the config file and its directory. A file write, replace or delete
/// must reload, and a replace also appears as a directory event so the file
/// descriptor is re-armed. Events are debounced: editors often write a
/// temporary file and rename it, which would otherwise arrive twice.
public final class ConfigWatcher: @unchecked Sendable {
    private let url: URL
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var fileSource: DispatchSourceFileSystemObject?
    private var directorySource: DispatchSourceFileSystemObject?
    private var debounce: DispatchWorkItem?
    private var started = false
    private var eventHandler: (@Sendable () -> Void)?

    public var onEvent: (@Sendable () -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return eventHandler
        }
        set {
            lock.lock()
            eventHandler = newValue
            lock.unlock()
        }
    }

    public init(
        url: URL,
        queue: DispatchQueue = DispatchQueue(label: "davinci.config.watch")
    ) {
        self.url = url
        self.queue = queue
    }

    deinit {
        stop()
    }

    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }
        started = true
        armDirectory()
        armFile()
    }

    public func stop() {
        lock.lock()
        started = false
        debounce?.cancel()
        debounce = nil
        let file = fileSource
        fileSource = nil
        let directory = directorySource
        directorySource = nil
        lock.unlock()

        file?.cancel()
        directory?.cancel()
    }

    /// Callers hold `lock` because these sources are shared with the event
    /// handlers, which run on `queue`.
    private func armFile() {
        guard started, fileSource == nil else { return }
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .delete, .rename, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let events = self.fileSource?.data ?? []
            if events.contains(.delete) || events.contains(.rename) {
                self.fileSource?.cancel()
                self.fileSource = nil
            }
            self.lock.unlock()
            self.notify()
        }
        source.setCancelHandler { close(descriptor) }
        fileSource = source
        source.resume()
    }

    private func armDirectory() {
        guard started, directorySource == nil else { return }
        let directory = url.deletingLastPathComponent().path
        let descriptor = open(directory, O_EVTONLY)
        guard descriptor >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .delete, .rename, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.armFile()
            self.lock.unlock()
            self.notify()
        }
        source.setCancelHandler { close(descriptor) }
        directorySource = source
        source.resume()
    }

    private func notify() {
        lock.lock()
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.onEvent?()
        }
        debounce = work
        lock.unlock()
        queue.asyncAfter(deadline: .now() + 0.12, execute: work)
    }
}
