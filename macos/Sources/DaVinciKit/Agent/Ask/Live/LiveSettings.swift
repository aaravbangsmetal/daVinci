import Foundation

/// The three Live keys from `config.toml`, plus the talk key the controller
/// listens for. Models and providers come from `LiveProviderKind`.
public struct LiveSettings: Equatable, Sendable {
    public var enabled: Bool
    public var provider: LiveProviderKind?
    public var model: String
    public var talkKey: String

    public init(
        enabled: Bool = false,
        provider: LiveProviderKind? = nil,
        model: String = "",
        talkKey: String = "ctrl+option+space"
    ) {
        self.enabled = enabled
        self.provider = provider
        self.model = model
        self.talkKey = talkKey
    }

    public init(config: AppConfig) {
        self.init(
            enabled: config.ask.liveEnabled,
            provider: LiveProviderKind(configValue: config.ask.liveProvider),
            model: config.ask.liveModel.trimmingCharacters(in: .whitespacesAndNewlines),
            talkKey: config.ask.talkKey
        )
    }
}

public enum LiveModeState: Equatable, Sendable {
    case off
    case needsProvider
    case needsKey
    case needsModel
    case connecting
    case live
    case failed(String)
}

/// The Live keys live in the Keychain under the provider's account and the
/// shared Ask service; they never appear in `config.toml`.
public enum LiveKeyStore {
    public static func key(for kind: LiveProviderKind) -> String? {
        guard let value = try? AskKeychain.read(provider: kind.keychainAccount) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func save(_ key: String, for kind: LiveProviderKind) throws {
        try AskKeychain.save(key, provider: kind.keychainAccount)
    }

    public static func delete(for kind: LiveProviderKind) throws {
        try AskKeychain.delete(provider: kind.keychainAccount)
    }
}
