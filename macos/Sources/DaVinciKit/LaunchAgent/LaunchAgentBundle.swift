import Foundation

/// One installed app bundle and the launch-agent files inside it. Tests build
/// temporary bundles; the app uses `current`, which returns nil for an
/// unbundled or development build so `scripts/dev` never registers an agent.
public struct LaunchAgentBundle: Equatable, Sendable {
    public let bundleURL: URL
    public let bundleIdentifier: String
    public let manifest: LaunchAgentManifest

    public init(bundleURL: URL, bundleIdentifier: String) throws {
        guard bundleURL.pathExtension == "app" else {
            throw LaunchAgentError.invalidBundleIdentifier
        }
        self.bundleURL = bundleURL.standardizedFileURL
        self.bundleIdentifier = bundleIdentifier
        self.manifest = try LaunchAgentManifest(bundleIdentifier: bundleIdentifier)
    }

    public var plistURL: URL {
        bundleURL
            .appendingPathComponent(LaunchAgentManifest.plistDirectory, isDirectory: true)
            .appendingPathComponent(manifest.plistName)
    }

    public var programURL: URL {
        bundleURL.appendingPathComponent(LaunchAgentManifest.programPath)
    }

    /// A release app registers the agent. A development profile, a bare
    /// SwiftPM executable and a bundle without packaging input do not.
    public static func current(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> LaunchAgentBundle? {
        if environment["DAVINCI_PROFILE"] == "dev" { return nil }
        guard let identifier = bundle.bundleIdentifier,
              !identifier.hasSuffix(".dev"),
              bundle.bundleURL.pathExtension == "app",
              let installed = try? LaunchAgentBundle(
                bundleURL: bundle.bundleURL,
                bundleIdentifier: identifier
              ),
              FileManager.default.fileExists(atPath: installed.plistURL.path)
        else {
            return nil
        }
        return installed
    }

    public func loadDefinition() throws -> LaunchAgentDefinition {
        guard FileManager.default.fileExists(atPath: plistURL.path) else {
            throw LaunchAgentError.missingManifest
        }
        let data: Data
        do {
            data = try Data(contentsOf: plistURL)
        } catch {
            throw LaunchAgentError.unreadableManifest
        }
        let definition = try LaunchAgentDefinition.parse(
            data,
            bundleIdentifier: bundleIdentifier
        )
        guard FileManager.default.isExecutableFile(atPath: programURL.path) else {
            throw LaunchAgentError.missingProgram
        }
        return definition
    }

    public func fingerprint() throws -> LaunchAgentFingerprint {
        try LaunchAgentFingerprint.read(at: programURL)
    }

    /// Where the app remembers the registration it made. It sits beside the
    /// other app state, not inside the bundle, so the signature stays intact.
    public func registrationRecordURL(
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
        return directory.appendingPathComponent("launch-agent.json")
    }
}
