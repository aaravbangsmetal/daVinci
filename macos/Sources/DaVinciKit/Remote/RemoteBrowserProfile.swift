import Foundation

/// One machine's browser identity.
///
/// The identifier names a `WKWebsiteDataStore` profile, so cookies and site
/// data on `localhost` never mix between machines. `BrowserDataStoreKind`
/// keeps it distinct from the app's default store and from local panes.
public struct RemoteBrowserProfile: Equatable, Sendable {
    public let machine: RemoteSSHHost
    public let identifier: UUID

    public var dataStoreKind: BrowserDataStoreKind {
        .profile(identifier)
    }
}

/// Remembers a stable website-data-store identifier per SSH destination.
///
/// The map is app state beside `config.toml`, not daemon layout. It contains
/// only machine names and opaque identifiers; no URLs, cookies or page data.
/// A missing or corrupt map is not fatal: a new identifier means that machine
/// starts with an empty browser store rather than sharing another machine's.
@MainActor
public final class RemoteBrowserProfileStore {
    public static let fileName = "remote-browser.json"
    public static let schemaVersion = 1

    private struct Stored: Codable {
        var version: Int
        var machines: [String: String]
    }

    private var identifiers: [String: UUID] = [:]
    private let fileURL: URL?

    public init(fileURL: URL? = RemoteBrowserProfileStore.defaultURL()) {
        self.fileURL = fileURL
        load()
    }

    public static func defaultURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        let directory: URL
        if let custom = environment["DAVINCI_STATE_DIR"], !custom.isEmpty {
            directory = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            let support =
                FileManager.default.urls(
                    for: .applicationSupportDirectory,
                    in: .userDomainMask
                ).first
                ?? URL(fileURLWithPath: NSHomeDirectory())
                    .appendingPathComponent("Library/Application Support", isDirectory: true)
            directory = support.appendingPathComponent("daVinci", isDirectory: true)
        }
        return directory.appendingPathComponent(fileName)
    }

    public var machineCount: Int {
        identifiers.count
    }

    /// Return the machine's existing profile or create and remember one.
    public func profile(for machine: RemoteSSHHost) -> RemoteBrowserProfile {
        if let identifier = identifiers[machine.value] {
            return RemoteBrowserProfile(machine: machine, identifier: identifier)
        }
        let identifier = UUID()
        identifiers[machine.value] = identifier
        save()
        return RemoteBrowserProfile(machine: machine, identifier: identifier)
    }

    /// Whether a machine already has a stored profile. Does not create one.
    public func identifier(for machine: RemoteSSHHost) -> UUID? {
        identifiers[machine.value]
    }

    /// Forget a machine. Its WebKit data store remains on disk under the
    /// system's management; the next connection starts with a new identity.
    public func removeProfile(for machine: RemoteSSHHost) {
        guard identifiers.removeValue(forKey: machine.value) != nil else { return }
        save()
    }

    private func load() {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.version == Self.schemaVersion
        else {
            return
        }
        for (machine, raw) in stored.machines {
            guard let identifier = UUID(uuidString: raw) else { continue }
            identifiers[machine] = identifier
        }
    }

    private func save() {
        guard let fileURL else { return }
        let stored = Stored(
            version: Self.schemaVersion,
            machines: identifiers.mapValues(\.uuidString)
        )
        guard let data = try? JSONEncoder().encode(stored) else { return }

        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
    }
}
