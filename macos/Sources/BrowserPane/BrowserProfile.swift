import Foundation
import WebKit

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
