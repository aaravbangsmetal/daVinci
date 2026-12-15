import Foundation

/// Where this build reads its signed update feed. Packaging supplies both the
/// feed URL and the Ed25519 public key; a development build without them
/// simply leaves updates disabled.
public struct UpdateConfiguration: Equatable, Sendable {
    public static let feedKey = "DVUpdateFeedURL"
    public static let publicKeyKey = "DVUpdatePublicKey"
    public static let feedEnvironment = "DAVINCI_UPDATE_FEED"
    public static let publicKeyEnvironment = "DAVINCI_UPDATE_PUBLIC_KEY"
    public static let betaFeedKey = "DVUpdateBetaFeedURL"
    public static let betaPublicKeyKey = "DVUpdateBetaPublicKey"
    public static let betaFeedEnvironment = "DAVINCI_UPDATE_BETA_FEED"
    public static let betaPublicKeyEnvironment = "DAVINCI_UPDATE_BETA_PUBLIC_KEY"

    public let feedURL: URL
    public let publicKey: Data

    public init(feedURL: URL, publicKey: Data) {
        self.feedURL = feedURL
        self.publicKey = publicKey
    }

    public static func current(
        for channel: UpdateChannel = .stable,
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> UpdateConfiguration? {
        let feedText: String?
        let keyText: String?
        switch channel {
        case .stable:
            feedText = environment[feedEnvironment]
                ?? (bundle.object(forInfoDictionaryKey: feedKey) as? String)
            keyText = environment[publicKeyEnvironment]
                ?? (bundle.object(forInfoDictionaryKey: publicKeyKey) as? String)
        case .beta:
            let betaFeed = environment[betaFeedEnvironment]
                ?? (bundle.object(forInfoDictionaryKey: betaFeedKey) as? String)
            let betaKey = environment[betaPublicKeyEnvironment]
                ?? (bundle.object(forInfoDictionaryKey: betaPublicKeyKey) as? String)
            if let betaFeed {
                feedText = betaFeed
                // A separate beta feed may supply its own Ed25519 key or share
                // the primary signing key when only one key is shipped.
                keyText = betaKey
                    ?? environment[publicKeyEnvironment]
                    ?? (bundle.object(forInfoDictionaryKey: publicKeyKey) as? String)
            } else if betaKey != nil {
                // Never pair a beta signing key with the stable feed URL.
                return nil
            } else {
                feedText = environment[feedEnvironment]
                    ?? (bundle.object(forInfoDictionaryKey: feedKey) as? String)
                keyText = environment[publicKeyEnvironment]
                    ?? (bundle.object(forInfoDictionaryKey: publicKeyKey) as? String)
            }
        }

        guard let feedText,
              let feedURL = URL(string: feedText),
              feedURL.scheme?.lowercased() == "https",
              let host = feedURL.host,
              !host.isEmpty,
              let keyText,
              let publicKey = Data(base64Encoded: keyText),
              publicKey.count == 32
        else {
            return nil
        }
        return UpdateConfiguration(feedURL: feedURL, publicKey: publicKey)
    }
}
