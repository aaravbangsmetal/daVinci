import Foundation

/// Drives one user-requested update. Construction does no work and there is
/// no timer or background check: the user asks, the user chooses to install.
@MainActor
public final class UpdateController {
    public enum State: Equatable, Sendable {
        case idle
        case checking
        case upToDate
        case available(UpdateFeed.Manifest)
        case downloading
        case installing
        case ready(URL)
        case failed(String)
    }

    public private(set) var state: State = .idle {
        didSet { onStateChange?(state) }
    }
    public var onStateChange: ((State) -> Void)?

    public let channel: UpdateChannel

    private let configuration: UpdateConfiguration
    private let currentBundleURL: URL
    private let current: UpdateBundleIdentity
    private let transport: any UpdateTransport
    private let installer: UpdateInstaller
    private var task: Task<Void, Never>?

    public init(
        configuration: UpdateConfiguration,
        currentBundleURL: URL,
        current: UpdateBundleIdentity,
        channel: UpdateChannel = .stable,
        transport: any UpdateTransport = URLSessionUpdateTransport(),
        installer: UpdateInstaller = UpdateInstaller()
    ) {
        self.configuration = configuration
        self.currentBundleURL = currentBundleURL
        self.current = current
        self.channel = channel
        self.transport = transport
        self.installer = installer
    }

    public var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: true
        case .idle, .upToDate, .available, .ready, .failed: false
        }
    }

    public func checkForUpdates() {
        guard !isBusy else { return }
        state = .checking

        let configuration = configuration
        let current = current
        let channel = channel
        let transport = transport
        task = Task { [weak self] in
            do {
                let data = try await transport.fetchFeed(from: configuration.feedURL)
                let manifest = try UpdateFeed.verify(data, publicKey: configuration.publicKey)
                guard !Task.isCancelled else {
                    self?.state = .idle
                    return
                }
                guard manifest.bundleIdentifier == current.bundleIdentifier else {
                    throw UpdateInstallError.wrongBundleIdentifier
                }
                guard channel.accepts(manifest.channel) else {
                    throw UpdateFeed.VerifyError.channelMismatch(
                        expected: channel.rawValue,
                        actual: manifest.channel
                    )
                }
                guard manifest.isNewer(thanVersion: current.version, build: current.build) else {
                    self?.state = .upToDate
                    return
                }
                self?.state = .available(manifest)
            } catch is CancellationError {
                self?.state = .idle
            } catch {
                guard !Task.isCancelled else {
                    self?.state = .idle
                    return
                }
                self?.state = .failed(Self.describe(error))
            }
        }
    }

    /// The download and the install start only after the user chooses the
    /// available release. A failed or cancelled attempt changes no bundle.
    public func downloadAndInstall(_ manifest: UpdateFeed.Manifest) {
        guard !isBusy else { return }
        guard manifest.bundleIdentifier == current.bundleIdentifier,
              manifest.isNewer(thanVersion: current.version, build: current.build)
        else {
            state = .failed(UpdateInstallError.wrongBundleIdentifier.description)
            return
        }
        guard channel.accepts(manifest.channel) else {
            state = .failed(
                UpdateFeed.VerifyError.channelMismatch(
                    expected: channel.rawValue,
                    actual: manifest.channel
                ).description
            )
            return
        }

        state = .downloading
        let currentBundleURL = currentBundleURL
        let current = current
        let transport = transport
        let installer = installer
        task = Task { [weak self] in
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("daVinci-update-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
                defer { try? FileManager.default.removeItem(at: directory) }

                let archive = try await transport.downloadArtifact(
                    from: manifest.artifact.url,
                    expectedSize: manifest.artifact.size,
                    into: directory
                )
                guard !Task.isCancelled else { throw CancellationError() }

                self?.state = .installing
                let installed = try await Task.detached(priority: .userInitiated) {
                    try UpdateArtifact.verify(fileAt: archive, matches: manifest)
                    return try installer.install(
                        archiveAt: archive,
                        manifest: manifest,
                        currentBundleURL: currentBundleURL,
                        current: current
                    )
                }.value
                self?.state = .ready(installed)
            } catch is CancellationError {
                self?.state = .idle
            } catch {
                guard !Task.isCancelled else {
                    self?.state = .idle
                    return
                }
                self?.state = .failed(Self.describe(error))
            }
        }
    }

    public func cancel() {
        guard state == .checking || state == .downloading else { return }
        task?.cancel()
        task = nil
        state = .idle
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? UpdateFeed.VerifyError { return error.description }
        if let error = error as? UpdateArtifact.VerifyError { return error.description }
        if let error = error as? UpdateBundleError { return error.description }
        if let error = error as? UpdateInstallError { return error.description }
        if let error = error as? UpdateTransportError { return error.description }
        return "the update could not be completed"
    }
}
