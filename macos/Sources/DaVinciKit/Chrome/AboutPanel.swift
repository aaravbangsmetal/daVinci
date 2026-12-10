import AppKit
import Foundation

/// The About window's values. They come from the bundle when the app runs
/// from a built bundle and fall back to the client version during `swift run`,
/// so the window is never blank or wrong about which build is open.
@MainActor
public enum AboutPanel {
    public static let applicationName = "daVinci"

    public static func buildNumber(bundle: Bundle = .main) -> String {
        guard let value = bundle.infoDictionary?["CFBundleVersion"] as? String,
              !value.isEmpty
        else { return "development" }
        return value
    }

    public static func version(clientVersion: String, bundle: Bundle = .main) -> String {
        if let value = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
           !value.isEmpty,
           value != "0.0.0"
        {
            return value
        }
        return clientVersion
    }

    /// `Version <short version> (<build>)`, from the bundle.
    public static func versionText(clientVersion: String, bundle: Bundle = .main) -> String {
        "Version \(version(clientVersion: clientVersion, bundle: bundle)) (\(buildNumber(bundle: bundle)))"
    }

    /// The running local daemon's release version, when its status file
    /// reports one. The daemon protocol does not carry a release version, so
    /// the line stays absent for a daemon that does not write it. Reading the
    /// tiny status file runs off the main thread from the About window.
    public nonisolated static func localDaemonVersion(
        socketPath: String = TerminalDaemonLocator.selectedSocketPath()
    ) -> String? {
        guard FileManager.default.fileExists(atPath: socketPath) else { return nil }
        let status = URL(fileURLWithPath: socketPath)
            .deletingLastPathComponent()
            .appendingPathComponent("davincid.status.json")
        guard let data = try? Data(contentsOf: status),
              let file = DaemonStatusFile.parse(data),
              let version = file.version,
              !version.isEmpty
        else { return nil }
        return version
    }
}

/// Links the app opens outside itself. The repository lives here once, so the
/// About window and any future Help action cannot disagree.
public enum AppLinks {
    public static let repository = URL(
        string: "https://github.com/aaravbangsmetal/daVinci"
    )
}
