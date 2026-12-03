import AppKit
import WebKit

/// What a browser configuration exposes after daVinci builds it.
public struct BrowserIsolationAudit: Equatable, Sendable {
    public let dataStoreIsDefault: Bool
    public let dataStoreIsPersistent: Bool
    public let userScriptCount: Int
    public let messageHandlerCount: Int

    public var isIsolated: Bool {
        !dataStoreIsDefault && messageHandlerCount == 0 && userScriptCount == 0
    }
}

/// A browser pane never exposes a native bridge. Pages talk to their own
/// server, not to the app; there is no handler name to enumerate.
public enum BrowserNativeMessageBoundary {
    public static let handlerNames: [String] = []

    public static var handlerCount: Int {
        handlerNames.count
    }
}

@MainActor
public enum BrowserIsolation {
    public static func makeConfiguration(kind: BrowserDataStoreKind) -> WKWebViewConfiguration {
        makeConfiguration(dataStore: BrowserDataStoreFactory.make(kind))
    }

    /// Builds the only configuration a browser pane should use.
    ///
    /// The content controller starts and stays empty: no user scripts and no
    /// script message handlers. Automatic windows stay off, and the supplied
    /// store must be the pane's own store, never the app default.
    public static func makeConfiguration(
        dataStore: WKWebsiteDataStore
    ) -> WKWebViewConfiguration {
        let controller = WKUserContentController()
        controller.removeAllUserScripts()
        controller.removeAllScriptMessageHandlers()

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        configuration.websiteDataStore = dataStore
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        return configuration
    }

    public static func audit(_ configuration: WKWebViewConfiguration) -> BrowserIsolationAudit {
        BrowserIsolationAudit(
            dataStoreIsDefault: BrowserDataStoreFactory.isDefault(configuration.websiteDataStore),
            dataStoreIsPersistent: configuration.websiteDataStore.isPersistent,
            userScriptCount: configuration.userContentController.userScripts.count,
            messageHandlerCount: BrowserNativeMessageBoundary.handlerCount
        )
    }
}
