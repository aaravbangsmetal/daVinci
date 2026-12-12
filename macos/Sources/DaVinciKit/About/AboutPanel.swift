import AppKit
import Foundation

/// The About window's values. They come from the bundle when the app runs
/// from a built bundle and fall back to the client version during `swift run`,
/// so the window is never blank or wrong about which build is open.
@MainActor
public enum AboutPanel {
    public static let applicationName = "daVinci"

    /// The release stage shown after the version. It is a fact about this
    /// build line, not a setting, so it lives here once.
    public static let releaseStage = "alpha"

    /// The one-line description under the version.
    public static let descriptionText =
        "An open-source terminal multiplexer for macOS, written in Zig."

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

    /// `Version <short version> (<release stage>)`, from the bundle.
    public static func versionText(clientVersion: String, bundle: Bundle = .main) -> String {
        "Version \(version(clientVersion: clientVersion, bundle: bundle)) (\(releaseStage))"
    }

    /// `Server <version>`, only for a running daemon that reports a version.
    public static func serverText(version: String) -> String {
        "Server \(version)"
    }

    /// The copyright line. The year is the current calendar year, so the
    /// line never goes stale.
    public static func copyrightText(date: Date = Date(), calendar: Calendar = .current) -> String {
        let year = calendar.component(.year, from: date)
        return "Copyright \u{00A9} \(year) \(applicationName). All rights reserved."
    }

    /// The About window's one small paragraph: the description, then the
    /// copyright line, wrapping together.
    public static func paragraphText(date: Date = Date(), calendar: Calendar = .current) -> String {
        "\(descriptionText) \(copyrightText(date: date, calendar: calendar))"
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
    /// The daVinci repository. The About window's Star action opens it and
    /// every other repository link is derived from it.
    public static let repository = URL(
        string: "https://github.com/aaravbangsmetal/daVinci"
    )

    /// The contributing guide on the repository's main branch.
    public static var contributingGuide: URL? {
        repository.map(contributingGuide(repositoryURL:))
    }

    public static func contributingGuide(repositoryURL: URL) -> URL {
        repositoryURL.appending(path: "blob/main/CONTRIBUTING.md")
    }
}
