import WebKit

/// Where a browser pane keeps cookies, caches and site data.
///
/// Neither case is `WKWebsiteDataStore.default()`: the app's own default store
/// belongs to the application, not to pages. A normal pane uses a profile with
/// its own identifier so it persists separately. A private pane is never
/// written to disk.
public enum BrowserDataStoreKind: Equatable, Sendable {
    case privatePane
    case profile(UUID)

    public var isPrivate: Bool {
        if case .privatePane = self {
            return true
        }
        return false
    }

    public var profileIdentifier: UUID? {
        if case .profile(let identifier) = self {
            return identifier
        }
        return nil
    }
}

@MainActor
public enum BrowserDataStoreFactory {
    public static func make(_ kind: BrowserDataStoreKind) -> WKWebsiteDataStore {
        switch kind {
        case .privatePane:
            return .nonPersistent()
        case .profile(let identifier):
            return WKWebsiteDataStore(forIdentifier: identifier)
        }
    }

    public static func isDefault(_ store: WKWebsiteDataStore) -> Bool {
        store === WKWebsiteDataStore.default()
    }
}
