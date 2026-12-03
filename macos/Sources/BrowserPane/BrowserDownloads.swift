import AppKit
import Foundation
import WebKit

/// One file the page asked to download and where it is being written.
///
/// The destination is kept as a value so the pane can show it before and after
/// the transfer instead of leaving the person to search the disk.
public struct BrowserDownloadRecord: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case inProgress
        case finished
        case failed
        case cancelled
    }

    public let id: UUID
    public let filename: String
    public let destination: URL
    public var state: State
    public var failureMessage: String?

    public init(
        id: UUID = UUID(),
        filename: String,
        destination: URL,
        state: State = .inProgress,
        failureMessage: String? = nil
    ) {
        self.id = id
        self.filename = filename
        self.destination = destination
        self.state = state
        self.failureMessage = failureMessage
    }
}

/// Chooses a writable file for a suggested download name.
///
/// WebKit requires a path that does not exist yet. A page controls the
/// suggested name, so it is stripped to one safe component and made unique in
/// the pane's downloads directory.
public struct BrowserDownloadDestination: Sendable {
    public static let fallbackFilename = "download"

    public let directory: URL
    private let fileExists: @Sendable (URL) -> Bool

    public init(
        directory: URL,
        fileExists: @escaping @Sendable (URL) -> Bool = {
            FileManager.default.fileExists(atPath: $0.path)
        }
    ) {
        self.directory = directory
        self.fileExists = fileExists
    }

    /// The standard Downloads folder, with a home-relative fallback when the
    /// system does not report one.
    public static func downloads(fileManager: FileManager = .default) -> BrowserDownloadDestination {
        let directory = fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        return BrowserDownloadDestination(directory: directory)
    }

    /// The folder text the pane shows to the person.
    public var displayPath: String {
        (directory.path as NSString).abbreviatingWithTildeInPath
    }

    /// Create the folder if it is missing. A download cannot start in a folder
    /// that does not exist, and a page must not be able to decide that.
    public func ensureDirectory(fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            return isDirectory.boolValue
        }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            return true
        } catch {
            return false
        }
    }

    /// A file URL for `suggested`, adding a numeric suffix when the first
    /// choice is taken.
    public func fileURL(forSuggestedFilename suggested: String, maximumAttempts: Int = 1_000) -> URL {
        let base = Self.sanitizedFilename(suggested)
        let name = (base as NSString).deletingPathExtension
        let extensionName = (base as NSString).pathExtension
        let attempts = max(1, maximumAttempts)

        for index in 1...attempts {
            let candidate = Self.candidateName(
                base: name,
                extensionName: extensionName,
                index: index
            )
            let url = directory.appendingPathComponent(candidate, isDirectory: false)
            if !fileExists(url) {
                return url
            }
        }

        let unique = UUID().uuidString
        let fallback = extensionName.isEmpty
            ? "\(name)-\(unique)"
            : "\(name)-\(unique).\(extensionName)"
        return directory.appendingPathComponent(fallback, isDirectory: false)
    }

    /// Strip directories, control characters and a leading dot so a page
    /// cannot choose a hidden or nested file.
    public static func sanitizedFilename(_ suggested: String) -> String {
        var name = (suggested as NSString).lastPathComponent
        name = name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") {
            name.removeFirst()
        }
        if name.isEmpty {
            return fallbackFilename
        }
        return String(name.prefix(200))
    }

    private static func candidateName(base: String, extensionName: String, index: Int) -> String {
        guard index > 1 else {
            return extensionName.isEmpty ? base : "\(base).\(extensionName)"
        }
        return extensionName.isEmpty
            ? "\(base) \(index)"
            : "\(base) \(index).\(extensionName)"
    }
}

/// The downloads a pane has started this session.
@MainActor
public final class BrowserDownloadsModel {
    public let destination: BrowserDownloadDestination
    public private(set) var records: [BrowserDownloadRecord] = []
    public var onChange: (() -> Void)?

    public init(destination: BrowserDownloadDestination = .downloads()) {
        self.destination = destination
    }

    public var latest: BrowserDownloadRecord? {
        records.last
    }

    public var isVisible: Bool {
        !records.isEmpty
    }

    public var summary: String? {
        guard let latest else { return nil }
        switch latest.state {
        case .inProgress:
            return "Downloading \(latest.filename)"
        case .finished:
            return "\(latest.filename) saved"
        case .failed:
            return latest.failureMessage.map { "\(latest.filename) failed: \($0)" }
                ?? "\(latest.filename) failed"
        case .cancelled:
            return "\(latest.filename) cancelled"
        }
    }

    @discardableResult
    public func begin(filename: String, destination: URL) -> UUID {
        let record = BrowserDownloadRecord(filename: filename, destination: destination)
        records.append(record)
        notify()
        return record.id
    }

    public func finish(_ id: UUID) {
        update(id) { $0.state = .finished }
    }

    public func fail(_ id: UUID, message: String? = nil) {
        update(id) {
            $0.state = .failed
            $0.failureMessage = message
        }
    }

    public func cancel(_ id: UUID) {
        update(id) { $0.state = .cancelled }
    }

    private func update(_ id: UUID, _ body: (inout BrowserDownloadRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        body(&records[index])
        notify()
    }

    private func notify() {
        onChange?()
    }
}

/// Receives WebKit's download callbacks and records each file the pane writes.
@MainActor
public final class BrowserDownloadHandler: NSObject, WKDownloadDelegate {
    public let model: BrowserDownloadsModel
    private var recordIDs: [ObjectIdentifier: UUID] = [:]

    public init(model: BrowserDownloadsModel) {
        self.model = model
        super.init()
    }

    public func recordID(for download: WKDownload) -> UUID? {
        recordIDs[ObjectIdentifier(download)]
    }

    public func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        guard model.destination.ensureDirectory() else {
            completionHandler(nil)
            return
        }
        let url = model.destination.fileURL(forSuggestedFilename: suggestedFilename)
        let id = model.begin(filename: url.lastPathComponent, destination: url)
        recordIDs[ObjectIdentifier(download)] = id
        completionHandler(url)
    }

    public func downloadDidFinish(_ download: WKDownload) {
        guard let id = recordIDs[ObjectIdentifier(download)] else { return }
        model.finish(id)
    }

    public func download(
        _ download: WKDownload,
        didFailWithError error: Error,
        resumeData: Data?
    ) {
        guard let id = recordIDs[ObjectIdentifier(download)] else { return }
        model.fail(id, message: error.localizedDescription)
    }
}
