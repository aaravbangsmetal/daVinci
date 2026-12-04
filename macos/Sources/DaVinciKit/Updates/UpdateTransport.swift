import Foundation

public protocol UpdateTransport: Sendable {
    func fetchFeed(from url: URL) async throws -> Data
    func downloadArtifact(
        from url: URL,
        expectedSize: Int,
        into directory: URL
    ) async throws -> URL
}

public enum UpdateTransportError: Error, Equatable, CustomStringConvertible {
    case badResponse
    case tooLarge
    case writeFailed

    public var description: String {
        switch self {
        case .badResponse: "the update server did not return a usable response"
        case .tooLarge: "the update download is larger than the feed says"
        case .writeFailed: "the update download could not be saved"
        }
    }
}

public struct URLSessionUpdateTransport: UpdateTransport {
    public init() {}

    public func fetchFeed(from url: URL) async throws -> Data {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 30
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response)
        guard data.count <= UpdateFeed.maxEnvelopeBytes else {
            throw UpdateTransportError.tooLarge
        }
        return data
    }

    public func downloadArtifact(
        from url: URL,
        expectedSize: Int,
        into directory: URL
    ) async throws -> URL {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 120
        )
        request.setValue("application/zip", forHTTPHeaderField: "Accept")
        let (temporary, response) = try await URLSession.shared.download(for: request)
        try validate(response)

        let values = try temporary.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size == expectedSize else {
            try? FileManager.default.removeItem(at: temporary)
            throw UpdateTransportError.tooLarge
        }

        let destination = directory.appendingPathComponent(
            "update-\(UUID().uuidString).zip"
        )
        do {
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw UpdateTransportError.writeFailed
        }
        return destination
    }

    private func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else {
            throw UpdateTransportError.badResponse
        }
    }
}
