import Foundation

public enum RemoteSFTPAsyncError: Error, Equatable, Sendable {
    case alreadyListing
}

@MainActor
public extension RemoteFolderLister {
    func listAsync(
        machine: RemoteSSHHost,
        directory: String
    ) async throws -> RemoteFolderListing {
        guard !isRunning else { throw RemoteSFTPAsyncError.alreadyListing }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                list(machine: machine, directory: directory) { result in
                    switch result {
                    case let .success(listing):
                        continuation.resume(returning: listing)
                    case let .failure(error):
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }
}
