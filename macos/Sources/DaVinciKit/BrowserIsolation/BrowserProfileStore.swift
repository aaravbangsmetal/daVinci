import Foundation
import WebKit

/// A named, persistent identity for website data. A pane that selects a profile
/// keeps its cookies and site data in the WebKit store with this identifier.
public struct BrowserProfile: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
}

public enum BrowserProfileError: Error, Equatable, Sendable {
    case invalidName
    case duplicateName
    case limitReached
    case notFound
    /// The file is corrupt or written by a newer version. It is left as it is.
    case unreadable
    case saveFailed
    /// WebKit refused to delete the website data, for example because a pane
    /// still uses the profile. The entry stays so the person can try again.
    case dataRemovalFailed
}

/// The list of named browser profiles, kept in `browser-profiles.json` beside
/// `config.toml`. The file holds only names and opaque identifiers; the
/// website data itself stays in WebKit's store for each identifier.
///
/// An actor keeps file reads and writes off the main thread and runs each
/// read-change-write on its own. Every call reads the file again, so a file
/// that turns corrupt, comes from a newer version or is edited while the app
/// runs is refused and left as it is, never overwritten from an older copy.
public actor BrowserProfileStore {
    public static let fileName = "browser-profiles.json"
    public static let schemaVersion = 1
    public static let maxProfiles = 64
    public static let maxNameBytes = 256

    public static let shared = BrowserProfileStore()

    /// WebKit wants the main actor for its data stores.
    public typealias WebsiteDataRemover = @MainActor @Sendable (UUID) async throws -> Void

    private struct Stored: Codable {
        var version: Int
        var profiles: [BrowserProfile]
    }

    /// Bidi overrides, zero-width characters and line separators are in these
    /// sets. A name shows up in the deletion prompt, so none may reshape it.
    private static let forbiddenInName = CharacterSet.controlCharacters.union(.newlines)

    private let fileURL: URL
    private let removeWebsiteData: WebsiteDataRemover

    public init(
        fileURL: URL = BrowserProfileStore.defaultURL(),
        removeWebsiteData: @escaping WebsiteDataRemover = {
            try await WKWebsiteDataStore.remove(forIdentifier: $0)
        }
    ) {
        self.fileURL = fileURL
        self.removeWebsiteData = removeWebsiteData
    }

    public static func defaultURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        ConfigFile.stateDirectory(environment: environment).appendingPathComponent(fileName)
    }

    public func list() throws -> [BrowserProfile] {
        try Self.read(fileURL)
    }

    /// `create` and `rename` never suspend, so no other call can run between
    /// their read and their write.
    @discardableResult
    public func create(name: String) throws -> BrowserProfile {
        let name = try Self.normalized(name)
        var profiles = try Self.read(fileURL)
        guard profiles.count < Self.maxProfiles else { throw BrowserProfileError.limitReached }
        guard !Self.isTaken(name, in: profiles, except: nil) else {
            throw BrowserProfileError.duplicateName
        }
        let profile = BrowserProfile(id: UUID(), name: name)
        profiles.append(profile)
        try save(profiles)
        return profile
    }

    @discardableResult
    public func rename(_ id: UUID, to name: String) throws -> BrowserProfile {
        let name = try Self.normalized(name)
        var profiles = try Self.read(fileURL)
        guard let index = profiles.firstIndex(where: { $0.id == id }) else {
            throw BrowserProfileError.notFound
        }
        guard !Self.isTaken(name, in: profiles, except: id) else {
            throw BrowserProfileError.duplicateName
        }
        profiles[index].name = name
        try save(profiles)
        return profiles[index]
    }

    /// Delete the profile's website data, then its entry. Deleting the data
    /// first means a refusal from WebKit leaves the entry to retry, and a
    /// crash between the two steps leaves an empty profile, never an orphaned
    /// data store that nothing can name.
    public func remove(_ id: UUID) async throws {
        guard try Self.read(fileURL).contains(where: { $0.id == id }) else {
            throw BrowserProfileError.notFound
        }
        do {
            try await removeWebsiteData(id)
        } catch {
            throw BrowserProfileError.dataRemovalFailed
        }
        // Other calls ran while this one was suspended, so start from the
        // file as it is now.
        var profiles = try Self.read(fileURL)
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles.remove(at: index)
        try save(profiles)
    }

    private func save(_ profiles: [BrowserProfile]) throws {
        do {
            let data = try JSONEncoder().encode(
                Stored(version: Self.schemaVersion, profiles: profiles)
            )
            try ConfigFile.write(data, to: fileURL)
        } catch {
            throw BrowserProfileError.saveFailed
        }
    }

    private static func read(_ url: URL) throws -> [BrowserProfile] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.version == schemaVersion
        else {
            throw BrowserProfileError.unreadable
        }
        return stored.profiles
    }

    private static func normalized(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              name.utf8.count <= maxNameBytes,
              !name.unicodeScalars.contains(where: { forbiddenInName.contains($0) })
        else {
            throw BrowserProfileError.invalidName
        }
        return name
    }

    private static func isTaken(_ name: String, in profiles: [BrowserProfile], except id: UUID?) -> Bool {
        profiles.contains { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
}
