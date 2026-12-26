import Foundation
import WebKit

/// A named, persistent identity for website data shared by panes that choose it.
public struct BrowserProfile: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var name: String

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Website data policy for one pane. Private panes always use memory only.
public enum BrowserProfileSelection: Codable, Equatable, Sendable {
    /// Existing browser panes continue sharing WebKit's default website store.
    case shared
    case persistent(UUID)
    case privatePane

    public var isPrivate: Bool {
        if case .privatePane = self { return true }
        return false
    }

    @MainActor
    func makeDataStore() -> WKWebsiteDataStore {
        switch self {
        case .shared: .default()
        case .persistent(let id): WKWebsiteDataStore(forIdentifier: id)
        case .privatePane: .nonPersistent()
        }
    }
}
