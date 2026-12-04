import Foundation

/// Where this build reads its signed update feed. Packaging supplies both the
/// feed URL and the Ed25519 public key; a development build without them
/// simply leaves updates disabled.
public struct UpdateConfiguration: Equatable, Sendable {
    public static let feedKey = "DVUpdateFeedURL"
    public static let publicKeyKey = "DVUpdatePublicKey"
    public static let feedEnvironment = "DAVINCI_UPDATE_FEED"
    public static let publicKeyEnvironment = "DAVINCI_UPDATE_PUBLIC_KEY"

    public let feedURL: URL
    public let publicKey: Data

    public init(feedURL: URL, publicKey: Data) {
        self.feedURL = feedURL
        self.publicKey = publicKey
    }

    public static func current(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> UpdateConfiguration? {
        let feedText = environment[feedEnvironment]
            ?? (bundle.object(forInfoDictionaryKey: feedKey) as? String)
        let keyText = environment[publicKeyEnvironment]
            ?? (bundle.object(forInfoDictionaryKey: publicKeyKey) as? String)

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
