import Foundation

/// Storage behind the frame file. Tests supply an in-memory implementation;
/// the app supplies `FileFrameStorage`.
public protocol FrameStorage: AnyObject {
    func read() throws -> Data?
    func write(_ data: Data) throws
}

/// Writes beside the other app state. The file is private to the user, and a
/// read that finds nothing is a normal first launch rather than an error.
public final class FileFrameStorage: FrameStorage {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func read() throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as NSError
            where error.domain == NSCocoaErrorDomain
            && error.code == NSFileReadNoSuchFileError
        {
            return nil
        }
    }

    public func write(_ data: Data) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: url.path
        )
    }
}

public enum FrameStoreError: Error, Equatable {
    case tooLarge(limit: Int)
    case unsupportedVersion(Int)
    case tooManyWindows(limit: Int)
    case corrupt
    case invalidFrame(RestoreWindowID)
}

/// Versioned on-disk window frames. This file is app preferences, not the
/// daemon's layout contract: it only records where the app drew each window.
public final class WindowFrameStore {
    public static let currentVersion = 1
    public static let maxBytes = 256 * 1024
    public static let maxWindows = 64

    private let storage: FrameStorage
    private let maxBytes: Int
    private let maxWindows: Int

    public init(
        storage: FrameStorage,
        maxBytes: Int = WindowFrameStore.maxBytes,
        maxWindows: Int = WindowFrameStore.maxWindows
    ) {
        self.storage = storage
        self.maxBytes = maxBytes
        self.maxWindows = maxWindows
    }

    public func load() throws -> [SavedWindowFrame] {
        guard let data = try storage.read() else { return [] }
        guard data.count <= maxBytes else {
            throw FrameStoreError.tooLarge(limit: maxBytes)
        }
        guard let document = try? JSONDecoder().decode(FrameDocument.self, from: data) else {
            throw FrameStoreError.corrupt
        }
        guard document.version == Self.currentVersion else {
            throw FrameStoreError.unsupportedVersion(document.version)
        }
        guard document.windows.count <= maxWindows else {
            throw FrameStoreError.tooManyWindows(limit: maxWindows)
        }
        try validate(document.windows)
        return document.windows
    }

    /// Save in the caller's window order. Loading returns the same order so
    /// the daemon can match frames to its windows deterministically.
    public func save(_ frames: [SavedWindowFrame]) throws {
        guard frames.count <= maxWindows else {
            throw FrameStoreError.tooManyWindows(limit: maxWindows)
        }
        try validate(frames)

        let document = FrameDocument(version: Self.currentVersion, windows: frames)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(document) else {
            throw FrameStoreError.corrupt
        }
        guard data.count <= maxBytes else {
            throw FrameStoreError.tooLarge(limit: maxBytes)
        }
        try storage.write(data)
    }

    private func validate(_ frames: [SavedWindowFrame]) throws {
        var seen = Set<RestoreWindowID>()
        for frame in frames {
            guard frame.isFinite(), seen.insert(frame.windowID).inserted else {
                throw FrameStoreError.invalidFrame(frame.windowID)
            }
        }
    }
}

private struct FrameDocument: Codable {
    var version: Int
    var windows: [SavedWindowFrame]
}
