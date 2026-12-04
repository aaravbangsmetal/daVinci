import Foundation

public protocol UpdateArchiveExtracting: Sendable {
    func extract(archive: URL, into directory: URL) throws
}

/// Extracts with the system `ditto`, which preserves the code signature and
/// resource forks. Arguments are passed directly; no shell parses the paths.
public struct ProcessArchiveExtractor: UpdateArchiveExtracting {
    public init() {}

    public func extract(archive: URL, into directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, directory.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw UpdateInstallError.extractionFailed
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateInstallError.extractionFailed
        }
    }
}

public enum UpdateInstallError: Error, Equatable, CustomStringConvertible {
    case wrongBundleIdentifier
    case notNewer
    case currentUnsigned
    case extractionFailed
    case unexpectedContents
    case tooLarge
    case symlinkEscapesBundle
    case installedIdentityMismatch
    case replaceFailed

    public var description: String {
        switch self {
        case .wrongBundleIdentifier: "the update belongs to a different app"
        case .notNewer: "the update is not newer than this app"
        case .currentUnsigned: "this app has no signing team, so updates are disabled"
        case .extractionFailed: "the update archive could not be extracted"
        case .unexpectedContents: "the update archive does not contain exactly one app"
        case .tooLarge: "the extracted update is too large"
        case .symlinkEscapesBundle: "the downloaded app contains a symlink outside itself"
        case .installedIdentityMismatch: "the installed app does not match the feed"
        case .replaceFailed: "the app bundle could not be replaced"
        }
    }
}

/// Replaces only the app bundle. It has no daemon or session interface, so an
/// update cannot stop a running pane, signal a daemon or end a build.
public struct UpdateInstaller: Sendable {
    public static let maxExtractedBytes = 2 << 30
    public static let maxExtractedFiles = 20_000

    private let extractor: any UpdateArchiveExtracting
    private let signature: any UpdateCodeSignatureChecking

    public init(
        extractor: any UpdateArchiveExtracting = ProcessArchiveExtractor(),
        signature: any UpdateCodeSignatureChecking = SystemCodeSignatureChecker()
    ) {
        self.extractor = extractor
        self.signature = signature
    }

    /// Verifies `archiveAt` and atomically swaps it in for `currentBundleURL`.
    /// `currentBundleURL` is the running app's bundle; nothing here launches or
    /// terminates any process.
    @discardableResult
    public func install(
        archiveAt archiveURL: URL,
        manifest: UpdateFeed.Manifest,
        currentBundleURL: URL,
        current: UpdateBundleIdentity
    ) throws -> URL {
        guard manifest.bundleIdentifier == current.bundleIdentifier else {
            throw UpdateInstallError.wrongBundleIdentifier
        }
        guard manifest.isNewer(thanVersion: current.version, build: current.build) else {
            throw UpdateInstallError.notNewer
        }
        guard let team = try signature.teamIdentifier(of: currentBundleURL), !team.isEmpty else {
            throw UpdateInstallError.currentUnsigned
        }

        try UpdateArtifact.verify(fileAt: archiveURL, matches: manifest)

        let fileManager = FileManager.default
        let staging: URL
        do {
            staging = try fileManager.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: currentBundleURL,
                create: true
            )
        } catch {
            throw UpdateInstallError.extractionFailed
        }
        defer { try? fileManager.removeItem(at: staging) }

        try extractor.extract(archive: archiveURL, into: staging)
        let newApp = try singleApp(in: staging)
        try enforceLimits(in: newApp)
        try rejectEscapingSymlinks(in: newApp)

        let identity = try UpdateBundleIdentity.read(from: newApp)
        guard identity.bundleIdentifier == manifest.bundleIdentifier,
              identity.version == manifest.version,
              identity.build == manifest.build
        else {
            throw UpdateInstallError.installedIdentityMismatch
        }
        try signature.verify(
            bundleAt: newApp,
            expectedIdentifier: current.bundleIdentifier,
            expectedTeamIdentifier: team
        )

        let parent = currentBundleURL.deletingLastPathComponent()
        let backupName = ".daVinci-previous-\(UUID().uuidString)"
        let backupURL = parent.appendingPathComponent(backupName, isDirectory: true)
        let installed: URL
        do {
            installed =
                try fileManager.replaceItemAt(
                    currentBundleURL,
                    withItemAt: newApp,
                    backupItemName: backupName,
                    options: []
                ) ?? currentBundleURL
        } catch {
            throw UpdateInstallError.replaceFailed
        }

        do {
            let installedIdentity = try UpdateBundleIdentity.read(from: installed)
            guard installedIdentity == identity else {
                throw UpdateInstallError.installedIdentityMismatch
            }
        } catch {
            _ = try? fileManager.removeItem(at: installed)
            if fileManager.fileExists(atPath: backupURL.path) {
                try? fileManager.moveItem(at: backupURL, to: currentBundleURL)
            }
            throw error
        }

        // The new bundle already read back, so the hidden backup is only
        // clutter. A failure here cannot roll back a good install.
        if fileManager.fileExists(atPath: backupURL.path) {
            try? fileManager.removeItem(at: backupURL)
        }
        return installed
    }

    private func singleApp(in directory: URL) throws -> URL {
        let contents: [URL]
        do {
            contents = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw UpdateInstallError.unexpectedContents
        }
        let apps = contents.filter { $0.pathExtension == "app" }
        guard apps.count == 1, let app = apps.first else {
            throw UpdateInstallError.unexpectedContents
        }
        // A symlinked app would install a link to a bundle we never verified
        // in place, so require the extracted app itself to be a real directory.
        let values = try app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw UpdateInstallError.symlinkEscapesBundle
        }
        return app
    }

    private func enforceLimits(in bundleURL: URL) throws {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: bundleURL,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: []
        ) else {
            throw UpdateInstallError.unexpectedContents
        }

        var bytes = 0
        var files = 0
        for case let item as URL in enumerator {
            files += 1
            guard files <= Self.maxExtractedFiles else {
                throw UpdateInstallError.tooLarge
            }
            let values = try item.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values.isRegularFile == true {
                bytes += values.fileSize ?? 0
                guard bytes <= Self.maxExtractedBytes else {
                    throw UpdateInstallError.tooLarge
                }
            }
        }
    }

    private func rejectEscapingSymlinks(in bundleURL: URL) throws {
        let fileManager = FileManager.default
        let bundle = bundleURL.standardizedFileURL
        let prefix = bundle.path.hasSuffix("/") ? bundle.path : bundle.path + "/"
        guard let enumerator = fileManager.enumerator(
            at: bundleURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            throw UpdateInstallError.unexpectedContents
        }

        for case let item as URL in enumerator {
            let values = try item.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink == true else { continue }
            let destination = try fileManager.destinationOfSymbolicLink(atPath: item.path)
            let resolved =
                URL(
                    fileURLWithPath: destination,
                    relativeTo: item.deletingLastPathComponent()
                )
                .standardizedFileURL
            guard resolved.path == bundle.path || resolved.path.hasPrefix(prefix) else {
                throw UpdateInstallError.symlinkEscapesBundle
            }
        }
    }
}
