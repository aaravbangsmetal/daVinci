import CoreServices
import Foundation

/// Reports that something directly inside one folder changed. FSEvents
/// coalesces bursts for `latency` seconds, so a large copy is one signal.
///
/// `@unchecked Sendable`: the stream is created in `init`, touched only by
/// FSEvents on `queue`, and stopped in `deinit`. No other state is mutable.
final class DirectoryWatcher: @unchecked Sendable {
    private let path: String
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "davinci.files.watcher")
    private var stream: FSEventStreamRef?

    init?(directory: URL, latency: TimeInterval = 0.2, onChange: @escaping @Sendable () -> Void) {
        // FSEvents reports real paths, so compare against the resolved one.
        self.path = directory.resolvingSymlinksInPath().path
        self.onChange = onChange

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
        )
        guard let stream = FSEventStreamCreate(
            nil,
            directoryWatcherCallback,
            &context,
            [path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
            return nil
        }
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    /// Changes deeper than one level are ignored: they cannot alter this listing.
    fileprivate func handle(_ paths: [String]) {
        let relevant = paths.contains { changed in
            changed == path || (changed as NSString).deletingLastPathComponent == path
        }
        if relevant { onChange() }
    }
}

private let directoryWatcherCallback: FSEventStreamCallback = { _, info, count, eventPaths, _, _ in
    guard let info else { return }
    let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
    let array = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as NSArray
    let paths = (array as? [String]) ?? []
    watcher.handle(Array(paths.prefix(count)))
}
