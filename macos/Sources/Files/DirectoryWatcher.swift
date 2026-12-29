import CoreServices
import Darwin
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

    /// Resolves filesystem aliases such as /private/var and /var
    /// to the same canonical path.
    private static func realPath(_ path: String) -> String? {
        guard let resolved = path.withCString({ realpath($0, nil) }) else {
            return nil
        }

        defer {
            free(resolved)
        }

        return String(cString: resolved)
    }

    init?(
        directory: URL,
        latency: TimeInterval = 0.2,
        onChange: @escaping @Sendable () -> Void
    ) {
        guard let resolvedPath = Self.realPath(directory.path) else {
            return nil
        }

        self.path = resolvedPath
        self.onChange = onChange

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagUseCFTypes
        )

        guard let stream = FSEventStreamCreate(
            nil,
            directoryWatcherCallback,
            &context,
            [resolvedPath] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            return nil
        }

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
        guard let stream else {
            return
        }

        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    /// Changes deeper than one level are ignored: they cannot alter this listing.
    fileprivate func handle(_ paths: [String]) {
        let relevant = paths.contains { changed in
            // Resolve the event path when it still exists.
            if Self.realPath(changed) == path {
                return true
            }

            // For deleted files, resolve the parent directory instead.
            let parent = (changed as NSString).deletingLastPathComponent

            return Self.realPath(parent) == path
        }

        if relevant {
            onChange()
        }
    }
}

private let directoryWatcherCallback: FSEventStreamCallback = {
    _, info, count, eventPaths, _, _ in

    guard let info else {
        return
    }

    let watcher = Unmanaged<DirectoryWatcher>
        .fromOpaque(info)
        .takeUnretainedValue()

    let array = Unmanaged<CFArray>
        .fromOpaque(eventPaths)
        .takeUnretainedValue() as NSArray

    let paths = (array as? [String]) ?? []

    watcher.handle(Array(paths.prefix(count)))
}