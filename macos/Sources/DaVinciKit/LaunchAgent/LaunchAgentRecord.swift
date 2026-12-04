import Foundation

/// What the app last told launchd. A missing or corrupt record is equivalent
/// to never having registered: the next launch validates and registers again.
public struct LaunchAgentRecord: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var bundlePath: String
    public var fingerprint: LaunchAgentFingerprint

    public init(
        version: Int = LaunchAgentRecord.currentVersion,
        bundlePath: String,
        fingerprint: LaunchAgentFingerprint
    ) {
        self.version = version
        self.bundlePath = bundlePath
        self.fingerprint = fingerprint
    }
}

public protocol LaunchAgentRecordStorage: AnyObject, Sendable {
    func read() throws -> Data?
    func write(_ data: Data) throws
    func remove() throws
}

public final class FileLaunchAgentRecordStorage: LaunchAgentRecordStorage {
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

    public func remove() throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as NSError
            where error.domain == NSCocoaErrorDomain
            && error.code == NSFileNoSuchFileError
        {
        }
    }
}

/// Small private record of the last registration. It contains no paths into
/// sessions, no environment and no terminal data.
public final class LaunchAgentRecordStore {
    public static let maxBytes = 4096

    private let storage: LaunchAgentRecordStorage

    public init(storage: LaunchAgentRecordStorage) {
        self.storage = storage
    }

    public func load() throws -> LaunchAgentRecord? {
        guard let data = try storage.read() else { return nil }
        guard data.count <= Self.maxBytes else { return nil }
        guard let record = try? JSONDecoder().decode(LaunchAgentRecord.self, from: data)
        else {
            return nil
        }
        guard record.version == LaunchAgentRecord.currentVersion else { return nil }
        return record
    }

    public func save(_ record: LaunchAgentRecord) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(record)
        guard data.count <= Self.maxBytes else { return }
        try storage.write(data)
    }

    public func remove() throws {
        try storage.remove()
    }
}
