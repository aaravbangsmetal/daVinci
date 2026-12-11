import AppKit
import Foundation

/// The About window's values. They come from the bundle when the app runs
/// from a built bundle and fall back to the client version during `swift run`,
/// so the window is never blank or wrong about which build is open.
@MainActor
public enum AboutPanel {
    public static let applicationName = "daVinci"

    /// The licence the repository ships under. It is a fact about this build,
    /// not a setting, so it lives here once.
    public static let licenceName = "MIT"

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

    /// `Version <short version>`, from the bundle.
    public static func versionText(clientVersion: String, bundle: Bundle = .main) -> String {
        "Version \(version(clientVersion: clientVersion, bundle: bundle))"
    }

    /// `Server <version>`, only for a running daemon that reports a version.
    public static func serverText(version: String) -> String {
        "Server \(version)"
    }

    /// The About window's one description line: the licence and the host the
    /// repository lives on. The host is read from the repository URL, so the
    /// window has no second copy of it.
    public static func descriptionText(repositoryURL: URL) -> String {
        let host = URLComponents(url: repositoryURL, resolvingAgainstBaseURL: false)?
            .host ?? repositoryURL.absoluteString
        return "\(licenceName) licensed. Source at \(host)."
    }

    /// Exactly what Copy Repository Link writes: the repository URL and one
    /// clone line, separated by a newline.
    public static func repositoryCopyText(repositoryURL: URL) -> String {
        let url = repositoryURL.absoluteString
        return "\(url)\nClone with: git clone \(url)"
    }

    /// The running local daemon's release version, when its status file
    /// reports one. The daemon protocol does not carry a release version, so
    /// the line stays absent for a daemon that does not write it. Reading the
    /// tiny status file happens off the main thread.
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

/// Links the app opens outside itself. They live here once, so the About
/// window and any future Help action cannot disagree.
public enum AppLinks {
    /// The daVinci repository. The About window derives both its copy text and
    /// its Star action from this one value.
    public static let repository = URL(
        string: "https://github.com/aaravbangsmetal/daVinci"
    )
}
